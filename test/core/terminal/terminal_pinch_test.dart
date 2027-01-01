import 'package:deskconn_mobile_app/core/terminal/terminal_background_service.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_controller.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_link_highlighter.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_links.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_registry.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_screen.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ghostty_dart_xterm/xterm.dart' hide TerminalController;
import 'package:ghostty_dart_xterm/xterm.dart' as xterm show TerminalController;

class _ReadyTerminalController extends TerminalController {
  _ReadyTerminalController(DesktopSessionLaunchConfig config) : super(config: config);

  @override
  bool get isActive => true;

  @override
  bool get isReady => true;

  @override
  void dispose({bool endSession = true}) {}
}

class _RecordingTerminalController extends TerminalController {
  _RecordingTerminalController()
    : super(
        config: DesktopSessionLaunchConfig(
          sessionKey: 'recording',
          desktopName: 'Desktop',
          realm: 'recording',
          authId: 'user',
          privateKey: 'key',
          webRtcEnabled: false,
        ),
      );

  final sent = <String>[];

  @override
  bool get isActive => true;

  @override
  void sendSpecialKey(String sequence) => sent.add(sequence);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<TerminalController> pump(WidgetTester tester, String realm) async {
    final controller = _ReadyTerminalController(
      DesktopSessionLaunchConfig(
        sessionKey: realm,
        desktopName: 'Desktop',
        realm: realm,
        authId: 'user',
        privateKey: 'key',
        webRtcEnabled: false,
      ),
    );
    TerminalRegistry().groupFor(realm).addTab(controller);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TerminalTabsView(realm: realm, desktopName: 'Desktop', webRtcEnabled: false, embedded: true),
        ),
      ),
    );
    await tester.pump();
    return controller;
  }

  double fontSize(WidgetTester tester) => tester.widget<TerminalView>(find.byType(TerminalView)).textStyle.fontSize;

  /// Moves two fingers, one above the other, from [from] to [to] pixels apart in small steps.
  Future<void> pinch(WidgetTester tester, double from, double to) async {
    final center = tester.getCenter(find.byType(TerminalView));
    final upper = await tester.startGesture(center - Offset(0, from / 2));
    final lower = await tester.startGesture(center + Offset(0, from / 2));
    for (var i = 1; i <= 20; i++) {
      final half = (from + (to - from) * i / 20) / 2;
      await upper.moveTo(center - Offset(0, half));
      await lower.moveTo(center + Offset(0, half));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await upper.up();
    await lower.up();
    await tester.pumpAndSettle();
  }

  testWidgets('the text follows even a small pinch, from 6 to 20', (tester) async {
    await pump(tester, 'pinch.size');
    expect(fontSize(tester), 12);

    await pinch(tester, 100, 110);
    expect(fontSize(tester), moreOrLessEquals(13.2));

    await pinch(tester, 300, 30);
    expect(fontSize(tester), 6);

    await pinch(tester, 30, 300);
    expect(fontSize(tester), 20);
  });

  testWidgets('the next terminal opens at the size of the last pinch', (tester) async {
    await pump(tester, 'pinch.first');
    await pinch(tester, 100, 150);
    expect(fontSize(tester), 18);

    await tester.pumpWidget(const SizedBox());
    await pump(tester, 'pinch.second');
    await tester.pump();
    expect(fontSize(tester), 18);
  });

  testWidgets('reopening a full-screen app keeps its rows', (tester) async {
    final controller = await pump(tester, 'pinch.rows');
    await pinch(tester, 300, 150);
    expect(fontSize(tester), 6);
    final terminal = controller.terminal..write('\x1b[?1049h\x1b[${controller.terminal.viewHeight};1Hbottom');
    final heights = <int>[];
    terminal.onResize = (_, height, _, _) => heights.add(height);
    final height = terminal.viewHeight;

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: TerminalTabsView(realm: 'pinch.rows', desktopName: 'Desktop', webRtcEnabled: false, embedded: true),
        ),
      ),
    );
    await tester.pump();
    expect(heights.where((h) => h < height), isEmpty);
    expect(terminal.buffer.lines[terminal.buffer.height - 1].toString(), contains('bottom'));
  });

  testWidgets('a second finger stops the scroll of the first', (tester) async {
    final controller = await pump(tester, 'pinch.scroll');
    controller.terminal.write('\x1b[?1049h');
    await tester.pump();
    final sent = <String>[];
    controller.terminal.onOutput = sent.add;

    final center = tester.getCenter(find.byType(TerminalView));
    final first = await tester.startGesture(center);
    for (var i = 1; i <= 5; i++) {
      await first.moveBy(const Offset(0, -20));
      await tester.pump();
    }
    expect(sent, isNotEmpty);
    sent.clear();

    final second = await tester.startGesture(center + const Offset(0, 100));
    await tester.pump();
    final before = fontSize(tester);
    for (var i = 1; i <= 5; i++) {
      await first.moveBy(const Offset(0, -20));
      await tester.pump();
    }
    expect(sent, isEmpty);
    expect(fontSize(tester), greaterThan(before));
    await first.up();
    await second.up();
    await tester.pumpAndSettle();
    sent.clear();

    await tester.drag(find.byType(TerminalView), const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(sent, isNotEmpty);
  });

  testWidgets('a pinch sends no scroll keys to a full-screen app; one finger still does', (tester) async {
    final controller = await pump(tester, 'pinch.input');
    controller.terminal.write('\x1b[?1049h');
    await tester.pump();
    final sent = <String>[];
    controller.terminal.onOutput = sent.add;

    await pinch(tester, 100, 300);
    expect(sent, isEmpty);

    await tester.drag(find.byType(TerminalView), const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(sent, isNotEmpty);
  });

  testWidgets('a long press selects a word and offers to copy it', (tester) async {
    final controller = await pump(tester, 'touch.select');
    controller.terminal.write('word ' * 2000);
    await tester.pumpAndSettle();

    await tester.longPress(find.byType(TerminalView));
    await tester.pumpAndSettle();
    expect(find.text('Copy'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the copy menu waits until the finger is up', (tester) async {
    final controller = await pump(tester, 'touch.menu');
    controller.terminal.write('word ' * 2000);
    await tester.pumpAndSettle();

    final finger = await tester.startGesture(tester.getCenter(find.byType(TerminalView)));
    await tester.pump(const Duration(seconds: 1));
    await finger.moveBy(const Offset(0, 40));
    await tester.pumpAndSettle();
    expect(tester.widget<TerminalView>(find.byType(TerminalView)).controller!.selection, isNotNull);
    expect(find.text('Copy'), findsNothing);

    await finger.up();
    await tester.pumpAndSettle();
    expect(find.text('Copy'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a scroll that turns into a pinch sends nothing more to the program', (tester) async {
    final controller = await pump(tester, 'pinch.both');
    controller.terminal.write('\x1b[?1049h');
    await tester.pump();
    final sent = <String>[];
    controller.terminal.onOutput = sent.add;

    final center = tester.getCenter(find.byType(TerminalView));
    final first = await tester.startGesture(center);
    for (var i = 1; i <= 5; i++) {
      await first.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(sent, isNotEmpty);
    final second = await tester.startGesture(center + const Offset(0, 60));
    await tester.pump(const Duration(milliseconds: 16));
    sent.clear();
    final before = fontSize(tester);
    for (var i = 1; i <= 8; i++) {
      await first.moveBy(const Offset(0, -10));
      await second.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(fontSize(tester), greaterThan(before));
    await second.up();
    await first.up();
    await tester.pumpAndSettle();
    expect(sent, isEmpty);

    await tester.drag(find.byType(TerminalView), const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(sent, isNotEmpty);
  });

  testWidgets('a tap on a link opens it and leaves the keyboard closed', (tester) async {
    final opened = <Object?>[];
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, (call) async {
      opened.add((call.arguments as Map)['url']);
      return true;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, null));
    final controller = await pump(tester, 'touch.link');
    controller.terminal.write('\x1b[?1000h\x1b[?1006h');
    final sent = <String>[];
    controller.terminal.onOutput = sent.add;
    final state = tester.state<TerminalViewState>(find.byType(TerminalView));
    controller.terminal.write('https://example.com/${'a' * 6000}');
    await tester.pumpAndSettle();
    state.closeKeyboard();
    await tester.pumpAndSettle();
    expect(state.hasInputConnection, isFalse);

    await tester.tap(find.byType(TerminalView));
    await tester.pumpAndSettle();
    expect(opened.single, startsWith('https://example.com/'));
    expect(sent, isEmpty);
    expect(state.hasInputConnection, isFalse);

    await tester.drag(find.byType(TerminalView), const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(sent, isNotEmpty);

    controller.terminal.write('plain text\r\n' * 100);
    await tester.pumpAndSettle();
    sent.clear();
    await tester.tap(find.byType(TerminalView));
    await tester.pumpAndSettle();
    expect(sent, hasLength(2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('links are underlined where they are, and no longer once they are gone', (tester) async {
    final terminal = Terminal()..resize(40, 10);
    final controller = xterm.TerminalController();
    var top = 0;
    final links = TerminalLinkHighlighter(terminal: terminal, controller: controller, firstVisibleRow: () => top);
    terminal.write('see https://a.example/x.\r\n');
    await tester.pump(TerminalLinkHighlighter.settleDelay);
    expect(links.ranges, [BufferRangeLine(const CellOffset(4, 0), const CellOffset(23, 0))]);

    terminal.write('plain\r\n' * 30);
    top = terminal.buffer.height - 10;
    await tester.pump(TerminalLinkHighlighter.settleDelay);
    expect(links.ranges, isEmpty);

    top = 0;
    links.schedule();
    await tester.pump(TerminalLinkHighlighter.settleDelay);
    expect(links.ranges, hasLength(1));

    terminal.write('\x1b[2J\x1b[3J\x1b[H');
    await tester.pump(TerminalLinkHighlighter.settleDelay);
    expect(links.ranges, isEmpty);
    links.dispose();
    controller.dispose();
    terminal.dispose();
  });

  testWidgets('a program that redraws its rows leaves no underline behind', (tester) async {
    final terminal = Terminal()..resize(40, 10);
    final controller = xterm.TerminalController();
    final links = TerminalLinkHighlighter(terminal: terminal, controller: controller, firstVisibleRow: () => 0);
    terminal.write('\x1b[?1049h\x1b[3;1Hsee https://a.example/x\x1b[8;1Hhttps://b.example');
    await tester.pump(TerminalLinkHighlighter.settleDelay);
    expect(links.ranges, hasLength(2));

    // It scrolls the first link up a row, and leaves the second one alone.
    terminal.write('\x1b[2;1Hsee https://a.example/x\x1b[3;1H\x1b[Kplain text');
    await tester.pump();
    expect(links.ranges, [BufferRangeLine(const CellOffset(0, 7), const CellOffset(17, 7))]);

    await tester.pump(TerminalLinkHighlighter.settleDelay);
    expect(links.ranges, hasLength(2));
    expect(links.ranges.last!.begin, const CellOffset(4, 1));
    links.dispose();
    controller.dispose();
    terminal.dispose();
  });

  testWidgets('busy output defers link scans up to the deadline', (tester) async {
    final terminal = Terminal();
    final controller = xterm.TerminalController();
    var scans = 0;
    final links = TerminalLinkHighlighter(
      terminal: terminal,
      controller: controller,
      firstVisibleRow: () {
        scans++;
        return 0;
      },
    );
    for (var i = 0; i < 5; i++) {
      expect(scans, 0);
      terminal.write('a');
      terminal.write('b');
      await tester.pump(TerminalLinkHighlighter.settleDelay);
    }
    expect(scans, 1);
    links.dispose();
    controller.dispose();
    terminal.dispose();
  });

  testWidgets('only visible links are scanned and hidden tabs resume with fresh links', (tester) async {
    final terminal = Terminal()..resize(40, 3);
    final controller = xterm.TerminalController();
    var scans = 0;
    final links = TerminalLinkHighlighter(
      terminal: terminal,
      controller: controller,
      firstVisibleRow: () {
        scans++;
        return 1;
      },
    );
    terminal.write('https://old.example\r\nhttps://visible.example\r\n\r\n\r\nhttps://below.example');
    await tester.pump(TerminalLinkHighlighter.settleDelay);
    expect(links.ranges, hasLength(1));
    expect(links.ranges.single!.begin.y, 1);
    links.enabled = false;
    terminal.write('more');
    await tester.pump(const Duration(seconds: 1));
    expect(scans, 1);
    links.enabled = true;
    await tester.pump(TerminalLinkHighlighter.settleDelay);
    expect(scans, 2);
    links.dispose();
    controller.dispose();
    terminal.dispose();
  });

  test('copied text keeps accents and whole emoji', () {
    final terminal = Terminal()..resize(40, 5);
    terminal.write('cafe\u0301 \u{1F44D}\u{1F3FD} ok\r\nnext');
    final text = TerminalLinks.textIn(terminal.buffer, BufferRangeLine(const CellOffset(0, 0), const CellOffset(4, 1)));
    expect(text, contains('cafe\u0301'));
    expect(text, contains('\u{1F44D}\u{1F3FD}'));
    expect(text, endsWith('\nnext'));
  });

  test('copied text keeps wide characters the selection only touches', () {
    final terminal = Terminal()..resize(40, 5);
    terminal.write('日本 ok');
    String copy(int from, int to) =>
        TerminalLinks.textIn(terminal.buffer, BufferRangeLine(CellOffset(from, 0), CellOffset(to, 0)));
    expect(copy(0, 3), '日本');
    expect(copy(0, 4), '日本');
    expect(copy(2, 3), '本');
    expect(copy(1, 4), '日本');
    expect(copy(4, 7), ' ok');
  });

  testWidgets('a tap dismisses the selection in a program that tracks the mouse', (tester) async {
    final controller = await pump(tester, 'touch.mouse');
    controller.terminal.write('word ' * 2000);
    controller.terminal.write('\x1b[?1000h\x1b[?1006h');
    await tester.pumpAndSettle();
    final center = tester.getCenter(find.byType(TerminalView));
    await tester.longPressAt(center);
    await tester.pumpAndSettle();
    expect(find.text('Copy'), findsOneWidget);
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(tester.widget<TerminalView>(find.byType(TerminalView)).controller!.selection, isNull);
    expect(find.text('Copy'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a tap that stops a fling keeps the selection', (tester) async {
    final controller = await pump(tester, 'touch.fling');
    controller.terminal.write('word ' * 6000);
    await tester.pumpAndSettle();
    final view = find.byType(TerminalView);
    await tester.longPress(view);
    await tester.pumpAndSettle();
    await tester.fling(view, const Offset(0, 40), 3000);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(tester.getCenter(view));
    await tester.pumpAndSettle();
    expect(tester.widget<TerminalView>(view).controller!.selection, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a tap at the edge dismisses a selection that starts off the screen', (tester) async {
    final controller = await pump(tester, 'touch.all');
    controller.terminal.write('${'word ' * 6000}\x1b[?1000h\x1b[?1006h');
    await tester.pumpAndSettle();
    final view = find.byType(TerminalView);
    final selecting = tester.widget<TerminalView>(view).controller!;
    final buffer = controller.terminal.buffer;
    selecting.setSelection(
      buffer.createAnchorFromOffset(const CellOffset(0, 0)),
      buffer.createAnchorFromOffset(CellOffset(1, buffer.height - 1)),
    );
    await tester.pumpAndSettle();
    expect(selecting.selection, isNotNull);
    await tester.tapAt(tester.getTopLeft(view) + const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(selecting.selection, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a triple click with a mouse keeps its selection', (tester) async {
    final controller = await pump(tester, 'mouse.triple');
    controller.terminal.write('word ' * 2000);
    await tester.pumpAndSettle();
    final view = find.byType(TerminalView);
    final center = tester.getCenter(view);
    for (var i = 0; i < 3; i++) {
      await tester.tapAt(center, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(tester.widget<TerminalView>(view).controller!.selection, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a finger put back during a pinch selects nothing', (tester) async {
    final controller = await pump(tester, 'pinch.again');
    controller.terminal.write('word ' * 2000);
    await tester.pumpAndSettle();
    final center = tester.getCenter(find.byType(TerminalView));
    final first = await tester.startGesture(center);
    final second = await tester.startGesture(center + const Offset(0, 80));
    await tester.pumpAndSettle();
    await second.up();
    await tester.pumpAndSettle();
    final again = await tester.startGesture(center + const Offset(0, 80));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<TerminalView>(find.byType(TerminalView)).controller!.selection, isNull);
    await again.up();
    await first.up();
    await tester.pumpWidget(const SizedBox());
  });

  test('a focus report does not use up CTRL', () {
    final controller = _RecordingTerminalController();
    controller
      ..listenForInput()
      ..ctrl = true;
    controller.terminal.onOutput!('\x1b[I');
    expect(controller.ctrl, isTrue);
    controller.terminal.onOutput!('c');
    expect(controller.ctrl, isFalse);
    expect(controller.sent, ['\x1b[I', '\x03']);
  });

  test('CTRL and ALT apply to the symbol keys of the toolbar', () {
    final controller = _RecordingTerminalController();
    for (final symbol in ['/', '-', '~', '|']) {
      controller
        ..ctrl = true
        ..sendTyped(symbol);
      expect(controller.ctrl, isFalse);
    }
    controller
      ..alt = true
      ..sendTyped('-')
      ..sendTyped('/');
    expect(controller.sent, ['\x1f', '\x1f', '\x1e', '\x1c', '\x1b-', '/']);
  });

  test('CTRL and ALT apply to one key, whatever sequence it sends', () {
    final controller = _RecordingTerminalController()..listenForInput();
    void press(String data, {bool ctrl = false, bool alt = false}) {
      controller
        ..ctrl = ctrl
        ..alt = alt;
      controller.terminal.onOutput!(data);
      expect(controller.ctrl || controller.alt, isFalse);
    }

    press('\x1b[D', alt: true);
    press('\x1b[D', ctrl: true);
    press('\x1b[99u', ctrl: true);
    press('\x1b[99;2:1;67u', ctrl: true, alt: true);
    press('\x1b[51:35;2u', ctrl: true);
    press('\x1b[8;14;8;1;0;1_', alt: true);
    press('\x1b[67;46;99;1;16;1_', ctrl: true);
    press('d', ctrl: true, alt: true);
    expect(controller.sent, [
      '\x1b\x1b[D',
      '\x1b[D',
      '\x1b[99;5u',
      '\x1b[99;8:1u',
      '\x1b[51:35;6u',
      '\x1b[8;14;8;1;2;1_',
      '\x1b[67;46;3;1;24;1_',
      '\x1b\x04',
    ]);
  });

  test('what the terminal sends by itself does not use up CTRL', () {
    final controller = _RecordingTerminalController()
      ..listenForInput()
      ..ctrl = true;
    final reports = [
      '\x1b[O',
      '\x1b[<0;3;4M',
      '\x1b[?62;22c',
      '\x1b[3;7R',
      '\x1b[0n',
      '\x1b]11;rgb:00/00/00\x07',
      '\x1b[200~abc\x1b[201~',
      '\x1b[97;1:3u',
      '\x1b[1;1:3D',
      '\x1b[67;46;99;0;0;1_',
      '\x1b[16;42;0;1;16;1_',
      '\x1b[57441;2u',
    ];
    reports.forEach(controller.terminal.onOutput!);
    expect(controller.sent, reports);
    expect(controller.ctrl, isTrue);
  });

  testWidgets('leaving the terminal drops its selection', (tester) async {
    final controller = await pump(tester, 'touch.leave');
    controller.terminal.write('word ' * 2000);
    await tester.pumpAndSettle();
    await tester.longPress(find.byType(TerminalView));
    await tester.pumpAndSettle();
    expect(find.text('Copy'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    final fresh = xterm.TerminalController();
    await tester.pumpWidget(MaterialApp(home: TerminalView(controller.terminal, controller: fresh)));
    await tester.pumpAndSettle();
    expect(fresh.selection, isNull);
    await tester.pumpWidget(const SizedBox());
    fresh.dispose();
  });

  testWidgets('a tap while text is selected does not open the link under it', (tester) async {
    final opened = <Object?>[];
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, (call) async {
      opened.add(call.method);
      return true;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, null));
    final controller = await pump(tester, 'touch.handle');
    controller.terminal.write('https://example.com/${'a' * 6000}');
    await tester.pumpAndSettle();
    await tester.longPress(find.byType(TerminalView));
    await tester.pumpAndSettle();
    expect(find.text('Copy'), findsOneWidget);
    opened.clear();
    await tester.tap(find.byType(TerminalView));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  test('closing a tab frees its terminal once no screen shows it', () async {
    final controller = _RecordingTerminalController()..attachView();
    await controller.close(endSession: false);
    expect(() => controller.terminal.viewWidth, returnsNormally);
    expect(() => controller.terminal.buffer.lines[0], returnsNormally);
    controller.detachView();
    expect(controller.terminal.toString(), contains('disposed'));
  });
}
