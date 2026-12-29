import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:deskconn_mobile_app/core/auth/standalone_login.dart';
import 'package:deskconn_mobile_app/core/constants.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_launcher.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_session_store.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_stream.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart' hide Invocation;
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/session_encryption.dart';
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
      login
        ..agentOnline = false
        ..onPing = () => throw ApplicationError('wamp.error.no_such_procedure');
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

  group('a terminal request', () {
    Future<List<String>> list(_Session session) async => [
      for (final running in await listTerminalSessions(session)) running.id,
    ];

    test('goes with the call', () async {
      final session = _Session(login);
      expect(await list(session), ['s1']);
      expect(session.stream!.written, 0);
    });

    test('is made on the stream when the desktop does not read it with the call', () async {
      final session = _Session(login)..takesRequests = false;
      expect(await list(session), ['s1']);
      expect(session.stream!.written, 2, reason: 'the key exchange and the request');
      expect(session.lists, 1, reason: 'on the same stream');
      await list(session);
      expect(session.exchanges, 1, reason: 'new keys would not help');
    });

    test('goes with the call after the path changes', () async {
      final session = _Session(login);
      await list(session);
      session.currentPath = ConnectionPath.direct;
      await list(session);
      expect(session.stream!.written, 0);
      expect(session.exchanges, 2);
    });

    test('does not wait for a key exchange on a path no longer used', () async {
      final session = _Session(login)..currentPath = ConnectionPath.direct;
      final stalled = session.stalled[ConnectionPath.direct] = Completer<void>();
      final keys = SessionEncryption.deskconnd(session);
      final other = expectLater(keys.keys(), throwsStateError);
      await pumpEventQueue();
      expect(session.exchanges, 1);

      session.currentPath = ConnectionPath.routed;
      expect(await list(session).timeout(const Duration(seconds: 2)), ['s1']);
      expect(session.stream!.written, 0);

      stalled.completeError(StateError('the path dropped'));
      await other;
      await list(session);
      expect(session.exchanges, 2, reason: 'the late failure leaves the new keys alone');
      keys.invalidate(await keys.keys());
      await list(session);
      expect(session.exchanges, 3, reason: 'the new keys can still be replaced');
    });

    test('goes with the call again once the desktop has lost the keys', () async {
      final session = _Session(login);
      await list(session);
      session._keys.clear();
      expect(await list(session), ['s1']);
      expect(session.stream!.written, 2);
      await list(session);
      expect(session.stream!.written, 0);
    });
  });

  group('the terminal sessions', () {
    Future<List<String>?> resume(String realm) async {
      final running = await sessionsToResume(realm: realm, desktopName: 'Desktop', webRtcEnabled: true);
      return running?.sessions.map((session) => session.id).toList();
    }

    void prefetch(String realm) => prefetchSessions(realm: realm, desktopName: 'Desktop', webRtcEnabled: true);

    test('fetched ahead are used once', () async {
      const realm = 'test.open.prefetch';
      await open(realm);
      final session = login.sessions.single;
      prefetch(realm);
      prefetch(realm);

      expect(await resume(realm), ['s1']);
      expect(session.lists, 1);

      session.running = ['s2'];
      expect(await resume(realm), ['s2']);
      expect(session.lists, 2);
    });

    test('fetched over an earlier connection are not used', () async {
      const realm = 'test.open.prefetch.stale';
      await open(realm);
      prefetch(realm);
      await pumpEventQueue();
      await manager.release(realm);
      await open(realm);
      login.sessions.last.running = ['s2'];

      expect(await resume(realm), ['s2']);
    });

    test('are asked for again when fetching them ahead failed', () async {
      const realm = 'test.open.prefetch.failed';
      await open(realm);
      final session = login.sessions.single..failLists = 1;
      prefetch(realm);

      expect(await resume(realm), ['s1']);
      expect(session.lists, 2);
    });

    test('opened while the list is fetched stay remembered', () async {
      const realm = 'test.open.prefetch.new';
      await open(realm);
      final listing = Completer<void>();
      login.sessions.single.listing = listing.future;
      prefetch(realm);
      await pumpEventQueue();
      await TerminalSessionStore.instance.save(realm, const StoredTerminalSession(id: 'new', token: 't'));
      listing.complete();
      await resume(realm);

      expect([for (final s in await TerminalSessionStore.instance.sessions(realm)) s.id], ['new']);
    });
  });
}

class _Login implements StandaloneLogin {
  final sessions = <_Session>[];
  FutureOr<void> Function() onPing = () {};
  Future<void> closing = Future.value();
  bool agentOnline = true;

