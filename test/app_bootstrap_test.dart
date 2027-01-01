import 'dart:async';

import 'package:deskconn_mobile_app/core/app_foreground.dart';
import 'package:deskconn_mobile_app/core/auth/standalone_login.dart';
import 'package:deskconn_mobile_app/core/background/open_target.dart';
import 'package:deskconn_mobile_app/core/network/connectivity_service.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart' hide Invocation;
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/main.dart';
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/providers/theme_provider.dart';
import 'package:deskconn_mobile_app/screens/desktop_details_screen.dart';
import 'package:deskconn_mobile_app/screens/desktop_list_screen.dart';
import 'package:deskconn_mobile_app/screens/restoring_machines_screen.dart';
import 'package:deskconn_mobile_app/screens/sign_in_screen.dart';
import 'package:deskconn_mobile_app/theme/app_theme.dart';
import 'package:deskconn_mobile_app/widgets/offline_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SlowSession extends SessionProvider {
  final ready = Completer<void>();

  @override
  Future<void> initialize() => ready.future;
}

class _FailingSession extends SessionProvider {
  int attempts = 0;
  Completer<void> running = Completer();

  @override
  Future<void> initialize() async {
    attempts++;
    restoreFailed = false;
    running = Completer();
    await running.future;
  }

  void know(List<Map<String, dynamic>> machines) {
    knownMachines = machines;
    notifyListeners();
  }

  void finish({required bool failed}) {
    restoreFailed = failed;
    running.complete();
  }
}

class _OpenSession implements Session {
  @override
  bool isConnected() => true;

  @override
  Future<ConnectionPath> path() async => ConnectionPath.routed;

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Login implements StandaloneLogin {
  final realms = <String>[];

  @override
  String get authId => 'id';

  @override
  String? get privateKey => 'key';

  @override
  Future<Session> connect(String realm, {bool direct = false}) {
    realms.add(realm);
    return Completer<Session>().future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpBootstrap(
  WidgetTester tester,
  SessionProvider session, {
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
    (_) async => null,
  );
  addTearDown(session.dispose);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<SessionProvider>.value(value: session),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: DeskconnTheme.light(), home: const AppBootstrap()),
    ),
  );
}

