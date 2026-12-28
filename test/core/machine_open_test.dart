import 'dart:async';

import 'package:deskconn_mobile_app/core/auth/standalone_login.dart';
import 'package:deskconn_mobile_app/core/constants.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart' hide Invocation;
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manager = DesktopConnectionManager();
  late _Login login;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    StandaloneLogin.active = login = _Login();
  });
  tearDown(() => StandaloneLogin.active = null);

  Future<DesktopConnection> open(String realm) {
    addTearDown(() => manager.release(realm));
    return manager.acquire(realm: realm, authId: 'id', webRtcEnabled: true, privateKey: 'key');
  }

  group('the agent check', () {
    test('runs once for a new connection', () async {
      final revision = manager.agentStatusRevision.value;
      final connection = await open('test.open.once');
      expect(connection.isAgentOnline, isTrue);
      expect(manager.agentStatusRevision.value, greaterThan(revision), reason: 'other screens show it');
      await manager.ensureAgentOnline(connection);
      expect(login.sessions.single.pings, 1);
    });

    test('is shared by callers waiting for it, and a timeout is not success', () async {
      login.onPing = () => throw TimeoutException('no answer');
      final connection = await open('test.open.shared');
      await pumpEventQueue();
      expect(connection.isAgentOnline, isFalse);

      final answer = Completer<void>();
      login.onPing = () => answer.future;
      final before = login.sessions.single.pings;
      final checks = [manager.ensureAgentOnline(connection), manager.ensureAgentOnline(connection)];
      answer.complete();
      await Future.wait(checks);
      expect(login.sessions.single.pings, before + 1);
      expect(connection.isAgentOnline, isTrue);
    });

    test('fails the connection when the agent is offline', () async {
      login.onPing = () => throw ApplicationError('wamp.error.no_such_procedure');
      await expectLater(open('test.open.offline'), throwsA(isA<ApplicationError>()));
      expect(manager.peek('test.open.offline'), isNull);
    });

    test('runs once for a reconnect', () async {
      const realm = 'test.open.reconnect';
      await open(realm);
      login.sessions.single.connected = false;
      await manager.reconnectDropped();
      expect(login.sessions, hasLength(2));
      expect(login.sessions.last.pings, 1);
      expect(manager.peek(realm)?.isAgentOnline, isTrue);
    });
  });

  test('a machine opens again without waiting for its last connection to close', () async {
    const realm = 'test.open.again';
    login.closing = Completer<void>().future;
    await open(realm);
    await manager.release(realm);

    final watch = Stopwatch()..start();
    await open(realm);
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
  });
}

class _Login implements StandaloneLogin {
  final sessions = <_Session>[];
  FutureOr<void> Function() onPing = () {};
  Future<void> closing = Future.value();

  @override
  Future<Session> connect(String realm, {bool direct = false}) async {
    final session = _Session(this);
    sessions.add(session);
    return session;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A desktop whose agent answers pings.
class _Session implements Session {
  _Session(this._login);

  final _Login _login;
  bool connected = true;
  int pings = 0;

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
  }) async {
    if (uri != DeskconnProcedures.deskconndPing) throw ApplicationError('wamp.error.no_such_procedure');
    pings++;
    await _login.onPing();
    return _NoResult();
  }

  @override
  Future<ConnectionPath> path() async => ConnectionPath.routed;

  @override
  Future<String?> directError() async => null;

  @override
  Future<void> close() {
    connected = false;
    return _login.closing;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoResult implements Result {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
