// The runtime renderer still uses Flutter's original Slider.
// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart' as legacy;
import 'package:deskconn_mobile_app/core/app_foreground.dart';
import 'package:deskconn_mobile_app/theme/legacy_material_theme.dart';
import 'package:deskconn_mobile_app/screens/runtime_app.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('only approved edits reach the current property provider', (tester) async {
    const exchange = 'org.example.lighting.key.exchange';
    const appId = 'runtime-light';
    const capability = 'lighting';
    const route = 'org.example.lighting.light.property';
    var enabled = true;
    var writes = 0;
    var reconnects = 0;
    var reads = 0;
    var value = 35;
    var revision = 1;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => LegacyMaterialTheme(child: child!),
        home: Scaffold(
          body: RuntimeApp(
            realm: 'test',
            appId: appId,
            allowReconnect: () => reconnects++,
            connect: () => (
              capabilities: () async => [
                {
                  'id': appId,
                  'enabled': true,
                  'manifest': true,
                  'requires': [capability],
                  'key_exchange': 'com.untrusted.key.exchange',
                },
                {'id': capability, 'enabled': enabled, 'key_exchange': exchange},
              ],
              manifest: () async => {
                'app': {'id': appId},
                'uses': {'lamp': 'light/1'},
                'entry_screen': 'main',
                'screens': {
                  'main': {
                    'id': 'main',
                    'body': {'type': 'slider', 'model': 'lamp.level', 'min': 0, 'max': 100},
                  },
                },
              },
              invoke: (keyExchange, procedure, arg) async {
                if (keyExchange != exchange) throw StateError('Wrong provider');
                if (procedure == 'org.example.lighting.runtime.describe') {
                  return [
                    {
                      'capability': capability,
                      'service': {
                        'id': 'light/1',
                        'properties': {
                          'level': {'type': 'integer', 'writable': true, 'min': 0, 'max': 100},
                        },
                      },
                      'routes': {'level': route},
                    },
                  ];
                }
                if (procedure != route) throw StateError("Wrong route");
                if (arg == null) {
                  reads++;
                  if (reads == 1) return {'epoch': 'a'};
                } else {
                  final edit = arg as Map;
                  if (edit["epoch"] != "a" || edit["base_revision"] != revision) throw StateError("Stale edit");
                  value = edit['value'];
                  revision++;
                  writes++;
                }
                return {'epoch': 'a', 'value': value, 'revision': revision};
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(reads, 0);
    await tester.tap(find.text('Allow once'));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(reads, 1);
    expect(find.byType(legacy.Slider), findsNothing, reason: 'a malformed reply is not a reading');
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    legacy.Slider control() => tester.widget<legacy.Slider>(find.byType(legacy.Slider));
    expect(control().value, 35);
    control().onChanged!(60);
    await tester.pumpAndSettle();
    expect(writes, 1);
    expect(value, 60);
    enabled = false;
    control().onChanged!(70);
    await tester.pumpAndSettle();
    expect(writes, 1);
    expect(find.byType(legacy.Slider), findsNothing);
    enabled = true;
    expect(reconnects, 0);
    expect(find.text('This app is unavailable.'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    expect(reconnects, 1);
    await tester.pumpAndSettle();
    expect(find.text('Allow once'), findsOneWidget);

    // Flutter draws no frames in the background, so nothing is pumped before the app returns.
    final foreground = AppForeground.instance.isForeground;
    addTearDown(() => foreground.value = true);
    Future<void> leaveAndReturn() async {
      foreground.value = false;
      await tester.idle();
      foreground.value = true;
      await tester.pumpAndSettle();
      expect(find.text('Allow once'), findsOneWidget);
      expect(find.byType(legacy.Slider), findsNothing);
    }

    await tester.tap(find.text('Allow once'));
    await leaveAndReturn();
    await tester.tap(find.text('Allow once'));
    await tester.pumpAndSettle();
    control().onChanged!(80);
    await leaveAndReturn();
    expect(writes, 1);
    final before = reads;
    await tester.pump(const Duration(seconds: 4));
    expect(reads, before);
    await tester.pumpWidget(const SizedBox());
  });
}
