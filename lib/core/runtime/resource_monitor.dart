import 'dart:async';

typedef _Map = Map<String, dynamic>;

_Map _unavailable() => {'online': false, 'stale': true, 'processCount': 0, 'processes': []};

Map<String, dynamic> resourceMonitorGrant() => {
  'service': {
    'id': 'io.meshine.system/1',
    'properties': {
      'processCount': {'type': 'integer', 'min': 0},
      'processes': {'type': 'list'},
      'online': {'type': 'boolean'},
      'stale': {'type': 'boolean'},
    },
  },
  'snapshot': _unavailable(),
};

const _limit = 20;

bool _counter(dynamic value) => value is int && value >= 0 && value <= 9007199254740991;

_Map _snapshot(Object? input) {
  if (input is! Map || !_counter(input['total'])) return _unavailable();
  final rows = input['processes'];
  if (rows is! List || rows.length > _limit || rows.length > input['total']) return _unavailable();
  final seen = <int>{};
  final processes = <_Map>[];
  for (final row in rows) {
    if (row is! Map ||
        !_counter(row['pid']) ||
        !seen.add(row['pid']) ||
        row['name'] is! String ||
        !_counter(row['mem_rss'])) {
      return _unavailable();
    }
    processes.add({'pid': row['pid'], 'name': row['name'], 'memoryMiB': row['mem_rss'] ~/ 1048576});
  }
  return {'online': true, 'stale': false, 'processCount': input['total'], 'processes': processes};
}

/// Each read must acquire the current authorized session and use the host's encrypted call.
void Function() subscribeResourceMonitor(
  Future<Object?> Function(String procedure, Map<String, dynamic> args) read,
  void Function(Map<String, dynamic> command) publish, {
  Duration interval = const Duration(seconds: 2),
}) {
  if (interval <= Duration.zero) throw ArgumentError('Invalid polling interval');
  var stopped = false;
  Timer? timer;
  Future<void> poll() async {
    var expired = false;
    timer = Timer(const Duration(seconds: 10), () {
      expired = true;
      publish({'op': 'snapshot', 'alias': 'system', 'values': _unavailable()});
    });
    _Map values;
    try {
      values = _snapshot(await read('com.deskconn.process.list', {'limit': _limit, 'sort': 'mem'}));
    } catch (_) {
      values = _unavailable();
    }
    if (stopped) return;
    timer?.cancel();
    if (!expired) publish({'op': 'snapshot', 'alias': 'system', 'values': values});
    if (!stopped) timer = Timer(interval, poll);
  }

  unawaited(poll());
  return () {
    stopped = true;
    timer?.cancel();
  };
}
