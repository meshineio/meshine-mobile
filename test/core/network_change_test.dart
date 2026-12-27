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
  Future<ConnectionPath> path() async => ConnectionPath.routed;

  @override
  Future<String?> directError() async => null;

  @override
  Future<void> close() async => connected = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
