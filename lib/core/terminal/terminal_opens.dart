import 'dart:async';

import 'package:flutter/foundation.dart';

import 'terminal_background_service.dart';

/// A file or folder a desktop asked this device to open, from `desk open` in one of its terminals.
class TerminalOpenRequest {
  TerminalOpenRequest({required this.config, required this.path});

  /// The desktop it's on.
  final DesktopSessionLaunchConfig config;

  /// Its absolute path on the desktop, which may be Windows.
  final String path;

  /// Its name, for showing.
  String get name {
    final parts = path.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty);
    return parts.isEmpty ? path : parts.last;
  }
}

/// The files and folders the desktops' terminals ask to open. One that comes from the terminal on
/// screen opens at once; the rest wait, for a banner to offer, so that nothing interrupts what the
/// user is doing. Only one opens at a time: those that come meanwhile wait too.
class TerminalOpens extends ChangeNotifier {
  TerminalOpens({this.opener});

  static final instance = TerminalOpens();

  /// The most that wait: past it, the oldest are dropped.
  static const maxWaiting = 50;

  /// Opens a request, done once the user is back from it.
  Future<void> Function(TerminalOpenRequest request)? opener;

  final List<TerminalOpenRequest> _waiting = [];
  bool _opening = false;

  List<TerminalOpenRequest> get waiting => List.unmodifiable(_waiting);

  /// One is open, or opening, now.
  bool get isOpening => _opening;

  /// Takes a request from a terminal, which is [onScreen] if the user sees it now.
  void receive(TerminalOpenRequest request, {required bool onScreen}) {
    _waiting.removeWhere((r) => r.config.realm == request.config.realm && r.path == request.path);
    if (onScreen && !_opening && opener != null) {
      unawaited(_open(request));
      notifyListeners();
      return;
    }
    _waiting.add(request);
    if (_waiting.length > maxWaiting) _waiting.removeRange(0, _waiting.length - maxWaiting);
    notifyListeners();
  }

  /// Opens the first that waits, unless one is open already.
  void openNext() {
    if (_opening || _waiting.isEmpty || opener == null) return;
    unawaited(_open(_waiting.removeAt(0)));
  }

  /// Drops every request that waits.
  void dismiss() {
    if (_waiting.isEmpty) return;
    _waiting.clear();
    notifyListeners();
  }

  Future<void> _open(TerminalOpenRequest request) async {
    _opening = true;
    notifyListeners();
    try {
      await opener!(request);
    } catch (e) {
      debugPrint('[TerminalOpens] opening ${request.path} failed: $e');
    } finally {
      _opening = false;
      notifyListeners();
    }
  }
}
