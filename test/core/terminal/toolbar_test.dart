import 'package:deskconn_mobile_app/core/terminal/toolbar.dart';
import 'package:deskconn_mobile_app/core/terminal/toolbar_layout.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  void sendTyped(String text) {
    sent.add(alt ? 'alt $text' : text);
    alt = ctrl = false;
    onModifierChanged?.call();
  }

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
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ToolbarLayoutSetting.instance = ToolbarLayoutSetting();
  });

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

  Finder labelled(String label) => switch (label) {
    '↑' || '↓' || '←' || '→' => find.bySemanticsLabel(label),
    _ => find.text(label),
  };

  List<List<String>> rows(WidgetTester tester) => [
    for (final row in find.descendant(of: find.byType(Toolbar), matching: find.byType(Row)).evaluate())
      [
        for (final text in find.descendant(of: find.byWidget(row.widget), matching: find.byType(Text)).evaluate())
          if ((text.widget as Text).data case final data? when data.isNotEmpty) data,
      ],
  ];

  const more = 'Show more keys';
  const fewer = 'Show one row of keys';
  const compact = [
    ['ESC', 'TAB', 'CTRL', '/', 'Speak', 'Attach file', more],
  ];
  const standard = [
    ['ESC', '/', '-', '~', '↑', 'Speak', 'Attach file'],
    ['TAB', 'CTRL', '|', '←', '↓', '→', fewer],
  ];
  const extended = [
    ['ALT', 'DEL', 'HOME', 'END', 'PGUP', 'PGDN', 'INS'],
    ...standard,
  ];
  const layouts = {ToolbarLayout.compact: compact, ToolbarLayout.standard: standard, ToolbarLayout.extended: extended};

  Future<void> pumpFull(WidgetTester tester, _FakeKeys keys) => pump(tester, keys, onSpeak: () {}, onAttach: () {});

  Future<void> relaunch(WidgetTester tester, _FakeKeys keys) async {
    await tester.pumpWidget(const SizedBox());
    ToolbarLayoutSetting.instance = ToolbarLayoutSetting();
    await pumpFull(tester, keys);
    await tester.pump();
  }

  for (final MapEntry(key: layout, value: expected) in layouts.entries) {
    testWidgets('the ${layout.name} layout has seven equal keys a row on a narrow phone', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpFull(tester, _FakeKeys());
      ToolbarLayoutSetting.instance.choose(layout);
      await tester.pump();

      expect(rows(tester), expected);
      final sizes = {for (final key in find.byType(AnimatedContainer).evaluate()) key.size};
      expect(find.byType(AnimatedContainer), findsNWidgets(7 * expected.length));
      expect({for (final size in sizes) size!.width.round()}, hasLength(1));
      expect({for (final size in sizes) size!.height}, hasLength(1));
    });
  }

  for (final layout in [ToolbarLayout.standard, ToolbarLayout.extended]) {
    testWidgets('the control goes from ${layout.name} to one row and back, also after a relaunch', (tester) async {
      final keys = _FakeKeys();
      await pumpFull(tester, keys);
      expect(rows(tester), standard, reason: 'the default');
      ToolbarLayoutSetting.instance.choose(layout);
      await tester.pump();

      await tester.tap(find.bySemanticsLabel(fewer));
      await tester.pump();
      expect(rows(tester), compact);
      await relaunch(tester, keys);
      expect(rows(tester), compact);

      await tester.tap(find.bySemanticsLabel(more));
      await tester.pump();
      expect(rows(tester), layouts[layout]);
      await relaunch(tester, keys);
      expect(rows(tester), layouts[layout]);
      expect(keys.sent, isEmpty);
    });
  }

  testWidgets('every tab shows the same layout', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Toolbar(controller: _FakeKeys()),
              Toolbar(controller: _FakeKeys()),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.bySemanticsLabel(fewer).first);
    await tester.pump();
    expect(find.bySemanticsLabel(more), findsNWidgets(2));
  });

  testWidgets('a swipe changes one row at a time and sends no key, wherever it starts', (tester) async {
    final keys = _FakeKeys();
    await pumpFull(tester, keys);
    Future<void> swipe(String from, double dy) async {
      final finger = await tester.startGesture(tester.getCenter(labelled(from)));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 5));
        await finger.moveBy(Offset(0, dy / 10));
      }
      await finger.up();
      await tester.pump(const Duration(seconds: 1));
    }

    await swipe('↑', -150);
    expect(rows(tester), extended);
    await swipe('ESC', -150);
    expect(rows(tester), extended);
    await swipe('PGUP', 150);
    expect(rows(tester), standard);
    await swipe('CTRL', 150);
    expect(rows(tester), compact);
    await swipe('TAB', 150);
    expect(rows(tester), compact);
    await swipe('/', -150);
    expect(rows(tester), standard);
    expect(keys.sent, isEmpty);
    expect(keys.ctrl, isFalse);
  });

  testWidgets('a slow swipe from an arrow key sends nothing either', (tester) async {
    final keys = _FakeKeys();
    await pumpFull(tester, keys);
    final finger = await tester.startGesture(tester.getCenter(labelled('↑')));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      await finger.moveBy(const Offset(0, -2.5));
    }
    await finger.up();
    await tester.pump(const Duration(seconds: 1));
    expect(rows(tester), extended);
    expect(keys.sent, isEmpty);
  });

  testWidgets('another key works while one is held, which still does not swipe', (tester) async {
    final keys = _FakeKeys();
    await pumpFull(tester, keys);
    final held = await tester.startGesture(tester.getCenter(labelled('↑')));
    await tester.pump(const Duration(milliseconds: 200));
    await held.moveBy(const Offset(0, 8));
    await tester.tap(find.text('CTRL'), pointer: 9);
    await tester.pump();
    expect(keys.ctrl, isTrue);
    await held.moveBy(const Offset(0, 30));
    await held.up();
    await tester.pump(const Duration(seconds: 1));
    expect(rows(tester), standard);
    expect(keys.sent, ['up']);
  });

  testWidgets('a key lights up as soon as it is touched', (tester) async {
    await pumpFull(tester, _FakeKeys());
    final esc = find.ancestor(of: find.text('ESC'), matching: find.byType(AnimatedContainer));
    Color? color() => (tester.widget<AnimatedContainer>(esc).decoration! as BoxDecoration).color;
    final idle = color();
    final finger = await tester.startGesture(tester.getCenter(find.text('ESC')));
    await tester.pump();
    expect(color(), isNot(idle));
    await finger.up();
    await tester.pump();
    expect(color(), idle);
  });

  testWidgets('ALT applies to a symbol key and is used up', (tester) async {
    final keys = _FakeKeys();
    await pumpFull(tester, keys);
    ToolbarLayoutSetting.instance.choose(ToolbarLayout.extended);
    await tester.pump();
    await tester.tap(find.text('ALT'));
    await tester.tap(find.text('-'));
    expect(keys.sent, ['alt -']);
    expect(keys.alt, isFalse);
  });

  testWidgets('the layout menu opens above the keyboard', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const Spacer(),
              Toolbar(controller: _FakeKeys()),
            ],
          ),
        ),
      ),
    );
    await tester.longPress(find.bySemanticsLabel(fewer));
    await tester.pumpAndSettle();
    for (final name in ['Compact', 'Standard', 'Extended']) {
      expect(tester.getBottomLeft(find.text(name)).dy, lessThan(440), reason: name);
    }
  });

  testWidgets('a key already moving the cursor does not swipe', (tester) async {
    final keys = _FakeKeys();
    await pumpFull(tester, keys);
    final finger = await tester.startGesture(tester.getCenter(labelled('↑')));
    await tester.pump(const Duration(milliseconds: 200));
    await finger.moveBy(const Offset(0, -30));
    await finger.moveBy(const Offset(0, -30));
    await finger.up();
    await tester.pump(const Duration(seconds: 1));
    expect(keys.sent, ['up']);
    expect(rows(tester), standard);
  });

  testWidgets('a long press chooses the layout and keeps the focus', (tester) async {
    final keys = _FakeKeys();
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(focusNode: focus),
              const Spacer(),
              Toolbar(controller: keys, onSpeak: () {}, onAttach: () {}),
            ],
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();

    await tester.longPress(find.bySemanticsLabel(fewer));
    await tester.pumpAndSettle();
    expect(rows(tester), standard, reason: 'only the menu opens');
    expect(focus.hasFocus, isTrue);
    await tester.tap(find.text('Extended'));
    await tester.pumpAndSettle();
    expect(rows(tester), extended);
    expect(focus.hasFocus, isTrue);
    expect(keys.sent, isEmpty);
  });

  testWidgets('a screen reader can choose the layout', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpFull(tester, _FakeKeys());
    tester.semantics.customAction(find.semantics.byLabel(fewer), const CustomSemanticsAction(label: 'Extended keys'));
    await tester.pump();
    expect(rows(tester), extended);
    semantics.dispose();
  });

  testWidgets('leaving Extended clears ALT and keeps CTRL', (tester) async {
    final keys = _FakeKeys();
    await pumpFull(tester, keys);
    ToolbarLayoutSetting.instance.choose(ToolbarLayout.extended);
    await tester.pump();
    await tester.tap(find.text('ALT'));
    await tester.tap(find.text('CTRL'));
    await tester.pump();
    expect((keys.alt, keys.ctrl), (true, true));

    ToolbarLayoutSetting.instance.choose(ToolbarLayout.standard);
    await tester.pump();
    expect((keys.alt, keys.ctrl), (false, true));
  });

  testWidgets('without room for the third row Extended shows two, and is kept', (tester) async {
    final keys = _FakeKeys()..alt = true;
    ToolbarLayoutSetting.instance.choose(ToolbarLayout.extended);
    Future<void> show({required bool roomy}) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Toolbar(controller: keys, onSpeak: () {}, onAttach: () {}, roomy: roomy),
        ),
      ),
    );
    await show(roomy: true);
    expect(keys.alt, isTrue);
    await show(roomy: false);
    expect(rows(tester), standard);
    expect(keys.alt, isFalse);
    await show(roomy: true);
    expect(rows(tester), extended);
  });

  testWidgets('hiding the row of a held key stops it', (tester) async {
    final keys = _FakeKeys();
    await pumpFull(tester, keys);
    ToolbarLayoutSetting.instance.choose(ToolbarLayout.extended);
    await tester.pump();
    final finger = await tester.startGesture(tester.getCenter(find.text('PGUP')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(keys.sent.length, greaterThan(1));
    ToolbarLayoutSetting.instance.choose(ToolbarLayout.standard);
    await tester.pump();
    final sent = keys.sent.length;
    await tester.pump(const Duration(seconds: 1));
    expect(keys.sent, hasLength(sent));
    await finger.up();
    expect(tester.takeException(), isNull);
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
  const repeating = {...arrows, 'PGUP': '\x1b[5~', 'PGDN': '\x1b[6~'};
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

  for (final MapEntry(key: label, value: sent) in repeating.entries) {
    testWidgets('holding $label moves at once, then repeats until it is released', (tester) async {
      final haptics = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final keys = _FakeKeys();
      await pump(tester, keys);
      ToolbarLayoutSetting.instance.choose(ToolbarLayout.extended);
      await tester.pump();
      final finger = await tester.startGesture(tester.getCenter(labelled(label)));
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
    ToolbarLayoutSetting.instance.choose(ToolbarLayout.extended);
    await tester.pump();
    const others = {
      'ESC': '\x1b',
      '/': '/',
      'DEL': 'del',
      'HOME': 'home',
      'END': 'end',
      'TAB': 'tab',
      '-': '-',
      '~': '~',
      '|': '|',
      'INS': '\x1b[2~',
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
