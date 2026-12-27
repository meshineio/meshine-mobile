import 'package:deskconn_mobile_app/core/terminal/terminal_background_service.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_controller.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_registry.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart' show TerminalView;

class _ReadyTerminalController extends TerminalController {
  _ReadyTerminalController(DesktopSessionLaunchConfig config) : super(config: config);

  @override
  bool get isActive => true;

  @override
  bool get isReady => true;

  @override
  void dispose({bool endSession = true}) {}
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
}
