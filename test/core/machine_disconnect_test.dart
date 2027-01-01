import 'dart:async';
import 'dart:io';

import 'package:deskconn_mobile_app/core/auth/standalone_login.dart';
import 'package:deskconn_mobile_app/core/constants.dart';
import 'package:deskconn_mobile_app/core/file_explorer/file_explorer_controller.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_registry.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_session_store.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart' hide Invocation;
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/last_used_realm_store.dart';
import 'package:deskconn_mobile_app/core/wamp/machine_disconnect.dart';
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/theme/app_theme.dart';
import 'package:deskconn_mobile_app/widgets/machine_grid.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    DesktopConnectionManager();
    await pumpEventQueue();
  });
  final manager = DesktopConnectionManager();
  const a = 'test.machine.a';
  const b = 'test.machine.b';
  late _Login login;

  setUp(() {
    SharedPreferences.setMockInitialValues({'device_id': 'phone', 'public_key': '22' * 32});
    FlutterSecureStorage.setMockInitialValues({'private_key': '11' * 32});
    StandaloneLogin.active = login = _Login();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(paths, (_) async => Directory.systemTemp.path);
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
  });
  tearDown(() async {
    StandaloneLogin.active = null;
    for (final realm in [a, b]) {
      manager.allowReconnect(realm);
      await manager.release(realm);
    }
  });

  Future<DesktopConnection> open(String realm) async {
    final connection = await manager.acquire(realm: realm, authId: 'id', webRtcEnabled: false, privateKey: 'key');
    await manager.ensureAgentOnline(connection);
    return connection;
  }

  group('disconnecting one of two machines', () {
    test('leaves the other connected and tells the screens of the first only', () async {
      await open(a);
      final other = await open(b);
      final reported = <String>[];
      final sub = manager.userDisconnects.listen(reported.add);

      await disconnectMachine(a);
      await pumpEventQueue();
      await sub.cancel();

      expect(manager.peek(a), isNull);
      expect(manager.activeRealms.value, {b});
      expect(manager.peek(b), same(other));
      expect(other.isAgentOnline, isTrue);
      expect(reported, [a]);
    });

    test('nothing but the user brings it back', () async {
      await open(a);
      await open(b);
      await disconnectMachine(a);

      await manager.reconnectDropped();
      manager.resumeSuspended();
      await expectLater(open(a), throwsA(isA<MachineDisconnected>()));
      expect(manager.peek(a), isNull);
      expect(login.realms, [a, b]);

      final reconnected = manager.userReconnects.first;
      manager.allowReconnect(a);
      expect((await open(a)).isAgentOnline, isTrue);
      expect(await reconnected, a);
      expect(manager.peek(b), isNotNull);
    });

    test('stops a reconnect under way', () async {
      await open(a);
      login.sessions.single.connected = false;
      final gate = login.gate = Completer<void>();
      final reconnecting = manager.reconnectDropped();
      await pumpEventQueue();
      expect(manager.reconnectingRealms.value, contains(a));

      await disconnectMachine(a);
      expect(manager.reconnectingRealms.value, isNot(contains(a)));
      gate.complete();
      await reconnecting;
      await pumpEventQueue();

      expect(manager.peek(a), isNull);
      expect(manager.activeRealms.value, isNot(contains(a)));
    });

    test('a tap while it was still connecting starts a new connection', () async {
      final gate = login.gate = Completer<void>();
      final first = open(a);
      unawaited(first.then<void>((_) {}, onError: (_) {}));
      await pumpEventQueue();
      await disconnectMachine(a);
      login.gate = null;

      manager.allowReconnect(a);
      final again = await open(a);
      gate.complete();
      await expectLater(first, throwsA(isA<StateError>()));
      await pumpEventQueue();

      expect(manager.peek(a), same(again));
      expect(login.sessions.where((s) => s.connected), hasLength(1));
    });

    test('screens that connect at once share one connection', () async {
      final gate = login.gate = Completer<void>();
      final first = open(a);
      await pumpEventQueue();
      final second = open(a);
      gate.complete();
      expect(await first, same(await second));
    });

    test('an old connection found dead later leaves the new one alone', () async {
      final old = await open(a);
      await disconnectMachine(a);
      manager.allowReconnect(a);
      final again = await open(a);
      await manager.releaseConnection(a, old);
      expect(manager.peek(a), same(again));
    });

    test('a tap while it is being disconnected keeps it', () async {
      await open(a);
      await LastUsedRealmStore.set(a);
      final disconnecting = disconnectMachine(a);
      expect(manager.isDisconnectedByUser(a), isTrue);
      manager.allowReconnect(a);
      await disconnecting;

      expect(manager.peek(a), isNotNull);
      expect(await LastUsedRealmStore.get(), a);
    });

    test('a terminal still on screen keeps its group', () async {
      await open(a);
      final group = TerminalRegistry().groupFor(a);
      await disconnectMachine(a);
      expect(TerminalRegistry().groupFor(a), same(group));
    });

    test('starts no upload to it, but lets a file being saved finish', () async {
      final session = (await open(a)).session;
      final file = await File('${(await Directory.systemTemp.createTemp()).path}/f').writeAsString('x');
      addTearDown(() => file.parent.delete(recursive: true));
      manager.refuseReconnect(a);

      final explorer = FileExplorerController(session, a);
      await expectLater(explorer.upload(file.path, '/'), throwsA(isA<MachineDisconnected>()));
      await expectLater(
        explorer.upload(file.path, '/', stopOnDisconnect: false),
        throwsA(isNot(isA<MachineDisconnected>())),
      );
      await FileExplorerController.uploadsEnded(a);
    });

    test('no other kind of connection is made to it', () async {
      await disconnectMachine(a);
      await expectLater(
        manager.connectStandalone(realm: a, authId: 'id', webRtcEnabled: true, privateKey: 'key'),
        throwsA(isA<MachineDisconnected>()),
      );
    });

    test('keeps its terminal sessions, and the next launch does not open it', () async {
      await open(a);
      await LastUsedRealmStore.set(a);
      await TerminalSessionStore.instance.save(a, const StoredTerminalSession(id: 's1', token: 't'));

      await disconnectMachine(a);

      expect(await LastUsedRealmStore.get(), isNull);
      final session = (await TerminalSessionStore.instance.sessions(a)).single;
      expect((session.id, session.closing), ('s1', false));

      await LastUsedRealmStore.set(b);
      await disconnectMachine(a);
      expect(await LastUsedRealmStore.get(), b);
    });
  });

  group('the machine menu', () {
    final cardA = find.descendant(of: find.byType(MachineGrid), matching: find.byType(InkWell)).first;

    Future<SessionProvider> pumpGrid(WidgetTester tester, {String? role}) async {
      final session = SessionProvider()
        ..desktops = [
          {'id': '1', 'realm': a, 'name': 'Machine A', 'role': ?role},
          {'id': '2', 'realm': b, 'name': 'Machine B'},
        ];
      await tester.pumpWidget(
        ChangeNotifierProvider<SessionProvider>.value(
          value: session,
          child: MaterialApp(
            theme: DeskconnTheme.light(),
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const Scaffold(body: MachineGrid(currentRealm: a)),
                  ),
                ),
                child: const Text('desktop'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('desktop'));
      await tester.pumpAndSettle();
      return session;
    }

    testWidgets('disconnects the machine, and a tap connects it again', (tester) async {
      await tester.runAsync(() async {
        await open(a);
        await open(b);
      });
      final session = await pumpGrid(tester);

      await tester.longPress(cardA);
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('Disconnect')).dy,
        lessThan(tester.getTopLeft(find.text('Delete machine')).dy),
      );
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(manager.activeRealms.value, {a, b}, reason: 'dismissed');

      await tester.longPress(cardA);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Disconnect'));
      await tester.pumpAndSettle();
      expect(manager.activeRealms.value, {b});
      expect([for (final d in session.desktops) d['realm']], [a, b]);

      await tester.longPress(cardA);
      await tester.pumpAndSettle();
      expect(find.text('Disconnect'), findsNothing);
      expect(find.text('Delete machine'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.runAsync(() async {
        await tester.tap(cardA);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(manager.activeRealms.value, {a, b});
      expect(find.text('desktop'), findsOneWidget, reason: 'back on the desktop it was opened from');
    });

    testWidgets('disconnecting it while it connects shows no error, and a second tap connects it', (tester) async {
      await tester.runAsync(() => disconnectMachine(a));
      await pumpGrid(tester);
      final gate = login.gate = Completer<void>();
      Future<void> press(Future<void> Function() action) async {
        await tester.runAsync(() async {
          await action();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
      }

      await press(() => tester.tap(cardA));
      await tester.longPress(cardA);
      await tester.pump(const Duration(seconds: 1));
      await press(() => tester.tap(find.text('Disconnect')));
      login.gate = null;
      await press(() => tester.tap(cardA));
      await press(() async => gate.complete());
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(manager.activeRealms.value, contains(a));
      expect(find.text('desktop'), findsOneWidget);
    });

    testWidgets('offers only Disconnect for a machine shared with the user', (tester) async {
      await tester.runAsync(() => open(a));
      await pumpGrid(tester, role: 'member');

      await tester.longPress(cardA);
      await tester.pumpAndSettle();
      expect(find.text('Disconnect'), findsOneWidget);
      expect(find.text('Delete machine'), findsNothing);
    });
  });
}

class _Login implements StandaloneLogin {
  final sessions = <_Session>[];
  final realms = <String>[];
  Completer<void>? gate;

  @override
  String get authId => 'id';

  @override
  String get privateKey => 'key';

  @override
  Future<Session> connect(String realm, {bool direct = false}) async {
    await gate?.future;
    final session = _Session();
    sessions.add(session);
    realms.add(realm);
    return session;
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
  }) async {
    if (uri != DeskconnProcedures.deskconndPing) throw ApplicationError('wamp.error.no_such_procedure');
    return _Result();
  }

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

class _Result implements Result {
  @override
  List<dynamic> get args => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
