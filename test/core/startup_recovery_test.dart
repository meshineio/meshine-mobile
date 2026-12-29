import 'dart:async';

import 'package:deskconn_mobile_app/core/constants.dart';
import 'package:deskconn_mobile_app/core/device/device_identity.dart';
import 'package:deskconn_mobile_app/core/wamp/cloud_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart' hide Invocation;
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final cloud = CloudConnectionManager();
  final config = ClientConfig(authenticator: WAMPCRAAuthenticator('user', 'secret'), serializer: MsgPackSerializer());
  late List<Completer<Session>> dials;

  setUp(() {
    dials = [];
    cloud.dial = (url, realm, config, {pool}) {
      final dial = Completer<Session>();
      dials.add(dial);
      return dial.future;
    };
    SharedPreferences.setMockInitialValues({
      'device_id': 'device',
      'public_key': 'public',
      'last_email': 'user@example.com',
      'principal_capped': true,
    });
    FlutterSecureStorage.setMockInitialValues({'private_key': '11' * 32});
  });

  tearDown(() async {
    cloud.dial = connectSession;
    await cloud.close();
  });

  Future<void> dialed(int count) async {
    for (var i = 0; i < 100 && dials.length < count; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(dials, hasLength(count));
  }

  test('closing the cloud ends a stalled connect at once and closes its late session', () async {
    final opening = cloud.openSession('realm', config);
    final failed = expectLater(opening, throwsStateError);
    await dialed(1);

    await cloud.close();
    await failed.timeout(const Duration(seconds: 1));

    final late = _Session();
    dials.single.complete(late);
    await pumpEventQueue();
    expect(late.connected, isFalse);
    expect(dials, hasLength(1));
  });

  test('retrying a stalled restore signs in over a new connection', () async {
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    final restoring = provider.initialize();
    await dialed(1);

    cloud.interrupt();
    await dialed(2);
    final stale = _Session();
    final current = _Session();
    dials[0].complete(stale);
    dials[1].complete(current);
    await restoring;

    expect(provider.loggedIn, isTrue);
    expect(provider.restoreFailed, isFalse);
    expect(provider.session, same(current));
    expect(stale.connected, isFalse);
    expect(provider.desktops.single['realm'], 'machine');
  });

  test('a connection lost while loading machines restarts the restore', () async {
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    final restoring = provider.initialize();
    await dialed(1);
    final first = _Session(onResourceList: cloud.close);
    dials[0].complete(first);
    await dialed(2);
    dials[1].complete(_Session());
    await restoring;

    expect(provider.loggedIn, isTrue);
    expect(provider.desktops, hasLength(1));
  });

  test('a failed restore keeps the stored sign-in and can succeed later', () async {
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    cloud.dial = (url, realm, config, {pool}) async => throw TimeoutException('no answer');
    await provider.initialize();

    expect(provider.loggedIn, isFalse);
    expect(provider.restoreFailed, isTrue);
    expect(await DeviceIdentity.exists(), isTrue);
    expect(await DeviceIdentity.lastEmail(), 'user@example.com');

    cloud.dial = (url, realm, config, {pool}) async => _Session();
    await provider.initialize();
    expect(provider.loggedIn, isTrue);
    expect(provider.restoreFailed, isFalse);
  });

  test('retrying does not wait for a key renewal that got no answer', () async {
    SharedPreferences.setMockInitialValues({
      'device_id': 'device',
      'public_key': 'public',
      'last_email': 'user@example.com',
      'principal_expires_at': '${DateTime.now().millisecondsSinceEpoch}',
    });
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    final dead = _Session(stalled: DeskconnProcedures.principalRotate);
    final sessions = [dead, _Session()];
    cloud.dial = (url, realm, config, {pool}) async => sessions.removeAt(0);
    final restoring = provider.initialize();
    await dead.stalling.future.timeout(const Duration(seconds: 1));

    cloud.interrupt();
    await restoring.timeout(const Duration(seconds: 1));
    expect(provider.loggedIn, isTrue);
  });

  test('a local storage failure is not shown as a connection failure', () async {
    SharedPreferences.setMockInitialValues({'public_key': 1});
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    await provider.initialize();

    expect(dials, isEmpty);
    expect(provider.loggedIn, isFalse);
    expect(provider.restoreFailed, isFalse);
  });

  test('retrying does not wait for a call that got no answer', () async {
    for (final stalled in [DeskconnProcedures.accountGet, DeskconnProcedures.resourceList]) {
      final provider = SessionProvider();
      addTearDown(provider.dispose);
      final dead = _Session(stalled: stalled);
      final sessions = [dead, _Session()];
      cloud.dial = (url, realm, config, {pool}) async => sessions.removeAt(0);
      final restoring = provider.initialize();
      await dead.stalling.future.timeout(const Duration(seconds: 1));

      cloud.interrupt();
      await restoring.timeout(const Duration(seconds: 1));
      expect(provider.loggedIn, isTrue, reason: stalled);
      expect(provider.desktops, hasLength(1), reason: stalled);
    }
  });

  test('a connection dropped by the server while loading machines keeps the user signed in', () async {
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    late final _Session dropping;
    dropping = _Session(onResourceList: () => dropping.close());
    cloud.dial = (url, realm, config, {pool}) async => dropping;
    await provider.initialize();

    expect(provider.loggedIn, isTrue);
    expect(provider.restoreFailed, isFalse);
  });

  test('a rejected pending key does not hide that the stored one only timed out', () async {
    await DeviceIdentity.savePending(privateKey: '22' * 32, publicKey: 'pending');
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    var attempts = 0;
    cloud.dial = (url, realm, config, {pool}) async =>
        throw ++attempts <= 3 ? TimeoutException('no answer') : ApplicationError('wamp.error.authentication_failed');
    await provider.initialize();

    expect(attempts, 6);
    expect(provider.restoreFailed, isTrue);
  });

  test('signing in while a sign-in is stored registers a new key and keeps the old one until then', () async {
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    final session = _Session();
    cloud.dial = (url, realm, config, {pool}) async => session;
    expect((await provider.requestSignInOtp('user@example.com', 'secret')).isSuccess, isTrue);
    expect(await DeviceIdentity.privateKey(), '11' * 32);

    final signedIn = _Session();
    cloud.dial = (url, realm, config, {pool}) async => signedIn;
    final result = await provider.verifySignInOtp(email: 'user@example.com', otp: '123456');
    expect(result.isSuccess, isTrue);
    expect(session.verifyArgs!.last, isNot('public'));
    expect(await DeviceIdentity.publicKey(), session.verifyArgs!.last);
    expect(await DeviceIdentity.privateKey(), isNot('11' * 32));
    await pumpEventQueue();
    expect(signedIn.deletedKey, 'public');
  });

  test('a rejected key asks to sign in instead of retrying', () async {
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    cloud.dial = (url, realm, config, {pool}) async => throw ApplicationError('wamp.error.authentication_failed');
    await provider.initialize();

    expect(provider.loggedIn, isFalse);
    expect(provider.restoreFailed, isFalse);
  });
}

