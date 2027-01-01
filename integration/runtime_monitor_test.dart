import 'dart:ffi';

import 'package:deskconn_mobile_app/core/runtime/meshine.dart';
import 'package:meshine_runtime/runtime_session.dart';
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/screens/runtime_monitor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Start the shared connection heartbeat outside the widget test clock.
  late DesktopConnectionManager manager;
  setUpAll(() {
    manager = DesktopConnectionManager();
  });

  test('loads a resolved manifest from the connected host', () async {
    final session = RuntimeSession(DynamicLibrary.open(const String.fromEnvironment('MESHINE_RUNTIME_LIBRARY')));
    addTearDown(session.dispose);
    final result = await loadMeshineApp(
      session: session,
      id: 'example',
      grants: {},
      call: (procedure, args) async {
        expect(procedure, 'com.deskconn.manifest.get');
        expect(args, ['example']);
        return {
          'app': {'id': 'example'},
          'entry_screen': 'main',
          'screens': {
            'main': {
              'id': 'main',
              'body': {'type': 'text', 'text': 'Ready'},
            },
          },
        };
      },
    );
    expect(result['tree'], {'Text': 'Ready'});
  });

  testWidgets('only an explicit retry allows reconnection before the next manifest request', (tester) async {
    const realm = 'retry-test';
    manager.refuseReconnect(realm);
    addTearDown(() => manager.allowReconnect(realm));
    var attempts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RuntimeMonitor(
            allowReconnect: () => manager.allowReconnect(realm),
            call: (_, _) async {
              attempts++;
              if (manager.isDisconnectedByUser(realm)) throw StateError('Disconnected');
              return {
                'app': {'id': 'runtime-system'},
                'uses': {'system': 'io.meshine.system/1'},
                'entry_screen': 'main',
                'screens': {
                  'main': {
                    'id': 'main',
                    'body': {'type': 'text', 'text': 'Reconnected'},
                  },
                },
              };
            },
            read: (_, _) async => {'total': 0, 'processes': []},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(manager.isDisconnectedByUser(realm), isTrue);
    expect(attempts, 1);
    await tester.tap(find.text('Retry loading Resource Monitor'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('Reconnected'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('renders a native snapshot, clears denied data and stops when closed', (tester) async {
    var reads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RuntimeMonitor(
            allowReconnect: () => fail('Only Retry may allow reconnection'),
            call: (procedure, args) async {
              expect(procedure, 'com.deskconn.manifest.get');
              expect(args, ['runtime-system']);
              return {
                'app': {'id': 'runtime-system'},
                'uses': {'system': 'io.meshine.system/1'},
                'entry_screen': 'main',
                'screens': {
                  'main': {
                    'id': 'main',
                    'state': {'count': 0},
                    'body': {
                      'type': 'column',
                      'children': [
                        {'type': 'text', 'text': 'Processes: {{ system.processCount }}'},
                        {
                          'type': 'button',
                          'id': 'inc',
                          'text': 'Clicks: {{ count }}',
                          'on': {'click': 'count += 1'},
                        },
                      ],
                    },
                  },
                },
              };
            },
            read: (procedure, args) async {
              expect(procedure, 'com.deskconn.process.list');
              return ++reads == 1 ? {'total': 7, 'processes': []} : null;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Processes: 7'), findsOneWidget);
    await tester.tap(find.text('Clicks: 0'));
    await tester.pump();
    expect(find.text('Clicks: 1'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('Resource Monitor unavailable'), findsOneWidget);
    expect(find.text('Processes: 0'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    expect(reads, 2);
  });
}