  @override
  Future<Session> connect(String realm, {bool direct = false}) async {
    final session = _Session(this);
    sessions.add(session);
    return session;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A desktop whose agent answers pings and lists [running] as its terminal sessions.
class _Session implements Session {
  _Session(this._login);

  final _Login _login;
  bool connected = true;
  int pings = 0;
  int lists = 0;
  int failLists = 0;
  List<String> running = ['s1'];

  /// Whether the desktop reads a request sent with the call, unlike an older one.
  bool takesRequests = true;
  ConnectionPath currentPath = ConnectionPath.routed;
  int exchanges = 0;

  /// Key exchanges on these paths wait.
  final Map<ConnectionPath, Completer<void>> stalled = {};
  final Map<ConnectionPath, _DesktopKeys> _keys = {};
  _ListStream? stream;
  Future<void> listing = Future.value();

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
    if (uri == DeskconnProcedures.deskconndKeyExchange && _login.agentOnline) {
      exchanges++;
      await stalled[currentPath]?.future;
      final keys = _keys[currentPath] = await _DesktopKeys.accept(args!.single as List<int>);
      return _Result([Uint8List.fromList(keys.publicKey)]);
    }
    if (uri != DeskconnProcedures.deskconndPing) throw ApplicationError('wamp.error.no_such_procedure');
    pings++;
    await _login.onPing();
    return _Result(const []);
  }

  @override
  Future<(dynamic, RPCByteStream)> callForStream(String procedure, Uint8List arg) async {
    lists++;
    if (failLists > 0) {
      failLists--;
      throw StateError('the connection dropped');
    }
    final keys = _keys[currentPath];
    if (!takesRequests || keys == null) return (null, stream = _ListStream(running, listing));
    final salt = Uint8List.fromList(List.generate(32, (i) => i + lists));
    return (salt, stream = _ListStream(running, listing, keys: await keys.forStream(salt, arg)));
  }

  @override
  Stream<ConnectionPath> get pathChanges => Stream.value(ConnectionPath.routed);

  @override
  Future<void> enableDirect() async {}

  @override
  Future<ConnectionPath> path() async => currentPath;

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

class _Result implements Result {
  _Result(this.args);

  @override
  final List<dynamic> args;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The desktop's side of a terminal list request.
class _ListStream implements RPCByteStream {
  /// With [keys], the request came with the call, so the stream starts with the answer.
  _ListStream(this._running, this._listing, {_DesktopKeys? keys}) : _keys = keys {
    if (keys != null) unawaited(_answer(keys));
  }

  final List<String> _running;
  final Future<void> _listing;
  final _input = <int>[];
  final _output = StreamController<List<int>>();
  late final _reader = StreamIterator(_output.stream);
  final _unread = <int>[];
  _DesktopKeys? _keys;

  /// The frames the app sent.
  int written = 0;

  @override
  Future<void> writeAll(Uint8List bytes) async {
    written++;
    _input.addAll(bytes);
    final payload = _input.sublist(4);
    _input.clear();
    final keys = _keys;
    if (keys == null) {
      final request = jsonDecode(utf8.decode(payload)) as Map<String, dynamic>;
      final accepted = _keys = await _DesktopKeys.accept(base64Decode(request['public_key'] as String));
      _reply(utf8.encode(jsonEncode({'public_key': base64Encode(accepted.publicKey)})));
      return;
    }
    await _answer(keys);
  }

  Future<void> _answer(_DesktopKeys keys) async {
    await _listing;
    final reply = {
      'sessions': [
        for (final id in _running) {'id': id},
      ],
    };
    _reply([0, ...keys.encrypt(utf8.encode(jsonEncode(reply)))]);
  }

  void _reply(List<int> payload) =>
      _output.add([...(ByteData(4)..setUint32(0, payload.length)).buffer.asUint8List(), ...payload]);

  @override
  Future<Uint8List> readExact(int size) async {
    while (_unread.length < size) {
      if (!await _reader.moveNext()) throw StateError('RPC stream ended');
      _unread.addAll(_reader.current);
    }
    final bytes = Uint8List.fromList(_unread.sublist(0, size));
    _unread.removeRange(0, size);
    return bytes;
  }

  @override
  Future<void> close() async => unawaited(_output.close());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The desktop's end of the key exchange, whose keys mirror the app's.
class _DesktopKeys {
  _DesktopKeys(this.publicKey, this._sendKey);

  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  final List<int> publicKey;
  final SecretKeyData _sendKey;
  final DartChacha20 _cipher = Chacha20.poly1305Aead().toSync();

  static Future<_DesktopKeys> accept(List<int> clientKey) async {
    final pair = await X25519().newKeyPair();
    final shared = await X25519().sharedSecretKey(
      keyPair: pair,
      remotePublicKey: SimplePublicKey(clientKey, type: KeyPairType.x25519),
    );
    final sendKey = await _hkdf.deriveKey(secretKey: shared, info: utf8.encode('backendToFrontend'));
    return _DesktopKeys((await pair.extractPublicKey()).bytes, sendKey);
  }

  /// The keys of a stream whose request came with the call.
  Future<_DesktopKeys> forStream(List<int> salt, List<int> request) async {
    final hash = await Sha256().hash([...salt, ...request]);
    final info = [...utf8.encode('deskconn-terminal-stream'), ...hash.bytes];
    return _DesktopKeys(publicKey, await _hkdf.deriveKey(secretKey: _sendKey, info: info));
  }

  List<int> encrypt(List<int> plaintext) {
    final box = _cipher.encryptSync(plaintext, secretKey: _sendKey);
    return [...box.nonce, ...box.cipherText, ...box.mac.bytes];
  }
}
