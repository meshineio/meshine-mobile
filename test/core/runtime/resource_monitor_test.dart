import 'dart:async';

import 'package:deskconn_mobile_app/core/runtime/resource_monitor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final row = {'pid': 7, 'name': 'Editor', 'mem_rss': 2500000, 'user': 'private', 'cmdline': 'private'};
  final page = {
    'total': 100,
    'processes': [row],
  };

  testWidgets('publishes only approved fields, clears failures and recovers', (tester) async {
    final requests = <Object>[];
    final samples = <dynamic>[];
    final stop = subscribeResourceMonitor((procedure, args) async {
      requests.add([procedure, args]);
      final count = requests.length;
      if (count == 2) throw StateError('unavailable');
      if (count == 3) {
        return {
          'total': 2,
          'processes': [row, row],
        };
      }
      return page;
    }, (cmd) => samples.add(cmd['values']));
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 2));
    }
    stop();
    expect(
      requests,
      List.filled(4, [
        'com.deskconn.process.list',
        {'limit': 20, 'sort': 'mem'},
      ]),
    );
    final healthy = {
      'online': true,
      'stale': false,
      'processCount': 100,
      'processes': [
        {'pid': 7, 'name': 'Editor', 'memoryMiB': 2},
      ],
    };
    final offline = resourceMonitorGrant()['snapshot'];
    expect(samples, [healthy, offline, offline, healthy]);
  });

  testWidgets('slow reads and replies after disposal cannot publish', (tester) async {
    final pending = <Completer<Object?>>[];
    final samples = <dynamic>[];
    final stop = subscribeResourceMonitor((_, args) {
      final reply = Completer<Object?>();
      pending.add(reply);
      return reply.future;
    }, (cmd) => samples.add(cmd['values']));
    await tester.pump(const Duration(seconds: 12));
    expect(pending.length, 1);
    pending.first.complete(page);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(pending.length, 2);
    stop();
    pending.last.complete(page);
    await tester.pump(const Duration(seconds: 15));
    expect(samples, [resourceMonitorGrant()['snapshot']]);
  });
}
