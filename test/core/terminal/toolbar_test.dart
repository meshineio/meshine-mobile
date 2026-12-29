import 'package:deskconn_mobile_app/core/terminal/toolbar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeKeys {
  VoidCallback? onModifierChanged;
  bool ctrl = false;
  bool alt = false;
  final List<String> sent = [];

  void sendSpecialKey(String key) => sent.add(key);
}

void main() {
  Future<void> pump(WidgetTester tester, _FakeKeys keys, {VoidCallback? onSpeak, bool listening = false}) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Toolbar(controller: keys, onSpeak: onSpeak, speaking: listening, listening: listening),
          ),
        ),
      );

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
}
