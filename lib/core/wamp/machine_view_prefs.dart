import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How the machines can be ordered.
enum MachineSort {
  name('Name'),
  availability('Availability'),
  lastAccessed('Last accessed');

  const MachineSort(this.label);

  final String label;
}

/// The machine list's view and order, and when each machine was last opened on this device.
/// One for the app, so the home screen and the switcher over a desktop always match.
class MachineViewPrefs extends ChangeNotifier {
  MachineViewPrefs._();

  static MachineViewPrefs instance = MachineViewPrefs._();

  /// A fresh, unloaded instance, for tests.
  @visibleForTesting
  static void reset() => instance = MachineViewPrefs._();

  static const _listKey = 'machines_list_view';
  static const _sortKey = 'machines_sort';
  static const _accessedKey = 'machines_last_accessed';

  bool _list = false;
  MachineSort _sort = MachineSort.name;
  Map<String, int> _accessed = {};
  Future<void>? _loading;

  /// Rows rather than cards.
  bool get list => _list;
  MachineSort get sort => _sort;

  /// When [realm] was last opened on this device, in milliseconds since the epoch, or null if never.
  int? lastAccessed(String realm) => _accessed[realm];

  /// Reads the saved choices once; later calls wait for the same read.
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    _list = prefs.getBool(_listKey) ?? _list;
    _sort = MachineSort.values.asNameMap()[prefs.getString(_sortKey)] ?? _sort;
    try {
      final saved = jsonDecode(prefs.getString(_accessedKey) ?? '{}') as Map<String, dynamic>;
      // Opened while the read was under way: keep that.
      _accessed = {for (final e in saved.entries) e.key: (e.value as num).toInt(), ..._accessed};
    } catch (_) {
      // A damaged record only costs the order; it is rewritten on the next open.
    }
    notifyListeners();
  }

  Future<void> setList(bool list) async {
    if (_list == list) return;
    _list = list;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setBool(_listKey, list);
  }

  Future<void> setSort(MachineSort sort) async {
    if (_sort == sort) return;
    _sort = sort;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setString(_sortKey, sort.name);
  }

  /// Notes that [realm] was opened now.
  Future<void> recordAccess(String realm, {DateTime? now}) async {
    await load();
    _accessed = {..._accessed, realm: (now ?? DateTime.now()).millisecondsSinceEpoch};
    notifyListeners();
    await (await SharedPreferences.getInstance()).setString(_accessedKey, jsonEncode(_accessed));
  }
}
