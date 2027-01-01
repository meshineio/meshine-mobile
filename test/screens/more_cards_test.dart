import 'package:deskconn_mobile_app/core/auth/standalone_login.dart';
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/providers/theme_provider.dart';
import 'package:deskconn_mobile_app/screens/more_screen.dart';
import 'package:deskconn_mobile_app/theme/app_theme.dart';
import 'package:deskconn_mobile_app/widgets/app_card.dart';
import 'package:deskconn_mobile_app/widgets/nav_destination.dart';
import 'package:deskconn_mobile_app/widgets/section_header.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<void> pump(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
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

  List<String> titlesIn(WidgetTester tester, Finder card) => [
    for (final title in ['Account', 'Shares', 'Connection', 'Theme', 'Log out'])
      if (find.descendant(of: card, matching: find.text(title)).evaluate().isNotEmpty) title,
  ];

  testWidgets('More groups Management and Settings, with Log out in a card of its own', (tester) async {
    await pump(tester);

    expect(find.widgetWithText(AppBar, 'More'), findsOneWidget);
    final headers = tester.widgetList<SectionHeader>(find.byType(SectionHeader)).map((h) => h.title);
    expect(headers, ['MANAGEMENT', 'SETTINGS']);

    final cards = find.byType(AppCard);
    expect(cards, findsNWidgets(3));
    expect(titlesIn(tester, cards.at(0)), ['Account', 'Shares']);
    expect(titlesIn(tester, cards.at(1)), ['Connection', 'Theme']);
    expect(titlesIn(tester, cards.at(2)), ['Log out']);
    expect(find.descendant(of: cards.at(1), matching: find.text('System Default')), findsOneWidget);
  });

  testWidgets('a standalone session keeps Account under Management and Theme under Settings', (tester) async {
    StandaloneLogin.active = const StandaloneLogin(
      address: 'host',
      authId: 'user',
      password: 'secret',
      certificateFingerprint: 'fp',
    );
    addTearDown(() => StandaloneLogin.active = null);
    await pump(tester);

    final cards = find.byType(AppCard);
    expect(titlesIn(tester, cards.at(0)), ['Account']);
    expect(titlesIn(tester, cards.at(1)), ['Theme']);
    expect(find.descendant(of: cards.at(0), matching: find.byType(AppCardDivider)), findsNothing);
    expect(find.descendant(of: cards.at(1), matching: find.byType(AppCardDivider)), findsNothing);
  });

  test('the tab is labelled More, with the ellipsis icon', () {
    expect(DeskconnDestination.more.label, 'More');
    expect(DeskconnDestination.more.icon, Icons.more_horiz);
  });
}
