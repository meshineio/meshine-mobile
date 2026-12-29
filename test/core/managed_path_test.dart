import 'dart:async';

import 'package:deskconn_mobile_app/core/app_foreground.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart' show ConnectionPath, Session;
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Made outside the fake clock, so its heartbeat timer is not one the test leaves pending.
  final manager = DesktopConnectionManager();

  testWidgets('path events update the cached connection without a polling delay', (tester) async {
    const realm = 'test.managed.path';
    final session = _Session();
    final connection = DesktopConnection(session: session, isP2P: false, negotiatesDirect: true);
    manager.cacheConnection(realm, connection);
    addTearDown(() => manager.release(realm));
    manager.followDirectPath(realm, connection);
    for (final path in [ConnectionPath.direct, ConnectionPath.routed, ConnectionPath.direct]) {
      session.paths.add(path);
      await tester.pump();
      expect(connection.isP2P, path == ConnectionPath.direct);
      expect(manager.directRealms.value.contains(realm), connection.isP2P);
    }
    await session.paths.close();
    expect(connection.isP2P, isFalse);
    expect(manager.directRealms.value.contains(realm), isFalse);
  });

  test('a shared routed session upgrades once and stops listening on release', () async {
    const realm = 'test.managed.upgrade';
    final session = _Session();
    final connection = DesktopConnection(session: session, isP2P: false);
    manager.cacheConnection(realm, connection);
    addTearDown(() => manager.release(realm));
    for (var i = 0; i < 2; i++) {
      final shared = await manager.acquire(realm: realm, authId: 'id', webRtcEnabled: true, privateKey: 'key');
      expect(shared, same(connection));
    }
    expect(session.starts, 1);
    expect(session.paths.hasListener, isTrue);
    await manager.release(realm);
    expect(session.paths.hasListener, isFalse);
    expect(manager.directRealms.value.contains(realm), isFalse);
  });

  testWidgets('a later acquire retries a failed direct start', (tester) async {
    const realm = 'test.managed.retry';
    final session = _Session()..failStart = true;
    final connection = DesktopConnection(session: session, isP2P: false);
    manager.cacheConnection(realm, connection);
    addTearDown(() => manager.release(realm));
    for (var i = 0; i < 2; i++) {
      await manager.acquire(realm: realm, authId: 'id', webRtcEnabled: true, privateKey: 'key');
      await tester.pump();
      session.failStart = false;
    }
    expect(session.starts, 2);
    expect(connection.negotiatesDirect, isTrue);
  });

  testWidgets('a live session resumes path updates after a stream error', (tester) async {
    const realm = 'test.managed.resume';
    final session = _Session();
    final connection = DesktopConnection(session: session, isP2P: false, negotiatesDirect: true);
    manager.cacheConnection(realm, connection);
    addTearDown(() => manager.release(realm));
    manager.followDirectPath(realm, connection);
    final old = session.paths;
    session.paths = StreamController<ConnectionPath>();
    old.addError(StateError('interrupted'));
    await old.close();
    await tester.pump(const Duration(seconds: 1));
    session.paths.add(ConnectionPath.direct);
    await tester.pump();
    expect(connection.isP2P, isTrue);
  });

  group('polling pace', () {
    test('the heartbeat slows down in the background', () {
      expect(DesktopConnectionManager.heartbeatInterval(foreground: true), const Duration(seconds: 8));
      expect(DesktopConnectionManager.heartbeatInterval(foreground: false), const Duration(seconds: 30));
    });

    test('the app counts as on screen while resumed or briefly inactive', () {
      expect(AppForeground.isOnScreen(AppLifecycleState.resumed), isTrue);
      expect(AppForeground.isOnScreen(AppLifecycleState.inactive), isTrue);
      expect(AppForeground.isOnScreen(AppLifecycleState.hidden), isFalse);
      expect(AppForeground.isOnScreen(AppLifecycleState.paused), isFalse);
      expect(AppForeground.isOnScreen(AppLifecycleState.detached), isFalse);
    });
  });

  test('only a connection that asked for a direct path negotiates one', () {
    expect(DesktopConnection(session: _Session(), isP2P: false).negotiatesDirect, isFalse);
    expect(DesktopConnection(session: _Session(), isP2P: false, negotiatesDirect: true).negotiatesDirect, isTrue);
  });
}

class _Session implements Session {
  var paths = StreamController<ConnectionPath>();
  int starts = 0;
  bool failStart = false;

  @override
  bool isConnected() => !paths.isClosed;

  @override
  Stream<ConnectionPath> get pathChanges => paths.stream;

  @override
  Future<void> enableDirect() async {
    starts++;
    if (failStart) throw StateError('failed start');
  }

  @override
  Future<void> close() => paths.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
