import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ghostty_dart_xterm/xterm.dart';

import 'terminal_links.dart';
import 'terminal_theme.dart';

class TerminalLinkHighlighter {
  TerminalLinkHighlighter({required this.terminal, required this.controller, required this.firstVisibleRow}) {
    terminal.addListener(schedule);
    schedule();
  }

  static const settleDelay = Duration(milliseconds: 100);
  static const maxDelay = Duration(milliseconds: 500);

  final Terminal terminal;
  final TerminalController controller;
  final int? Function() firstVisibleRow;

  final List<TerminalUnderline> _underlines = [];
  Timer? _settle;
  Timer? _deadline;

  @visibleForTesting
  List<BufferRange?> get ranges => [for (final underline in _underlines) underline.range];

  void schedule() {
    _settle?.cancel();
    _settle = Timer(settleDelay, _scan);
    _deadline ??= Timer(maxDelay, _scan);
  }

  void _cancelTimers() {
    _settle?.cancel();
    _deadline?.cancel();
    _settle = _deadline = null;
  }

  void _scan() {
    _cancelTimers();
    final top = firstVisibleRow();
    if (top == null) return;
    final buffer = terminal.buffer;
    final screen = terminal.viewHeight;
    final wanted = TerminalLinks.linkRanges(terminal, top - screen, top + 2 * screen).toSet();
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
    _cancelTimers();
    terminal.removeListener(schedule);
    for (final underline in _underlines) {
      underline.dispose();
    }
    _underlines.clear();
  }
}
