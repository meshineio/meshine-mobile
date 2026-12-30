import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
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

  /// The underlines, each with the text it was made for.
  final Map<TerminalUnderline, String> _underlines = {};
  bool _enabled = false;
  Timer? _timer;
  int _changes = 0;
  int? _frameCallback;

  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    if (value) {
      terminal.addListener(_onTerminalChanged);
      _startTimer();
    } else {
      terminal.removeListener(_onTerminalChanged);
      if (_frameCallback case final id?) SchedulerBinding.instance.cancelFrameCallbackWithId(id);
      _frameCallback = null;
      _timer?.cancel();
      _timer = null;
      _changes = 0;
    }
  }

  @visibleForTesting
  List<BufferRange?> get ranges => [for (final underline in _underlines.keys) underline.range];

  void _onTerminalChanged() {
    schedule();
    if (_underlines.isEmpty) return;
    _frameCallback ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
      _frameCallback = null;
      _removeStale();
    });
  }

  // An underline follows its cells, but a program that redraws its rows moves
  // the text to other cells. Don't wait for the next scan to remove it.
  void _removeStale() {
    final buffer = terminal.buffer;
    _underlines.removeWhere((underline, text) {
      final range = underline.rangeFor(buffer);
      if (range != null && TerminalLinks.textIn(buffer, range) == text) return false;
      underline.dispose();
      return true;
    });
  }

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
    _underlines.removeWhere((underline, _) {
      if (wanted.remove(underline.rangeFor(buffer))) return false;
      underline.dispose();
      return true;
    });
    for (final range in wanted) {
      final underline = controller.underline(
        p1: buffer.createAnchorFromOffset(range.begin),
        p2: buffer.createAnchorFromOffset(range.end),
        color: kTerminalAccent,
      );
      _underlines[underline] = TerminalLinks.textIn(buffer, range);
    }
  }

  void dispose() {
    enabled = false;
    for (final underline in _underlines.keys) {
      underline.dispose();
    }
    _underlines.clear();
  }
}
