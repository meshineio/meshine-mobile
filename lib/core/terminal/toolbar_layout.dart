import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum ToolbarLayout { compact, standard, extended }

/// How many rows of shortcut keys the terminals show, shared by every tab and kept across launches.
class ToolbarLayoutSetting extends ChangeNotifier {
  @visibleForTesting
  ToolbarLayoutSetting();

  static ToolbarLayoutSetting instance = ToolbarLayoutSetting();

  static const layoutKey = 'terminal_toolbar_layout';
  static const expandedKey = 'terminal_toolbar_expanded';

  ToolbarLayout _layout = ToolbarLayout.standard;
  ToolbarLayout _expanded = ToolbarLayout.standard;
  Future<void>? _loading;
  bool _chosen = false;

  ToolbarLayout get layout => _layout;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (_chosen) return;
    final saved = ToolbarLayout.values.asNameMap();
    _layout = saved[prefs.getString(layoutKey)] ?? _layout;
    final expanded = saved[prefs.getString(expandedKey)];
    if (expanded != null && expanded != ToolbarLayout.compact) _expanded = expanded;
    if (_layout != ToolbarLayout.compact) _expanded = _layout;
    notifyListeners();
  }

  void choose(ToolbarLayout layout) {
    _chosen = true;
    if (layout == _layout) return;
    _layout = layout;
    if (layout != ToolbarLayout.compact) _expanded = layout;
    notifyListeners();
    unawaited(_save());
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(layoutKey, _layout.name);
    await prefs.setString(expandedKey, _expanded.name);
  }

  /// Collapses to one row, or goes back to the rows shown before.
  void toggle() => choose(_layout == ToolbarLayout.compact ? _expanded : ToolbarLayout.compact);

  /// Shows one row more or less, within the three layouts.
  void step(int rows) => choose(ToolbarLayout.values[(_layout.index + rows).clamp(0, ToolbarLayout.values.length - 1)]);
}
