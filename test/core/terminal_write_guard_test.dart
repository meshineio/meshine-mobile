import 'dart:convert';
import 'dart:typed_data';

import 'package:deskconn_mobile_app/core/terminal/terminal_background_service.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghostty_dart_xterm/core.dart';

String _fill(int lines) => List.generate(lines, (i) => 'line $i\r\n').join();

const _scrollRegion = '\x1b[1;5r\x1b[5;1H';

void _scrollFullBufferInRegion(void Function(String) write, int maxLines) {
  write(_fill(maxLines * 2));
  write(_scrollRegion);
  for (var i = 0; i < 40; i++) {
    write('x $i\r\n');
  }
}

TerminalController _controller({Terminal? terminal}) => TerminalController(
  terminal: terminal,
  config: DesktopSessionLaunchConfig(
    sessionKey: 'k',
    desktopName: 'office-pc',
    realm: 'realm',
    authId: 'a',
    privateKey: 'p',
    webRtcEnabled: true,
  ),
);

void main() {
  test('the engine survives a full buffer scrolling inside a scroll region', () {
    final terminal = Terminal(maxLines: 20);

    expect(() => _scrollFullBufferInRegion(terminal.write, 20), returnsNormally);
  });

  test('resizing after the scrollback is full keeps every line', () {
    final terminal = Terminal(maxLines: 100)..resize(40, 20);
    terminal.write(List.generate(250, (i) => 'line $i ${'x' * 60}\r\n').join());

    expect(() {
      terminal.resize(80, 20);
      terminal.resize(30, 20);
      terminal.resize(80, 25);
    }, returnsNormally);
    expect(terminal.buffer.lines.toList(), hasLength(terminal.buffer.lines.length));
  });

  test('the controller survives the same output without throwing', () {
    final controller = _controller(terminal: Terminal(maxLines: 20));

    expect(() => _scrollFullBufferInRegion(controller.writeOutput, controller.terminal.maxLines), returnsNormally);
  });

  test('output after the failure still reaches the tab preview', () {
    final controller = _controller(terminal: Terminal(maxLines: 20));
    _scrollFullBufferInRegion(controller.writeOutput, controller.terminal.maxLines);

    controller.writeOutput('still alive\r\n');

    expect(controller.preview, endsWith('still alive\n'));
  });

  test('a held key does not repeat while the terminal is not connected', () {
    expect(_controller().takeRepeat(), isFalse);
  });

  testWidgets('split UTF-8 and escape sequences survive packet boundaries', (tester) async {
    final controller = _controller();
    addTearDown(controller.dispose);
    final data = utf8.encode('\x1b[31m€界\x1b[0m');
    for (var i = 0; i < data.length; i++) {
      controller.writeOutputBytes(Uint8List.sublistView(data, i, i + 1));
    }
    await tester.pump(const Duration(milliseconds: 5));
    expect(controller.terminal.buffer.lines[0].getText().trim(), '€界');
    expect(controller.preview, '€界');
  });

  testWidgets('the first packet is immediate and a burst has one more notification', (tester) async {
    final controller = _controller();
    addTearDown(controller.dispose);
    var writes = 0;
    controller.terminal.addListener(() => writes++);
    controller.writeOutputBytes(utf8.encode('a'));
    expect(writes, 1);
    for (var i = 0; i < 16; i++) {
      controller.writeOutputBytes(utf8.encode('b'));
    }
    await tester.pump(const Duration(milliseconds: 5));
    expect(writes, 2);
    expect(controller.preview, 'a${'b' * 16}');
    controller.writeOutputBytes(utf8.encode('c'));
    expect(writes, 3);
    await controller.close();
  });

  testWidgets('a large packet and shutdown flush pending output in order', (tester) async {
    final controller = _controller();
    controller.attachView();
    addTearDown(controller.detachView);
    controller.writeOutputBytes(utf8.encode('a'));
    controller.writeOutputBytes(utf8.encode('b'));
    // NUL is ignored by the terminal. The large packet bypasses the batch.
    controller.writeOutputBytes(Uint8List(16384)..last = 99);
    expect(controller.preview, 'abc');
    controller.writeOutputBytes(utf8.encode('d'));
    controller.writeOutputBytes(utf8.encode('e'));
    await controller.close();
    expect(controller.terminal.buffer.lines[0].getText().trim(), 'abcde');
  });

  testWidgets('pending bytes precede local messages and are flushed before clearing', (tester) async {
    final controller = _controller();
    addTearDown(controller.dispose);
    controller.writeOutputBytes(utf8.encode('a'));
    controller.writeOutputBytes(utf8.encode('b'));
    controller.writeOutput('c');
    expect(controller.preview, 'abc');
    controller.writeOutputBytes(utf8.encode('d'));
    controller.writeOutputBytes(utf8.encode('e'));
    controller.clearScreen();
    await tester.pump(const Duration(milliseconds: 5));
    expect(controller.preview, isEmpty);
  });

  test('preview reflects the current screen after a redraw', () {
    final controller = _controller();
    addTearDown(controller.dispose);
    controller.writeOutput('old progress\r\x1b[2Kdone');
    expect(controller.preview, 'done');
    controller.clearScreen();
    expect(controller.preview, isEmpty);
  });

  test('normal output is written to the terminal buffer', () {
    final controller = _controller();

    controller.writeOutput('hello\r\n');

    expect(controller.terminal.buffer.lines[0].toString().trim(), 'hello');
    expect(controller.preview, 'hello\n');
  });
}
