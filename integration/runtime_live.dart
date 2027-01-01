import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:deskconn_mobile_app/core/runtime/meshine.dart';
import 'package:deskconn_mobile_app/core/runtime/resource_monitor.dart';
import 'package:meshine_runtime/runtime_session.dart';

Future<void> main() async {
  final replies = StreamIterator(stdin.transform(utf8.decoder).transform(const LineSplitter()));
  Future<Object?> request(String procedure, Object args) async {
    stdout.writeln(jsonEncode({'procedure': procedure, 'args': args}));
    if (!await replies.moveNext()) throw StateError('Host disconnected');
    return jsonDecode(replies.current) ?? (throw StateError('Unavailable'));
  }

  final session = RuntimeSession(DynamicLibrary.open(Platform.environment['MESHINE_RUNTIME']!));
  try {
    await loadMeshineApp(
      call: request,
      session: session,
      id: 'runtime-system',
      grants: {'system': resourceMonitorGrant()},
    );
    final done = Completer<void>();
    var index = 0;
    late void Function() stop;
    stop = subscribeResourceMonitor(request, (command) {
      final response = session.send(command);
      final rows = response['tree']['Column'] as List;
      if (response['calls'].isNotEmpty || response['writes'].isNotEmpty) throw StateError('Unexpected effect');
      if (index == 1) {
        if (rows.single['Text'] != 'Resource Monitor unavailable') throw StateError('Expected offline view');
      } else if (rows.length < 2 ||
          !rows[0]['Text'].startsWith('Processes: ') ||
          !rows[1]['Keyed']['child']['Column'][1]['Text'].endsWith(' MiB')) {
        throw StateError('Missing process data');
      }
      if (++index == 3) {
        stop();
        done.complete();
      }
    }, interval: const Duration(milliseconds: 50));
    await done.future;
  } finally {
    await replies.cancel();
    session.dispose();
  }
}