class _Session implements Session {
  _Session({this.onResourceList, this.stalled});

  final String? stalled;
  final stalling = Completer<void>();
  List<dynamic>? verifyArgs;
  Object? deletedKey;
  final Future<void> Function()? onResourceList;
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
  }) async {
    if (uri == stalled) {
      stalling.complete();
      return Completer<Result>().future;
    }
    if (uri == DeskconnProcedures.principalDelete) {
      deletedKey = kwargs?['public_key'];
      return _Result([]);
    }
    if (uri == DeskconnProcedures.accountLogin) return _Result([]);
    if (uri == DeskconnProcedures.accountLoginVerify) {
      verifyArgs = args;
      return _Result([
        {'id': 'new-device'},
      ]);
    }
    if (uri == DeskconnProcedures.accountGet) {
      return _Result([
        {'email': 'user@example.com'},
      ]);
    }
    if (uri == DeskconnProcedures.resourceList) {
      await onResourceList?.call();
      if (!connected) throw StateError('closed');
      return _Result([
        [
          {'id': '1', 'name': 'Machine', 'realm': 'machine'},
        ],
      ]);
    }
    throw ApplicationError('test.unexpected');
  }

  @override
  Future<void> close() async => connected = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Result implements Result {
  _Result(this.args);

  @override
  final List<dynamic> args;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
