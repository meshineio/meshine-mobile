import 'dart:async';

import 'package:deskconn_mobile_app/core/constants.dart';
import 'package:deskconn_mobile_app/core/device/device_identity.dart';
import 'package:deskconn_mobile_app/core/wamp/cloud_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart' hide Invocation;
import 'package:deskconn_mobile_app/core/wamp/machine_list_store.dart';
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

  test('account and machine list are requested concurrently after sign-in', () async {
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    final accountStarted = Completer<void>();
    final machinesStarted = Completer<void>();
    final releaseAccount = Completer<void>();
    final releaseMachines = Completer<void>();
    cloud.dial = (url, realm, config, {pool}) async => _Session(
      onAccountGet: () {
        accountStarted.complete();
        return releaseAccount.future;
      },
      onResourceList: () {
        machinesStarted.complete();
        return releaseMachines.future;
      },
    );

    final restoring = provider.initialize();
    await Future.wait([accountStarted.future, machinesStarted.future]).timeout(const Duration(seconds: 1));
    releaseMachines.complete();
    releaseAccount.complete();
    await restoring;

    expect(provider.loggedIn, isTrue);
    expect(provider.account?['email'], 'user@example.com');
    expect(provider.desktops.single['realm'], 'machine');
  });

  test('key rotation runs after account and machine list finish and publishes under the new session', () async {
    SharedPreferences.setMockInitialValues({
      'device_id': 'device',
      'public_key': 'public',
      'last_email': 'user@example.com',
      'principal_expires_at': '${DateTime.now().millisecondsSinceEpoch}',
    });
    final events = <String>[];
    final rotated = _Session(events: events);
    final initial = _Session(events: events, allowRotate: true);
    final sessions = [initial, rotated];
    cloud.dial = (url, realm, config, {pool}) async => sessions.removeAt(0);

    final provider = SessionProvider();
    addTearDown(provider.dispose);
    await provider.initialize();

    final rotateIndex = events.indexOf(DeskconnProcedures.principalRotate);
    expect(rotateIndex, greaterThan(events.indexOf(DeskconnProcedures.accountGet)));
    expect(rotateIndex, greaterThan(events.indexOf(DeskconnProcedures.resourceList)));
    expect(provider.loggedIn, isTrue);
    expect(provider.session, same(rotated));
    expect(initial.connected, isFalse);
    expect(provider.desktops.single['realm'], 'machine');
    expect(await MachineListStore.load('user@example.com'), [
      {'realm': 'machine', 'name': 'Machine'},
    ]);
  });

  test('a failed account lookup does not publish machines or wait for a stalled list', () async {
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    final dead = _Session(
      stalled: DeskconnProcedures.resourceList,
      onAccountGet: () async => throw ApplicationError('wamp.error.runtime_error'),
    );
    cloud.dial = (url, realm, config, {pool}) async => dead;

    await provider.initialize().timeout(const Duration(seconds: 1));
    expect(provider.loggedIn, isFalse);
    expect(provider.restoreFailed, isTrue);
    expect(provider.account, isNull);
    expect(provider.desktops, isEmpty);
    expect(dead.connected, isFalse);
  });

  test('a network change during startup discards stale account and machine results', () async {
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    final releaseMachines = Completer<void>();
    final first = _Session(
      onResourceList: () async {
        await releaseMachines.future;
      },
    );
    final second = _Session();
    final sessions = [first, second];
    cloud.dial = (url, realm, config, {pool}) async => sessions.removeAt(0);

    final restoring = provider.initialize();
    await first.machinesRequested.future.timeout(const Duration(seconds: 1));
    await cloud.close();
    releaseMachines.complete();
    await restoring;

    expect(provider.loggedIn, isTrue);
    expect(provider.session, same(second));
    expect(first.connected, isFalse);
    expect(provider.account?['email'], 'user@example.com');
    expect(provider.desktops.single['realm'], 'machine');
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

  const known = [
    {'realm': 'machine', 'name': 'Old name'},
    {'realm': 'removed', 'name': 'Removed'},
  ];

  test('the known machines show while restoring, and are replaced by the current ones', () async {
    await MachineListStore.save('user@example.com', known);
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    final restoring = provider.initialize();
    await dialed(1);
    expect(provider.knownMachines, known);
    expect(provider.desktops, isEmpty);
    expect(provider.loggedIn, isFalse);

    dials.single.complete(_Session());
    await restoring;
    expect(provider.knownMachines, isEmpty);
    expect(provider.desktops.single['name'], 'Machine');
    expect(await MachineListStore.load('user@example.com'), [
      {'realm': 'machine', 'name': 'Machine'},
    ]);
  });

  test('the known machines stay when offline and are forgotten when the key is rejected', () async {
    await MachineListStore.save('user@example.com', known);
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    cloud.dial = (url, realm, config, {pool}) async => throw TimeoutException('no answer');
    await provider.initialize();
    expect(provider.knownMachines, known);

    cloud.dial = (url, realm, config, {pool}) async => throw ApplicationError('wamp.error.authentication_failed');
    await provider.initialize();
    expect(provider.knownMachines, isEmpty);
    expect(await MachineListStore.load('user@example.com'), isEmpty);
  });

  test('a user whose list fails to load gets in without the saved machines acting as current', () async {
    await MachineListStore.save('user@example.com', known);
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    var failing = true;
    cloud.dial = (url, realm, config, {pool}) async => _Session(
      onResourceList: () async {
        if (failing) throw TimeoutException('no answer');
      },
    );
    await provider.initialize();
    expect(provider.loggedIn, isTrue);
    expect(provider.desktops, isEmpty);
    expect(provider.error, isNotNull);
    expect(await MachineListStore.load('user@example.com'), known);

    failing = false;
    await provider.loadDesktops();
    expect(provider.desktops.single['name'], 'Machine');
    expect(provider.error, isNull);
  });

  test('deleting the last machine after a failed refresh leaves no load error', () async {
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    var failing = false;
    cloud.dial = (url, realm, config, {pool}) async => _Session(
      onResourceList: () async {
        if (failing) throw TimeoutException('no answer');
      },
    );
    await provider.initialize();
    failing = true;
    await provider.loadDesktops();
    expect(provider.error, isNotNull);

    await provider.deleteDesktop(provider.desktops.single);
    expect(provider.desktops, isEmpty);
    expect(provider.error, isNull);
    expect(await MachineListStore.load('user@example.com'), isEmpty);
  });

  test("another account's machines are never shown", () async {
    await MachineListStore.save('other@example.com', known);
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    cloud.dial = (url, realm, config, {pool}) async => throw TimeoutException('no answer');
    await provider.initialize();
    expect(provider.knownMachines, isEmpty);
  });

  test('signing out forgets the machines, and only their names and realms are kept', () async {
    final provider = SessionProvider();
    addTearDown(provider.dispose);
    cloud.dial = (url, realm, config, {pool}) async => _Session();
    await provider.initialize();
    final saved = (await SharedPreferences.getInstance()).getString('known_machines')!;
    expect(saved, isNot(contains('secret')));

    await provider.logout();
    expect((await SharedPreferences.getInstance()).getString('known_machines'), isNull);
    expect(provider.knownMachines, isEmpty);
  });

  test('a damaged machine list is ignored', () async {
    (await SharedPreferences.getInstance()).setString('known_machines', '{"email": "user@example.com", "machines": 1}');
    expect(await MachineListStore.load('user@example.com'), isEmpty);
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
  _Session({this.onAccountGet, this.onResourceList, this.stalled, this.events, this.allowRotate = false});

  final String? stalled;
  final bool allowRotate;
  final stalling = Completer<void>();
  final machinesRequested = Completer<void>();
  final List<String>? events;
  List<dynamic>? verifyArgs;
  Object? deletedKey;
  final Future<void> Function()? onAccountGet;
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
    events?.add(uri);
    if (uri == stalled) {
      stalling.complete();
      return Completer<Result>().future;
    }
    if (allowRotate && uri == DeskconnProcedures.principalRotate) {
      return _Result([
        {'expires_at': DateTime.now().add(const Duration(days: 30)).millisecondsSinceEpoch},
      ]);
    }
    if (uri == DeskconnProcedures.resourceDelete) return _Result([]);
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
      await onAccountGet?.call();
      return _Result([
        {'email': 'user@example.com'},
      ]);
    }
    if (uri == DeskconnProcedures.resourceList) {
      if (!machinesRequested.isCompleted) machinesRequested.complete();
      await onResourceList?.call();
      if (!connected) throw StateError('closed');
      return _Result([
        [
          {'id': '1', 'name': 'Machine', 'realm': 'machine', 'other': 'secret'},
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
