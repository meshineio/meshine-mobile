import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ghostty_dart_xterm/xterm.dart';

import 'terminal_links.dart';
import 'terminal_theme.dart';

class TerminalLinkHighlighter {
  TerminalLinkHighlighter({required this.terminal, required this.controller, required this.firstVisibleRow}) {
    enabled = true;
  }

  static const settleDelay = Duration(milliseconds: 100);
  static const maxDelay = Duration(milliseconds: 500);

  final Terminal terminal;
  final TerminalController controller;
  final int? Function() firstVisibleRow;

  final List<TerminalUnderline> _underlines = [];
  bool _enabled = false;
  Timer? _timer;
  int _changes = 0;

  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    if (value) {
      terminal.addListener(schedule);
      _startTimer();
    } else {
      terminal.removeListener(schedule);
      _timer?.cancel();
      _timer = null;
      _changes = 0;
    }
  }

  @visibleForTesting
  List<BufferRange?> get ranges => [for (final underline in _underlines) underline.range];

  void schedule() {
    if (!_enabled) return;
    _changes++;
    _startTimer();
  }

  // Use one timer for a burst instead of restarting a timer on every write.
  // Let busy output settle, but still refresh links during a long stream.
  void _startTimer() {
    _timer ??= Timer.periodic(settleDelay, (timer) {
      final busy = _changes > 1;
      _changes = 0;
      if (busy && settleDelay * timer.tick < maxDelay) return;
      timer.cancel();
      _timer = null;
      _scan();
    });
  }

  void _scan() {
    final top = firstVisibleRow();
    if (top == null) return;
    final buffer = terminal.buffer;
    final screen = terminal.viewHeight;
    final wanted = TerminalLinks.linkRanges(terminal, top, top + screen - 1).toSet();
    _underlines.removeWhere((underline) {
      if (wanted.remove(underline.rangeFor(buffer))) return false;
      underline.dispose();
      return true;
    });
    for (final range in wanted) {
      _underlines.add(
        controller.underline(
          p1: buffer.createAnchorFromOffset(range.begin),
          p2: buffer.createAnchorFromOffset(range.end),
          color: kTerminalAccent,
        ),
      );
    }
  }

  void dispose() {
    enabled = false;
    for (final underline in _underlines) {
      underline.dispose();
    }
    _underlines.clear();
  }
}
