import 'package:deskconn_mobile_app/core/app_foreground.dart';
import 'package:deskconn_mobile_app/core/auth/standalone_login.dart';
import 'package:deskconn_mobile_app/core/wamp/cloud_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart' hide Invocation;
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a machine is reconnected with a direct path after a failed attempt', () async {
    const realm = 'test.reconnect.direct';
    final manager = DesktopConnectionManager();
    final login = _Login();
    StandaloneLogin.active = login;
    addTearDown(() async {
      await manager.release(realm);
      StandaloneLogin.active = null;
    });
    await manager.acquire(realm: realm, authId: 'id', webRtcEnabled: true, privateKey: 'key');

    login.session.connected = false;
    login.failures = 1;
    await manager.reconnectDropped();

    expect(manager.peek(realm)?.negotiatesDirect, isTrue);
    expect(login.direct, [true, true, true]);
  });

  test('work interrupted by closing the cloud sessions runs again', () async {
    final cloud = CloudConnectionManager();
    var attempts = 0;
    final result = await cloud.retryInterrupted(() async {
      if (++attempts == 1) {
        await cloud.close();
        throw StateError('closed');
      }
      return 'restored';
    });
    expect(result, 'restored');
    expect(attempts, 2);
  });

  test('cloud sessions share a connection until it may have died', () async {
    final cloud = CloudConnectionManager();
    final foreground = AppForeground.instance.isForeground;
    addTearDown(() => foreground.value = true);
    addTearDown(cloud.close);

    var pool = cloud.pool;
    expect(cloud.pool, same(pool));
    void expectRenewed(String reason) {
      expect(cloud.pool, isNot(same(pool)), reason: reason);
      pool = cloud.pool;
    }

    foreground.value = false;
    expectRenewed('the app left the screen');
    foreground.value = true;
    expectRenewed('the app is back, perhaps after the phone slept');
    await cloud.close();
    expectRenewed('the network or the protocol changed');
  });

  test('a machine whose heartbeat failed is reconnected over a new cloud connection', () async {
    const realm = 'test.heartbeat.pool';
    final manager = DesktopConnectionManager();
    addTearDown(() => manager.release(realm));
    addTearDown(CloudConnectionManager().close);
    final pool = CloudConnectionManager().pool;
    manager.cacheConnection(realm, DesktopConnection(session: _DeadSession(), isP2P: false));

    await manager.verifyConnections();

    expect(manager.peek(realm), isNull);
    expect(CloudConnectionManager().pool, isNot(same(pool)));
  });

  test('work that fails by itself does not run again', () async {
    var attempts = 0;
    await expectLater(
      CloudConnectionManager().retryInterrupted(() async {
        attempts++;
        throw StateError('refused');
      }),
      throwsStateError,
    );
    expect(attempts, 1);
  });
}

/// Records whether each connection asked for a direct path, and refuses the next [failures].
class _Login implements StandaloneLogin {
  final direct = <bool>[];
  int failures = 0;
  late _Session session;

  @override
  Future<Session> connect(String realm, {bool direct = false}) async {
    this.direct.add(direct);
    if (failures > 0) {
      failures--;
      throw StateError('refused');
    }
    return session = _Session();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements Session {
  bool connected = true;

  @override
  bool isConnected() => connected;

  @override
  void onDisconnect(void Function() callback) {}

  @override
  Future<Result> call(
    String uri, {
    List<dynamic>? args,
    Map<String, dynamic>? kwargs,
    Map<String, dynamic>? options,
  }) async => throw ApplicationError('test.answered');

  @override
  Stream<ConnectionPath> get pathChanges => Stream.value(ConnectionPath.routed);

  @override
  Future<void> enableDirect() async {}

  @override
  Future<ConnectionPath> path() async => ConnectionPath.routed;

  @override
  Future<String?> directError() async => null;

  @override
  Future<void> close() async => connected = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A session on a connection that died.
class _DeadSession extends _Session {
  @override
  Future<Result> call(
    String uri, {
    List<dynamic>? args,
    Map<String, dynamic>? kwargs,
    Map<String, dynamic>? options,
  }) async => throw StateError('the connection died');
}
