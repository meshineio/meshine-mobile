import 'package:ghostty_dart_xterm/core.dart';

class TerminalLinks {
  TerminalLinks._();

  // Brackets end a link, except around an IPv6 host such as `http://[::]:8000/`, which Python's
  // http.server prints.
  static final RegExp _pattern = RegExp(
    r'(?:https?://\[[0-9a-f:.]+\][^\s<>"`\[\]{}|\\^]*|(?:https?://|ftp://|www\.)[^\s<>"`\[\]{}|\\^]+)',
    caseSensitive: false,
  );

  static const String _trailing = '.,;:!?)]}\'"';

  static String? urlAt(Terminal terminal, CellOffset cell) {
    final buffer = terminal.buffer;
    final lines = buffer.lines;
    if (cell.y < 0 || cell.y >= lines.length) return null;

    var startLine = cell.y;
    while (startLine > 0 && lines[startLine].isWrapped) {
      startLine--;
    }

    final builder = StringBuffer();
    var index = -1;
    for (var line = startLine; line < lines.length; line++) {
      if (line == cell.y) index = builder.length + cell.x;
      builder.write(_lineText(lines[line], buffer.viewWidth));
      if (line + 1 >= lines.length || !lines[line + 1].isWrapped) break;
    }
    if (index < 0) return null;

    final text = builder.toString();
    for (final match in _pattern.allMatches(text)) {
      var end = match.end;
      while (end > match.start && _trailing.contains(text[end - 1])) {
        end--;
      }
      if (index >= match.start && index < end) {
        return text.substring(match.start, end);
      }
    }
    return null;
  }

  static String _lineText(BufferLine line, int width) {
    final builder = StringBuffer();
    for (var x = 0; x < width; x++) {
      final codePoint = line.getCodePoint(x);
      builder.writeCharCode(codePoint == 0 ? 0x20 : codePoint);
    }
    return builder.toString();
  }

  static List<BufferRangeLine> linkRanges(Terminal terminal, int firstRow, int lastRow) {
    final ranges = <BufferRangeLine>[];
    final buffer = terminal.buffer;
    final lines = buffer.lines;
    if (lines.length == 0) return ranges;

    final width = buffer.viewWidth;
    var row = firstRow.clamp(0, lines.length - 1);
    while (row > 0 && lines[row].isWrapped) {
      row--;
    }

    while (row < lines.length && row <= lastRow) {
      final builder = StringBuffer();
      var last = row;
      while (true) {
        final line = lines[last];
        for (var col = 0; col < width; col++) {
          final codePoint = line.getCodePoint(col);
          // Only the match positions matter here. Keep one UTF-16 unit
          // per cell, even when a glyph would occupy a surrogate pair.
          final unit = codePoint > 0xffff ? 0xfffd : codePoint;
          builder.writeCharCode(unit == 0 ? 0x20 : unit);
        }
        last++;
        if (last >= lines.length || !lines[last].isWrapped) break;
      }

      final text = builder.toString();
      for (final match in _pattern.allMatches(text)) {
        var stop = match.end;
        while (stop > match.start && _trailing.contains(text[stop - 1])) {
          stop--;
        }
        if (stop == match.start) continue;
        final start = CellOffset(match.start % width, row + match.start ~/ width);
        final end = CellOffset((stop - 1) % width + 1, row + (stop - 1) ~/ width);
        ranges.add(BufferRangeLine(start, end));
      }
      row = last;
    }
    return ranges;
  }

  static String textIn(Buffer buffer, BufferRange range) {
    final selected = range.normalized;
    final lines = buffer.lines;
    final builder = StringBuffer();
    for (final segment in selected.toSegments()) {
      if (segment.line < 0 || segment.line >= lines.length) continue;
      final line = lines[segment.line];
      if (segment.line != selected.begin.y && !line.isWrapped) builder.write('\n');
      final end = segment.end ?? line.length;
      var first = segment.start ?? 0;
      if (first > 0 && first < line.length && line.getWidth(first - 1) == 2) first--;
      for (var x = first; x < end && x < line.length; x++) {
        final codePoint = line.getCodePoint(x);
        if (codePoint == 0) continue;
        builder.writeCharCode(codePoint);
        builder.write(line.getCombiningCharacters(x) ?? '');
      }
    }
    return builder.toString();
  }
}
