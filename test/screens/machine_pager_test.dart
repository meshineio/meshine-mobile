import 'package:deskconn_mobile_app/core/background/open_target.dart';
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/last_used_realm_store.dart';
import 'package:deskconn_mobile_app/core/window_manager/desktop_window.dart';
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/providers/theme_provider.dart';
import 'package:deskconn_mobile_app/screens/desktop_details_screen.dart';
import 'package:deskconn_mobile_app/screens/more_screen.dart';
import 'package:deskconn_mobile_app/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _desktops = [
  {'realm': 'r1', 'name': 'One'},
  {'realm': 'r2', 'name': 'Two'},
  {'realm': 'r3', 'name': 'Three'},
];

class _Harness {
  final handles = <String, DesktopPageHandle>{};
  var recentsOpened = <String>[];

  Future<void> pump(WidgetTester tester, {String realm = 'r1'}) async {
    SharedPreferences.setMockInitialValues({});
    final session = SessionProvider()..desktops = List.of(_desktops);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SessionProvider>.value(value: session),
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ],
        child: MaterialApp(
          theme: DeskconnTheme.light(),
          home: MachinePager(
            desktop: _desktops.firstWhere((d) => d['realm'] == realm),
            pageBuilder: (desktop, handle) {
              final realm = desktop['realm'] as String;
              handles[realm] = handle;
              handle.openRecents = () => recentsOpened.add(realm);
              WidgetsBinding.instance.addPostFrameCallback((_) => handle.status.value = DesktopConnectionStatus.routed);
              return ColoredBox(
                color: Colors.blueGrey,
                child: Center(child: Text('page ${desktop['name']}')),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }
}

Finder _visible(String name) => find.text('page $name').hitTestable();

Finder _chip(String name) => find.textContaining(RegExp('^$name '), findRichText: true);

void main() {
  setUpAll(() async {
    DesktopConnectionManager();
    await pumpEventQueue();
  });

  testWidgets('remembers the initial desktop without a new connection or swipe', (tester) async {
    await _Harness().pump(tester, realm: 'r2');
    expect(await LastUsedRealmStore.get(), 'r2');
  });

  group('a tapped notification', () {
    tearDown(() => OpenTargets.instance.pending.value = null);

    testWidgets('shows its desktop and has it open the app', (tester) async {
      OpenTargets.instance.pending.value = const OpenTarget(realm: 'r3', app: DesktopAppKind.terminal);
      final harness = _Harness();
      await harness.pump(tester);

      expect(_visible('Three'), findsOneWidget);
      expect(await LastUsedRealmStore.get(), 'r3');
      expect(harness.handles['r3']!.openApp.value, DesktopAppKind.terminal);
      expect(OpenTargets.instance.pending.value, isNull, reason: 'the pager took it');
    });

    testWidgets('on a pager already open, moves to its desktop', (tester) async {
      final harness = _Harness();
      await harness.pump(tester);

      OpenTargets.instance.pending.value = const OpenTarget(realm: 'r2', app: DesktopAppKind.fileExplorer);
      await tester.pumpAndSettle();

      expect(_visible('Two'), findsOneWidget);
      expect(harness.handles['r2']!.openApp.value, DesktopAppKind.fileExplorer);
    });

    testWidgets('for another desktop is left for the app to open', (tester) async {
      await _Harness().pump(tester);

      OpenTargets.instance.pending.value = const OpenTarget(realm: 'elsewhere');
      await tester.pumpAndSettle();

      expect(OpenTargets.instance.pending.value, isNotNull);
      expect(_visible('One'), findsOneWidget);
    });
  });

  /// Switches to [realm] the only way left besides the Machines button: a tapped notification.
  Future<void> switchTo(WidgetTester tester, String realm) async {
    OpenTargets.instance.pending.value = OpenTarget(realm: realm);
    await tester.pumpAndSettle();
  }

  testWidgets('swiping left or right keeps the current machine', (tester) async {
    await _Harness().pump(tester, realm: 'r2');

    for (final dx in [-500.0, 500.0]) {
      await tester.drag(find.byType(PageView), Offset(dx, 0));
      await tester.pumpAndSettle();
      expect(_visible('Two'), findsOneWidget);
      expect(_chip('Two'), findsOneWidget);
    }
  });

  testWidgets('a fling does not switch machines either', (tester) async {
    await _Harness().pump(tester);

    await tester.fling(find.byType(PageView), const Offset(-300, 0), 3000);
    await tester.pumpAndSettle();

    expect(_visible('One'), findsOneWidget);
  });

  testWidgets('shows no machine dots', (tester) async {
    await _Harness().pump(tester);

    await tester.drag(find.byType(PageView), const Offset(-200, 0));
    await tester.pump();

    expect(
      find.byWidgetPredicate((w) => w is Container && w.constraints == BoxConstraints.tight(const Size(7, 7))),
      findsNothing,
    );
  });

  testWidgets('settings opens above the bar and apps goes back', (tester) async {
    await _Harness().pump(tester);

    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.byType(MoreScreen).hitTestable(), findsOneWidget);
    expect(find.text('Apps'), findsOneWidget);

    await tester.tap(find.text('Apps'));
    await tester.pumpAndSettle();
    expect(find.byType(MoreScreen).hitTestable(), findsNothing);
    expect(_visible('One'), findsOneWidget);
  });

  testWidgets('apps opens recents for the machine on screen', (tester) async {
    addTearDown(() => OpenTargets.instance.pending.value = null);
    final harness = _Harness();
    await harness.pump(tester);
    await switchTo(tester, 'r2');

    await tester.tap(find.text('Apps'));
    await tester.pump();

    expect(harness.recentsOpened, ['r2']);
  });

  testWidgets('the status chip stays in place and shows the new machine after a switch', (tester) async {
    addTearDown(() => OpenTargets.instance.pending.value = null);
    await _Harness().pump(tester);
    expect(_chip('One'), findsOneWidget);
    final before = tester.getRect(_chip('One'));

    await switchTo(tester, 'r2');

    expect(_chip('Two'), findsOneWidget);
    expect(_chip('One'), findsNothing);
    expect(tester.getRect(_chip('Two')).center.dy, before.center.dy);
  });

  testWidgets('the status chip hides while an app is open', (tester) async {
    final harness = _Harness();
    await harness.pump(tester);

    harness.handles['r1']!.appOpen.value = true;
    await tester.pump();

    expect(_chip('One'), findsNothing);
  });
}
