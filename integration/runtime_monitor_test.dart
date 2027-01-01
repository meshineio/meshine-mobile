import 'package:deskconn_mobile_app/screens/runtime_monitor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('renders a native snapshot, clears denied data and stops when closed', (tester) async {
    var reads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RuntimeMonitor(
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
