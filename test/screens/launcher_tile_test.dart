import 'package:deskconn_mobile_app/screens/desktop_details_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a two line name keeps its icon in line with the others', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 80,
                  height: 110,
                  child: LauncherTile(icon: Icons.folder, badgeColor: Colors.orange, title: 'Files', onTap: () {}),
                ),
                SizedBox(
                  width: 80,
                  height: 110,
                  child: LauncherTile(
                    icon: Icons.speed,
                    badgeColor: Colors.blue,
                    title: 'Resource Monitor',
                    onTap: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(tester.getTopLeft(find.byIcon(Icons.speed)).dy, tester.getTopLeft(find.byIcon(Icons.folder)).dy);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a running app has a dot below its name, and its icon stays where it was', (tester) async {
    Future<void> pump({required bool running}) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 80,
              height: 110,
              child: LauncherTile(
                icon: Icons.terminal,
                badgeColor: Colors.black,
                title: 'Terminal',
                running: running,
                onTap: () {},
              ),
            ),
          ),
        ),
      ),
    );
    final dot = find.byWidgetPredicate(
      (w) =>
          w is Container && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).shape == BoxShape.circle,
    );

    await pump(running: false);
    final iconTop = tester.getTopLeft(find.byIcon(Icons.terminal)).dy;
    final nameBottom = tester.getBottomLeft(find.text('Terminal')).dy;
    expect(dot, findsNothing);

    await pump(running: true);
    expect(dot, findsOneWidget);
    expect(tester.getTopLeft(dot).dy, greaterThan(nameBottom));
    expect(tester.getTopLeft(find.byIcon(Icons.terminal)).dy, iconTop);
    expect(tester.takeException(), isNull);
  });
}
