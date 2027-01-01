import 'package:material_ui/material_ui.dart';

enum DesktopAppKind { terminal, fileExplorer, textEditor, resourceMonitor, portForward, vpn, network, manifest }

/// An app opened on a machine: shown full screen, or minimized to Recents.
class DesktopWindowEntry {
  final String id;
  final DesktopAppKind kind;
  final String? category;
  final String title;
  final IconData icon;
  final Color iconColor;
  final Widget content;

  /// Higher is more recently shown.
  int zIndex;
  bool minimized;

  DesktopWindowEntry({
    required this.id,
    required this.kind,
    this.category,
    required this.title,
    required this.icon,
    required this.iconColor,
    required this.content,
    required this.zIndex,
    this.minimized = false,
  });
}

/// The apps open on a machine, for the app on screen, Recents and notifications.
class DesktopWindowManager extends ChangeNotifier {
  final List<DesktopWindowEntry> _windows = [];
  int _nextZ = 0;

  List<DesktopWindowEntry> get windows => List.unmodifiable(_windows);

  DesktopWindowEntry? _find(DesktopAppKind kind, String? category) {
    for (final w in _windows) {
      if (w.kind == kind && w.category == category) return w;
    }
    return null;
  }

  DesktopWindowEntry? byId(String id) {
    for (final w in _windows) {
      if (w.id == id) return w;
    }
    return null;
  }

  List<DesktopWindowEntry> instancesOf(DesktopAppKind kind) {
    return _windows.where((w) => w.kind == kind).toList();
  }

  /// Opens [kind], or shows it again if it is already open.
  DesktopWindowEntry open(
    DesktopAppKind kind, {
    String? category,
    required String title,
    required IconData icon,
    required Color iconColor,
    required Widget content,
  }) {
    final existing = _find(kind, category);
    if (existing != null) {
      existing.minimized = false;
      existing.zIndex = ++_nextZ;
      notifyListeners();
      return existing;
    }

    final entry = DesktopWindowEntry(
      id: '${kind.name}:${category ?? ''}:${DateTime.now().microsecondsSinceEpoch}',
      kind: kind,
      category: category,
      title: title,
      icon: icon,
      iconColor: iconColor,
      content: content,
      zIndex: ++_nextZ,
    );
    _windows.add(entry);
    notifyListeners();
    return entry;
  }

  void close(String id) {
    _windows.removeWhere((w) => w.id == id);
    notifyListeners();
  }

  void minimize(String id) {
    final entry = byId(id);
    if (entry == null) return;
    entry.minimized = true;
    notifyListeners();
  }

  void restore(String id) {
    final entry = byId(id);
    if (entry == null) return;
    entry.minimized = false;
    entry.zIndex = ++_nextZ;
    notifyListeners();
  }
}
