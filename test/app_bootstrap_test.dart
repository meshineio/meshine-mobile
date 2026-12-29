import 'dart:async';

import 'package:deskconn_mobile_app/core/network/connectivity_service.dart';
import 'package:deskconn_mobile_app/main.dart';
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/screens/sign_in_screen.dart';
import 'package:deskconn_mobile_app/theme/app_theme.dart';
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
