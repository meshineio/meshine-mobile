import 'package:deskconn_mobile_app/widgets/recents_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

const _apps = [
  RecentApp(id: 'files', title: 'Files', icon: Icons.folder_open, iconColor: Colors.blue),
  RecentApp(id: 'terminal', title: 'Terminal', icon: Icons.terminal, iconColor: Colors.green),
];

void main() {
  Future<({List<String> opened, List<String> closed})> pumpStrip(
    WidgetTester tester, {
    List<RecentApp> apps = _apps,
  }) async {
    final opened = <String>[];
    final closed = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: RecentsStrip(apps: apps, onOpen: opened.add, onClose: closed.add),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (opened: opened, closed: closed);
  }

  testWidgets('shows the running apps left to right in the order given, with their titles', (tester) async {
    await pumpStrip(tester);

    expect(find.text('Files'), findsOneWidget);
    expect(find.text('Terminal'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Files')).dx, lessThan(tester.getTopLeft(find.text('Terminal')).dx));
    final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
    expect(tester.getSize(find.byType(RecentsStrip)).height, RecentsStrip.heightFor(width));
  });

  test('previews fit two across with a third peeking, taller than wide, and stay phone sized', () {
    expect(RecentsStrip.cardWidth(400), 176);
    expect(RecentsStrip.cardHeight(400), closeTo(228.8, 0.01));
    expect(RecentsStrip.cardWidth(1200), 220);
  });

  testWidgets('tapping a preview resumes its app', (tester) async {
    final calls = await pumpStrip(tester);

    await tester.tap(find.bySemanticsLabel('Resume Terminal'));
    await tester.pumpAndSettle();

    expect(calls.opened, ['terminal']);
    expect(calls.closed, isEmpty);
  });

  testWidgets('swiping a preview up closes its app', (tester) async {
    final calls = await pumpStrip(tester);

    await tester.fling(find.bySemanticsLabel('Resume Files'), const Offset(0, -300), 1500);
    await tester.pumpAndSettle();

    expect(calls.closed, ['files']);
    expect(calls.opened, isEmpty);
  });

  testWidgets('swiping sideways scrolls the row instead of closing a preview', (tester) async {
    final many = [
      for (var i = 0; i < 6; i++)
        RecentApp(id: 'app$i', title: 'App $i', icon: Icons.widgets_outlined, iconColor: Colors.purple),
    ];
    final calls = await pumpStrip(tester, apps: many);

    await tester.drag(find.byType(ListView), const Offset(-1500, 0));
    await tester.pumpAndSettle();

    expect(calls.closed, isEmpty);
    expect(find.text('App 5'), findsOneWidget);
  });

  testWidgets('in a short space the previews shrink to fit instead of overflowing', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              height: 150,
              child: RecentsStrip(apps: _apps, onOpen: (_) {}, onClose: (_) {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(RecentsStrip)).height, lessThanOrEqualTo(150));
    expect(find.text('Files'), findsOneWidget);
  });

  testWidgets('with almost no room the strip steps aside', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              height: 40,
              child: RecentsStrip(apps: _apps, onOpen: (_) {}, onClose: (_) {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Files'), findsNothing);
  });
}
