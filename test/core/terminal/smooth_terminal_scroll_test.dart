import 'dart:ui' as ui;

import 'package:deskconn_mobile_app/core/terminal/smooth_terminal_scroll.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghostty_dart_xterm/xterm.dart';

void main() {
  late Terminal terminal;
  late GlobalKey<TerminalViewState> viewKey;
  late ScrollController scrollController;
  final boundary = GlobalKey();

  Future<void> pump(
    WidgetTester tester, {
    double height = 407,
    double fontSize = 12,
    TerminalController? controller,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: boundary,
            child: SizedBox(
              width: 300,
              height: height,
              child: SmoothTerminalScroll(
                terminal: terminal,
                viewKey: viewKey,
                scrollController: scrollController,
                fontSize: fontSize,
                onScroll: () {},
                builder: (padding, autoResize) => TerminalView(
                  terminal,
                  key: viewKey,
                  controller: controller,
                  scrollController: scrollController,
                  textStyle: TerminalStyle(fontSize: fontSize),
                  padding: padding,
                  autoResize: autoResize,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  setUp(() {
    terminal = Terminal();
    viewKey = GlobalKey<TerminalViewState>();
    scrollController = ScrollController();
  });

  /// Where buffer row [row] is on the screen.
  double rowTop(int row) {
    final render = viewKey.currentState!.renderTerminal;
    return render.localToGlobal(render.getOffset(CellOffset(0, row))).dy;
  }

  double rowHeight() => viewKey.currentState!.renderTerminal.cellSize.height;

  void writeLines(int count) => terminal.write([for (var i = 0; i < count; i++) '\r\nline $i'].join());

  int lastTop() => terminal.buffer.height - terminal.viewHeight;

  /// Presses and moves past the slop, so that later moves scroll by exactly their distance.
  Future<TestGesture> startDrag(WidgetTester tester) async {
    final finger = await tester.startGesture(const Offset(100, 150));
    await finger.moveBy(const Offset(0, 40));
    await tester.pump();
    return finger;
  }

  testWidgets('the text follows the finger by less than a row, and rests on a whole row', (tester) async {
    await pump(tester);
    writeLines(200);
    await tester.pump();
    final resizes = <int>[];
    terminal.onResize = (_, height, _, _) => resizes.add(height);

    final start = rowTop(100);
    final finger = await startDrag(tester);
    expect(rowTop(100) - start, moreOrLessEquals(40, epsilon: 0.5));
    for (var i = 1; i <= 30; i++) {
      await finger.moveBy(const Offset(0, 1));
      // Two moves can come in one frame.
      await finger.moveBy(const Offset(0, 2));
      await tester.pump(const Duration(milliseconds: 16));
      expect(rowTop(100) - start, moreOrLessEquals(40 + i * 3, epsilon: 0.5));
    }
    await tester.pump(const Duration(seconds: 1));
    await finger.up();
    await tester.pumpAndSettle();
    expect((rowTop(100) - start) % rowHeight(), moreOrLessEquals(0, epsilon: 0.01));
    expect((rowTop(100) - start - 130).abs(), lessThanOrEqualTo(rowHeight() / 2 + 0.5));
    expect(resizes, isEmpty);
  });

  testWidgets('no gap shows at the edges between two rows', (tester) async {
    await pump(tester);
    terminal.write('\x1b[47m${' ' * terminal.viewWidth * 200}');
    await tester.pump();
    final finger = await startDrag(tester);
    final box = boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    for (var i = 0; i < 20; i++) {
      await finger.moveBy(const Offset(0, 1));
      await tester.pump();
      final colors = await tester.runAsync(() async {
        final image = await box.toImage(pixelRatio: tester.view.devicePixelRatio);
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return {for (var y = 0; y < image.height; y++) bytes.getUint32((y * image.width + 50) * 4)};
      });
      final shift = (rowTop(0) % rowHeight());
      final leftover = 407 % rowHeight();
      // The strip under the last row is only covered once the grid has moved over it.
      if (shift >= leftover) expect(colors, hasLength(1), reason: 'shift $shift');
    }
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('a fling moves every frame, slows down and ends on a whole row', (tester) async {
    await pump(tester);
    writeLines(1000);
    await tester.pump();
    final start = rowTop(900);
    await tester.flingFrom(const Offset(100, 100), const Offset(0, 100), 1500);
    final steps = <double>[];
    var last = rowTop(900);
    while (tester.binding.hasScheduledFrame && steps.length < 300) {
      await tester.pump(const Duration(milliseconds: 16));
      steps.add(rowTop(900) - last);
      last = rowTop(900);
    }
    expect(steps.length, greaterThan(20));
    expect(steps.every((step) => step >= -0.01), isTrue);
    expect(steps.where((step) => step > 0 && step < rowHeight() / 2), isNotEmpty);
    expect(last - start, greaterThan(200));
    expect((last - start) % rowHeight(), anyOf(closeTo(0, 0.01), closeTo(rowHeight(), 0.01)));
    await tester.pumpAndSettle();
  });

  testWidgets('it stops at the oldest and the newest row', (tester) async {
    await pump(tester);
    writeLines(60);
    await tester.pump();
    final bottom = rowTop(0);
    final finger = await startDrag(tester);
    await finger.moveBy(const Offset(0, 5000));
    await tester.pump();
    expect(rowTop(0), 0);
    await finger.moveBy(const Offset(0, -5000));
    await tester.pump();
    expect(rowTop(0), bottom);
    await finger.up();
    await tester.pumpAndSettle();
    expect(rowTop(0), bottom);
  });

  testWidgets('a touch stops a fling and does nothing else', (tester) async {
    await pump(tester);
    writeLines(1000);
    await tester.pump();
    await tester.flingFrom(const Offset(100, 100), const Offset(0, 100), 3000);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 50));
    final finger = await tester.startGesture(const Offset(100, 150));
    final stopped = rowTop(900);
    await tester.pump(const Duration(milliseconds: 100));
    expect(rowTop(900), stopped);
    await finger.up();
    await tester.pumpAndSettle();
    expect((rowTop(900) - stopped).abs(), lessThanOrEqualTo(rowHeight() / 2 + 0.5));
    expect(viewKey.currentState!.hasInputConnection, isFalse);
  });

  testWidgets('output during a scroll leaves the text where it is', (tester) async {
    await pump(tester);
    writeLines(200);
    await tester.pump();
    final finger = await startDrag(tester);
    await finger.moveBy(const Offset(0, 25));
    await tester.pump();
    final before = rowTop(100);
    writeLines(20);
    await tester.pump();
    expect(rowTop(100), before);
    await finger.moveBy(const Offset(0, 7));
    await tester.pump();
    expect(rowTop(100) - before, moreOrLessEquals(7, epsilon: 0.5));
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('typing during a fling goes to the newest output', (tester) async {
    await pump(tester);
    writeLines(1000);
    await tester.pump();
    viewKey.currentState!.requestKeyboard();
    await tester.pump();
    await tester.flingFrom(const Offset(100, 100), const Offset(0, 100), 3000);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 100));
    expect(rowTop(lastTop()), greaterThan(rowHeight()));
    final sent = <String>[];
    terminal.onOutput = sent.add;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(sent, ['\r']);
    await tester.pumpAndSettle();
    expect(rowTop(lastTop()), 0);
  });

  testWidgets('a new size or font during a scroll fits the grid at once', (tester) async {
    await pump(tester);
    writeLines(200);
    await tester.pump();
    final rows = terminal.viewHeight;
    final finger = await startDrag(tester);
    await finger.moveBy(const Offset(0, 5));
    await tester.pump();
    await pump(tester, height: 207);
    expect(terminal.viewHeight, 207 ~/ rowHeight());
    await finger.moveBy(const Offset(0, 5));
    await tester.pump();
    await pump(tester, height: 207, fontSize: 6);
    expect(terminal.viewHeight, 207 ~/ rowHeight());
    await finger.up();
    await tester.pumpAndSettle();
    await pump(tester);
    expect(terminal.viewHeight, rows);
  });

  testWidgets('programs that take the scroll still get it by rows', (tester) async {
    await pump(tester);
    writeLines(200);
    await tester.pump();
    final sent = <String>[];
    terminal.onOutput = sent.add;

    // A program takes over in the middle of a scroll.
    var finger = await startDrag(tester);
    await finger.moveBy(const Offset(0, 5));
    await tester.pump();
    terminal.write('\x1b[?1049h\x1b[?1000h\x1b[?1006h');
    await tester.pump();
    expect(rowTop(0), 0);
    await finger.up();
    await tester.pumpAndSettle();
    expect(sent, isEmpty);

    finger = await startDrag(tester);
    await finger.up();
    await tester.pumpAndSettle();
    expect(sent, isNotEmpty);
    expect(sent.join(), startsWith('\x1b[<64;'));
    expect(rowTop(0), 0);
  });

  testWidgets('a mouse selects the text under it between two rows', (tester) async {
    final controller = TerminalController();
    await pump(tester, controller: controller);
    writeLines(200);
    await tester.pump();
    final scroll = await startDrag(tester);
    await scroll.moveBy(const Offset(0, 5));
    await tester.pump();
    final row = viewKey.currentState!.renderTerminal.getCellOffset(const Offset(5, 200)).y;
    expect(rowTop(row) % rowHeight(), isNot(moreOrLessEquals(0, epsilon: 0.5)));

    // The first finger still holds the text between two rows.
    final mouse = await tester.startGesture(Offset(1, rowTop(row) + 1), kind: PointerDeviceKind.mouse);
    await mouse.moveTo(Offset(60, rowTop(row) + rowHeight() - 1));
    await tester.pump();
    expect(controller.selection?.begin.y, row);
    expect(controller.selection?.end.y, row);
    await mouse.up();
    await scroll.up();
    await tester.pumpAndSettle();
  });
}
