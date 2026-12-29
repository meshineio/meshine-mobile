import 'dart:async';

import 'package:deskconn_mobile_app/core/network/connectivity_service.dart';
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/main.dart';
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/screens/desktop_list_screen.dart';
import 'package:deskconn_mobile_app/screens/restoring_machines_screen.dart';
import 'package:deskconn_mobile_app/screens/sign_in_screen.dart';
import 'package:deskconn_mobile_app/theme/app_theme.dart';
import 'package:deskconn_mobile_app/widgets/offline_dialog.dart';
import 'package:flutter/material.dart';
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

  void finish({required bool failed}) {
    restoreFailed = failed;
    running.complete();
  }
}

Future<void> _pumpBootstrap(WidgetTester tester, SessionProvider session) async {
  SharedPreferences.setMockInitialValues({});
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
    (_) async => null,
  );
  addTearDown(session.dispose);
  await tester.pumpWidget(
    ChangeNotifierProvider<SessionProvider>.value(
      value: session,
      child: MaterialApp(theme: DeskconnTheme.light(), home: const AppBootstrap()),
    ),
  );
}

void main() {
  setUpAll(DesktopConnectionManager.new);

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
    expect(find.text('Connecting…'), findsOneWidget);
    expect(find.byTooltip('Connecting…'), findsNWidgets(2));
    final taps = tester.widgetList<InkWell>(find.descendant(of: find.byType(GridView), matching: find.byType(InkWell)));
    expect(taps, isNotEmpty);
    expect(taps.every((ink) => ink.onTap == null && ink.onLongPress == null), isTrue);

    await tester.pump(const Duration(seconds: 4));
    expect(find.text('Try again'), findsOneWidget);

    session.finish(failed: true);
    await tester.pump();
    await tester.pump();
    expect(find.text('Office'), findsOneWidget);
    expect(find.byTooltip('Offline'), findsNWidgets(2));
    expect(find.textContaining('You are still signed in'), findsOneWidget);

    await tester.tap(find.text('Sign in another way'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(SignInScreen), findsOneWidget);
    expect(find.text('Office'), findsNothing);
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
    await _pumpBootstrap(tester, session);
    session.finish(failed: true);
    await tester.pump();
    await tester.pump();
    expect(find.byType(RestoringMachinesScreen), findsOneWidget);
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
    await tester.pump();
    await tester.pump();
    expect(session.attempts, 1);

    results = ['wifi'];
    await ConnectivityService().refresh();
    await tester.pump();
    await tester.pump();
    expect(session.attempts, 2);
    session.finish(failed: false);
    await tester.pump();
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
