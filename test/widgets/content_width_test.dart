import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/providers/theme_provider.dart';
import 'package:deskconn_mobile_app/screens/more_screen.dart';
import 'package:deskconn_mobile_app/theme/app_theme.dart';
import 'package:deskconn_mobile_app/widgets/app_card.dart';
import 'package:deskconn_mobile_app/widgets/content_width.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _pumpMore(WidgetTester tester, Size size) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => SessionProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: DeskconnTheme.light(), home: const MoreScreen()),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('on a tablet, More keeps its cards at the list width, centred', (tester) async {
    await _pumpMore(tester, const Size(1280, 800));

    final card = tester.getRect(find.byType(AppCard).first);
    expect(card.width, lessThanOrEqualTo(ContentWidth.list));
    expect(card.center.dx, closeTo(640, 1));
  });

  testWidgets('on a phone, More uses the full width', (tester) async {
    await _pumpMore(tester, const Size(400, 800));

    final card = tester.getRect(find.byType(AppCard).first);
    expect(card.width, greaterThan(400 - 2 * 24));
  });

  testWidgets('ContentWidth caps its child and leaves narrow screens alone', (tester) async {
    Future<double> widthAt(double screen, double maxWidth) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: screen,
              child: ContentWidth(
                maxWidth: maxWidth,
                child: const SizedBox(key: Key('content'), width: double.infinity, height: 10),
              ),
            ),
          ),
        ),
      );
      return tester.getSize(find.byKey(const Key('content'))).width;
    }

    expect(await widthAt(1000, ContentWidth.form), ContentWidth.form);
    expect(await widthAt(1000, ContentWidth.list), ContentWidth.list);
    expect(await widthAt(360, ContentWidth.list), 360);
  });
}
