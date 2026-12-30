import 'package:deskconn_mobile_app/core/terminal/toolbar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeKeys {
  VoidCallback? onModifierChanged;
  bool ctrl = false;
  bool alt = false;
  final List<String> sent = [];

  bool answering = true;

  int presses = 0;

  void startRepeat() => presses++;
  bool takeRepeat() => answering;

  void sendSpecialKey(String key) => sent.add(key);
  void sendArrowUp() => sent.add('up');
  void sendArrowDown() => sent.add('down');
  void sendArrowLeft() => sent.add('left');
  void sendArrowRight() => sent.add('right');
  void sendDel() => sent.add('del');
  void sendHome() => sent.add('home');
  void sendEnd() => sent.add('end');
  void sendTab() => sent.add('tab');
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    _FakeKeys keys, {
    VoidCallback? onSpeak,
    VoidCallback? onAttach,
    bool listening = false,
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Toolbar(
          controller: keys,
          onAttach: onAttach,
          onSpeak: onSpeak,
          speaking: listening,
          listening: listening,
        ),
      ),
    ),
  );

  testWidgets('the paperclip takes the place of Page Down, and the rows keep seven keys', (tester) async {
    final keys = _FakeKeys();
    var attached = 0;
    await pump(tester, keys, onAttach: () => attached++);

    expect(find.text('PGDN'), findsNothing);
    expect(find.text('DEL'), findsOneWidget);
    expect(find.byIcon(Icons.attach_file), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Attach file'));
    expect(attached, 1);
    expect(keys.sent, isEmpty);

    final rows = tester.widgetList<Row>(find.byType(Row)).where((row) => row.children.length == 7);
    expect(rows, hasLength(2));
  });

  testWidgets('the paperclip leaves the toolbar as tall as Page Down did', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pump(tester, _FakeKeys());
    final plain = tester.getSize(find.byType(Toolbar)).height;
    await pump(tester, _FakeKeys(), onAttach: () {});
    expect(tester.getSize(find.byType(Toolbar)).height, plain);
  });

  testWidgets('the mic takes the place of Page Up and the slash key stays', (tester) async {
    final keys = _FakeKeys();
    var spoke = 0;
    await pump(tester, keys, onSpeak: () => spoke++);

    expect(find.text('PGUP'), findsNothing);
    expect(find.text('PGDN'), findsOneWidget);
    await tester.tap(find.text('/'));
    expect(keys.sent, ['/']);
    await tester.tap(find.bySemanticsLabel('Speak'));
    expect(spoke, 1);
  });

  testWidgets('without speech the row keeps Page Up', (tester) async {
    await pump(tester, _FakeKeys());
    expect(find.text('PGUP'), findsOneWidget);
    expect(find.bySemanticsLabel('Speak'), findsNothing);
  });

  testWidgets('the mic key pulses while the phone is listening, and stops when it stops', (tester) async {
    final keys = _FakeKeys();
    final mic = find.descendant(of: find.byType(Toolbar), matching: find.byType(ScaleTransition));

    await pump(tester, keys, onSpeak: () {}, listening: true);
    expect(mic, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.widget<ScaleTransition>(mic).scale.value, greaterThan(1));

    await pump(tester, keys, onSpeak: () {});
    expect(mic, findsNothing);
  });

  const arrows = {'↑': 'up', '↓': 'down', '←': 'left', '→': 'right'};
  const hold = Duration(seconds: 1);

  testWidgets('a tap on an arrow key moves once', (tester) async {
    final keys = _FakeKeys();
    await pump(tester, keys);
    for (final label in arrows.keys) {
      await tester.tap(find.bySemanticsLabel(label));
      await tester.pump(hold);
    }
    expect(keys.sent, arrows.values);
  });

  for (final MapEntry(key: label, value: sent) in arrows.entries) {
    testWidgets('holding $label moves at once, then repeats until it is released', (tester) async {
      final haptics = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final keys = _FakeKeys();
      await pump(tester, keys);
      final finger = await tester.startGesture(tester.getCenter(find.bySemanticsLabel(label)));
      await tester.pump(const Duration(milliseconds: 100));
      expect(keys.sent, [sent]);
      await tester.pump(const Duration(milliseconds: 250));
      expect(keys.sent, [sent]);
      await tester.pump(const Duration(milliseconds: 250));
      expect(keys.sent.length, inInclusiveRange(4, 6));
      expect(keys.sent.toSet(), {sent});

      final moved = keys.sent.length;
      await finger.up();
      await tester.pump(hold);
      expect(keys.sent, hasLength(moved));
      expect(haptics, hasLength(1));
    });
  }

  testWidgets('a finger that drifts on the key keeps moving, and stops once it leaves the key', (tester) async {
    final keys = _FakeKeys();
    await pump(tester, keys);
    final finger = await tester.startGesture(tester.getCenter(find.bySemanticsLabel('↑')) - const Offset(20, 0));
    await tester.pump(const Duration(milliseconds: 500));
    await finger.moveBy(const Offset(40, 0));
    final drifted = keys.sent.length;
    await tester.pump(const Duration(milliseconds: 200));
    expect(keys.sent.length, greaterThan(drifted));

    await finger.moveBy(const Offset(0, -200));
    final left = keys.sent.length;
    await tester.pump(hold);
    expect(keys.sent, hasLength(left));
    await finger.up();
    expect(keys.sent, hasLength(left));
    expect(keys.presses, 1);
  });

  testWidgets('a screen reader can press an arrow key', (tester) async {
    final semantics = tester.ensureSemantics();
    final keys = _FakeKeys();
    await pump(tester, keys);
    tester.semantics.tap(find.semantics.byLabel('↑'));
    await tester.pump(hold);
    expect(keys.sent, ['up']);
    semantics.dispose();
  });

  testWidgets('a cancelled hold stops moving', (tester) async {
    final keys = _FakeKeys();
    await pump(tester, keys);
    final finger = await tester.startGesture(tester.getCenter(find.bySemanticsLabel('↑')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 500));
    final moved = keys.sent.length;
    expect(moved, greaterThan(1));
    await finger.cancel();
    await tester.pump(hold);
    expect(keys.sent, hasLength(moved));
  });

  testWidgets('removing the toolbar while an arrow key is held stops moving', (tester) async {
    final keys = _FakeKeys();
    await pump(tester, keys);
    final finger = await tester.startGesture(tester.getCenter(find.bySemanticsLabel('↑')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 500));
    final moved = keys.sent.length;
    expect(moved, greaterThan(1));
    await tester.pumpWidget(const SizedBox());
    await finger.moveBy(const Offset(2, 0));
    expect(tester.takeException(), isNull);
    await tester.pump(hold);
    expect(keys.sent, hasLength(moved));
    await finger.up();
  });

  testWidgets('hiding the terminal tab while an arrow key is held stops moving', (tester) async {
    final keys = _FakeKeys();
    Future<void> show(bool visible) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Visibility(
            visible: visible,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: Toolbar(controller: keys, shown: visible),
          ),
        ),
      ),
    );
    await show(true);
    final finger = await tester.startGesture(tester.getCenter(find.bySemanticsLabel('↑')));
    await tester.pump(const Duration(milliseconds: 600));
    final moved = keys.sent.length;
    expect(moved, greaterThan(1));
    await show(false);
    await tester.pump(hold);
    expect(keys.sent, hasLength(moved));
    await finger.up();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a held arrow key waits while the desktop does not answer', (tester) async {
    final keys = _FakeKeys()..answering = false;
    await pump(tester, keys);
    final finger = await tester.startGesture(tester.getCenter(find.bySemanticsLabel('↑')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(hold);
    expect(keys.sent, ['up']);
    keys.answering = true;
    await tester.pump(const Duration(milliseconds: 100));
    expect(keys.sent.length, greaterThan(1));
    await finger.up();
  });

  testWidgets('holding any other key sends it once, on release', (tester) async {
    final keys = _FakeKeys();
    await pump(tester, keys);
    const others = {
      'ESC': '\x1b',
      '/': '/',
      'DEL': 'del',
      'HOME': 'home',
      'END': 'end',
      'PGUP': '\x1b[5~',
      'TAB': 'tab',
      'PGDN': '\x1b[6~',
    };
    for (final MapEntry(key: label, value: sent) in others.entries) {
      keys.sent.clear();
      final finger = await tester.startGesture(tester.getCenter(find.text(label)));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(hold);
      expect(keys.sent, isEmpty);
      await finger.up();
      await tester.pump(hold);
      expect(keys.sent, [sent]);
    }
    for (final (label, isOn) in [('CTRL', () => keys.ctrl), ('ALT', () => keys.alt)]) {
      final finger = await tester.startGesture(tester.getCenter(find.text(label)));
      await tester.pump(hold);
      expect(isOn(), isFalse);
      await finger.up();
      await tester.pump(hold);
      expect(isOn(), isTrue);
    }
  });
}