void main() {
  setUpAll(DesktopConnectionManager.new);

  group('connecting ahead', () {
    late _Login login;

    setUp(() => StandaloneLogin.active = login = _Login());
    tearDown(() {
      StandaloneLogin.active = null;
      OpenTargets.instance.pending.value = null;
    });

    Future<_FailingSession> launch(
      WidgetTester tester,
      String lastRealm, {
      Duration keyLeft = const Duration(days: 20),
      Map<String, Object> prefs = const {},
    }) async {
      final session = _FailingSession();
      final expiry = DateTime.now().add(keyLeft).millisecondsSinceEpoch;
      await _pumpBootstrap(
        tester,
        session,
        prefs: {'last_used_realm': lastRealm, 'principal_expires_at': '$expiry', ...prefs},
      );
      await tester.idle();
      expect(login.realms, isEmpty);
      return session;
    }

    void signIn(_FailingSession session, String prefix) {
      session
        ..loggedIn = true
        ..desktops = [
          {'realm': '$prefix.one', 'name': 'Office'},
          {'realm': '$prefix.two', 'name': 'Laptop'},
        ];
      session.finish(failed: false);
    }

    testWidgets('a slow restore opens the saved machine without previewing the grid', (tester) async {
      final session = await launch(tester, 'slow.two');
      session.knownMachines = [
        {'realm': 'slow.two', 'name': 'Laptop'},
      ];
      await tester.pump(const Duration(seconds: 2));
      expect(find.byType(RestoringMachinesScreen), findsNothing);
      expect(find.byType(DesktopListScreen), findsNothing);

      signIn(session, 'slow');
      await tester.idle();
      await tester.pump();
      expect(tester.widget<MachinePager>(find.byType(MachinePager)).desktop['realm'], 'slow.two');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('starts while the account still signs in when the last machine is known', (tester) async {
      final session = await launch(tester, 'early.one');
      session.know([
        {'realm': 'early.one', 'name': 'Office'},
      ]);
      await tester.idle();
      expect(login.realms, ['early.one']);
      expect(find.byType(MachinePager), findsNothing);

      signIn(session, 'early');
      await tester.idle();
      await tester.pump();
      expect(login.realms, ['early.one']);
      expect(tester.widget<MachinePager>(find.byType(MachinePager)).desktop['realm'], 'early.one');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('does not start early for a machine that is not among the known ones', (tester) async {
      final session = await launch(tester, 'other.one');
      session.know([
        {'realm': 'other.two', 'name': 'Laptop'},
      ]);
      await tester.idle();
      expect(login.realms, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    for (final (name, keyLeft, prefs) in [
      ('is due', const Duration(days: 1), <String, Object>{}),
      ('was interrupted', const Duration(days: 20), <String, Object>{'pending_public_key': 'new'}),
    ]) {
      testWidgets('waits for the sign-in when a renewal of the key $name', (tester) async {
        final session = await launch(tester, 'renew.one', keyLeft: keyLeft, prefs: prefs);
        session.know([
          {'realm': 'renew.one', 'name': 'Office'},
        ]);
        await tester.idle();
        expect(login.realms, isEmpty);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('does not connect a machine dropped while the key was read', (tester) async {
      final session = await launch(tester, 'late.gone');
      session.know([
        {'realm': 'late.gone', 'name': 'Old'},
      ]);
      session.finish(failed: false);
      await tester.idle();
      await tester.pump();
      expect(find.byType(SignInScreen), findsOneWidget);
      expect(DesktopConnectionManager().activeRealms.value, isNot(contains('late.gone')));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('lets go of an early connection when the account lost the machine', (tester) async {
      final session = await launch(tester, 'lost.gone');
      final manager = DesktopConnectionManager();
      session.know([
        {'realm': 'lost.gone', 'name': 'Old'},
      ]);
      await tester.idle();
      expect(login.realms, ['lost.gone']);
      manager.cacheConnection('lost.gone', DesktopConnection(session: _OpenSession(), isP2P: false));
      expect(manager.peek('lost.gone'), isNotNull);

      signIn(session, 'lost');
      await tester.idle();
      await tester.pump();
      expect(find.byType(DesktopListScreen), findsOneWidget);
      expect(manager.peek('lost.gone'), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('starts before the desktop screen, which joins the same connection', (tester) async {
      final session = await launch(tester, 'ahead.one');
      signIn(session, 'ahead');
      await tester.idle();
      expect(login.realms, ['ahead.one']);
      expect(find.byType(MachinePager), findsNothing);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(MachinePager), findsOneWidget);
      expect(login.realms, ['ahead.one']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('goes to a tapped notification\'s machine instead of the last one', (tester) async {
      final session = await launch(tester, 'target.one');
      OpenTargets.instance.pending.value = const OpenTarget(realm: 'target.two');
      signIn(session, 'target');
      await tester.idle();
      expect(login.realms, ['target.two']);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(login.realms, ['target.two']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('waits for the desktop screen when the app left the screen meanwhile', (tester) async {
      final foreground = AppForeground.instance.isForeground;
      addTearDown(() {
        if (!foreground.value) foreground.value = true;
      });
      final session = await launch(tester, 'away.one');
      foreground.value = false;
      signIn(session, 'away');
      await tester.idle();
      expect(login.realms, isEmpty);

      await tester.runAsync(() async => foreground.value = true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(login.realms, ['away.one']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('leaves alone a last machine the account no longer has', (tester) async {
      final session = await launch(tester, 'gone');
      signIn(session, 'stale');
      await tester.idle();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(login.realms, isEmpty);
      expect(find.byType(DesktopListScreen), findsOneWidget);
    });

    testWidgets('does not start when the launch is left for the sign-in screen', (tester) async {
      final session = await launch(tester, 'left.one');
      session.desktops = [
        {'realm': 'left.one', 'name': 'Office'},
      ];
      session.finish(failed: true);
      await tester.pump();
      await tester.pump();
      await tester.tap(find.text('Sign in another way'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(SignInScreen), findsOneWidget);
      expect(login.realms, isEmpty);
    });
  });

  testWidgets('a slow start offers to try again within seconds', (tester) async {
    final session = _FailingSession();
    await _pumpBootstrap(tester, session);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Try again'), findsNothing);

    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Try again'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(find.text('Try again'), findsNothing);
    expect(session.attempts, 1);
    session.finish(failed: false);
    await tester.pump();
  });

  testWidgets('a slow start shows the known machines, which cannot be opened yet', (tester) async {
    final session = _FailingSession()
      ..knownMachines = [
        {'realm': 'one', 'name': 'Office'},
        {'realm': 'two', 'name': 'Laptop'},
      ];
    await _pumpBootstrap(tester, session);
    expect(find.text('Office'), findsNothing);

    await tester.pump(const Duration(milliseconds: 1100));
    expect(find.text('Office'), findsOneWidget);
    expect(find.text('Laptop'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byTooltip('Connecting…'), findsNWidgets(2));
    final taps = tester.widgetList<InkWell>(find.descendant(of: find.byType(GridView), matching: find.byType(InkWell)));
    expect(taps, isNotEmpty);
    expect(taps.every((ink) => ink.onTap == null && ink.onLongPress == null), isTrue);

    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(RestoringMachinesScreen), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(RestoringMachinesScreen), findsNothing);
    expect(find.text('Try again'), findsOneWidget);

    session.finish(failed: true);
    await tester.pump();
    await tester.pump();
    expect(find.byType(RestoringMachinesScreen), findsNothing);
    expect(find.textContaining('You are still signed in'), findsOneWidget);

    await tester.tap(find.text('Sign in another way'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(SignInScreen), findsOneWidget);
    expect(find.text('Office'), findsNothing);
  });

  testWidgets('a retry gets its own time before it counts as slow', (tester) async {
    final session = _FailingSession()
      ..knownMachines = [
        {'realm': 'one', 'name': 'Office'},
      ];
    await _pumpBootstrap(tester, session);
    await tester.pump(const Duration(milliseconds: 2000));
    session.finish(failed: true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(session.attempts, 2);
    expect(find.byType(RestoringMachinesScreen), findsNothing);
    expect(find.text('Try again'), findsNothing);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Try again'), findsOneWidget);
    session.finish(failed: false);
    await tester.pump();
  });

  testWidgets('a list that failed to load is not shown as having no machines', (tester) async {
    final session = _FailingSession();
    await _pumpBootstrap(tester, session);
    session
      ..loggedIn = true
      ..error = 'Failed to load desktops';
    session.finish(failed: false);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(DesktopListScreen), findsOneWidget);
    expect(find.text('Could not load your machines'), findsOneWidget);
    expect(find.text('No desktop attached yet'), findsNothing);
  });

  testWidgets('the recovery actions stay reachable on a short screen with large text', (tester) async {
    tester.view.physicalSize = const Size(360, 380);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final session = _FailingSession()
      ..knownMachines = [
        {'realm': 'one', 'name': 'Office'},
      ];
    await _pumpBootstrap(tester, session, prefs: {'last_used_realm': 'one'});
    session.finish(failed: true);
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.text('Sign in another way'));
    await tester.pump();
    await tester.tap(find.text('Sign in another way'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(RestoringMachinesScreen), findsNothing);
    tester.takeException();
  });

  testWidgets('a first start without known machines keeps the splash', (tester) async {
    final session = _FailingSession();
    await _pumpBootstrap(tester, session);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(RestoringMachinesScreen), findsNothing);
    session.finish(failed: false);
    await tester.pump();
    await tester.pump();
    expect(find.byType(SignInScreen), findsOneWidget);
  });

  testWidgets('a failed start can be retried, or left for the sign-in screen', (tester) async {
    final session = _FailingSession();
    await _pumpBootstrap(tester, session);
    session.finish(failed: true);
    await tester.pump();
    await tester.pump();
    expect(find.byType(SignInScreen), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump();
    expect(session.attempts, 2);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    session.finish(failed: true);
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Sign in another way'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(SignInScreen), findsOneWidget);
    expect(session.attempts, 2);
  });

  testWidgets('a failed start retries when the network comes back, even if the app opened offline', (tester) async {
    final session = _FailingSession();
    await _pumpBootstrap(tester, session);
    var results = ['none'];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (_) async => results,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'),
        null,
      ),
    );
    session.finish(failed: true);
    await ConnectivityService().refresh();
    await tester.pump();
    await tester.pump();
    expect(session.attempts, 1);
    expect(find.text('Try again'), findsNothing);

    results = ['wifi'];
    await ConnectivityService().refresh();
    await tester.pump();
    await tester.pump();
    expect(session.attempts, 2);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    session.finish(failed: false);
    await tester.pump();
  });

  testWidgets('opening offline shows only the offline dialog until the network is back', (tester) async {
    SharedPreferences.setMockInitialValues({});
    var results = ['none'];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (_) async => results,
    );
    addTearDown(() async {
      results = ['wifi'];
      await ConnectivityService().refresh();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'),
        null,
      );
    });
    await ConnectivityService().refresh();

    final navKey = GlobalKey<NavigatorState>();
    final session = _FailingSession()
      ..knownMachines = [
        {'realm': 'offline.one', 'name': 'Office'},
      ];
    addTearDown(session.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<SessionProvider>.value(
        value: session,
        child: MaterialApp(
          navigatorKey: navKey,
          theme: DeskconnTheme.light(),
          builder: (context, child) => AppLifetime(navigatorKey: navKey, child: child ?? const SizedBox.shrink()),
          home: const AppBootstrap(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1100));
    expect(find.byTooltip('Offline'), findsOneWidget);
    expect(find.byTooltip('Connecting…'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    session.finish(failed: true);
    await tester.pumpAndSettle();
    expect(find.byType(OfflineDialog), findsOneWidget);
    expect(find.byType(RestoringMachinesScreen), findsOneWidget);
    expect(find.byTooltip('Offline'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);

    results = ['wifi'];
    await ConnectivityService().refresh();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(OfflineDialog), findsNothing);
    expect(session.attempts, 2);
    expect(find.text('Try again'), findsNothing);

    session.finish(failed: true);
    await tester.pumpAndSettle();
    expect(find.text('Try again'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('losing connectivity still shows the offline dialog after replacing the launch route', (tester) async {
    var results = ['wifi'];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (_) async => results,
    );
    addTearDown(() async {
      results = ['wifi'];
      await ConnectivityService().refresh();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'),
        null,
      );
    });
    await ConnectivityService().refresh();

    final navKey = GlobalKey<NavigatorState>();
    final session = _SlowSession();
    addTearDown(session.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<SessionProvider>.value(
        value: session,
        child: MaterialApp(
          navigatorKey: navKey,
          theme: DeskconnTheme.light(),
          builder: (context, child) => AppLifetime(navigatorKey: navKey, child: child ?? const SizedBox.shrink()),
          home: const AppBootstrap(),
        ),
      ),
    );

    navKey.currentState!.pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('machines'))),
      (_) => false,
    );
    await tester.pumpAndSettle();
    expect(find.text('machines'), findsOneWidget);

    results = ['none'];
    await ConnectivityService().refresh();
    await tester.pumpAndSettle();
    expect(find.byType(OfflineDialog), findsOneWidget);

    results = ['wifi'];
    await ConnectivityService().refresh();
    await tester.pumpAndSettle();
    expect(find.byType(OfflineDialog), findsNothing);
    session.ready.complete();
  });

  testWidgets('startup waits for session restoration beyond a single RPC timeout', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      (_) async => null,
    );
    final session = _SlowSession();
    addTearDown(session.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<SessionProvider>.value(
        value: session,
        child: MaterialApp(theme: DeskconnTheme.light(), home: const AppBootstrap()),
      ),
    );

    await tester.pump(const Duration(seconds: 11));
    await tester.pump();
    expect(find.byType(SignInScreen), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    session.ready.complete();
    await tester.pump();
    await tester.pump();
    expect(find.byType(SignInScreen), findsOneWidget);
  });
}
