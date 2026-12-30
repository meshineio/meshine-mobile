import 'package:deskconn_mobile_app/core/terminal/terminal_links.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghostty_dart_xterm/core.dart';

void main() {
  String? linkIn(String line, String tapOn) {
    final terminal = Terminal()..write(line);
    return TerminalLinks.urlAt(terminal, CellOffset(line.indexOf(tapOn), 0));
  }

  test('link offsets include wrapped rows and count a non-BMP glyph by cells', () {
    final terminal = Terminal()..resize(12, 5);
    addTearDown(terminal.dispose);
    terminal.write('👍 https://example.org');
    final ranges = TerminalLinks.linkRanges(terminal, 1, 1);
    expect(ranges, [BufferRangeLine(const CellOffset(3, 0), const CellOffset(10, 1))]);
  });

  test("Python's IPv6 server address is a link, without the closing bracket", () {
    const line = 'Serving HTTP on :: port 8000 (http://[::]:8000/) ...';
    expect(linkIn(line, '8000/'), 'http://[::]:8000/');
  });

  test('ordinary links still stop at brackets and trailing punctuation', () {
    expect(linkIn('see [https://example.com/a] now', 'example'), 'https://example.com/a');
    expect(linkIn('Local: http://localhost:3000/, ready', 'localhost'), 'http://localhost:3000/');
  });
}
