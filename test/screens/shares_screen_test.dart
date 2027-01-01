import 'package:deskconn_mobile_app/core/file_explorer/share_links.dart';
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/screens/shares_screen.dart';
import 'package:deskconn_mobile_app/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _Session extends SessionProvider {
  final calls = <(String, List<dynamic>)>[];
  bool failLists = false;
  List<Map<String, dynamic>> shares;

  _Session(this.shares) {
    loggedIn = true;
  }

  @override
  Future<List<dynamic>> cloudCall(
    String procedure, {
    List<dynamic> args = const [],
    Map<String, dynamic> kwargs = const {},
  }) async {
    calls.add((procedure, args));
    if (procedure == shareRevokeProcedure) {
      shares = [
        for (final s in shares) s['id'] == args.first ? {...s, 'status': 'revoked', 'revoked_at': 'now'} : s,
      ];
      return [];
    }
    if (failLists) throw Exception('connection closed');
    return shares;
  }
}

Map<String, dynamic> _share(
  String id,
  String name, {
  String status = 'available',
  List<String> recipients = const [],
}) => {
  'id': id,
  'content_type': 'file',
  'name': name,
  'size': 2048,
  'desktop_name': 'Office',
  'recipients': recipients,
  'not_after': '2027-01-03T10:00:00Z',
  'max_downloads': 5,
  'downloads': 1,
  'status': status,
  'revoked_at': null,
};

void main() {
  Future<_Session> pump(WidgetTester tester, List<Map<String, dynamic>> shares) async {
    final session = _Session(shares);
    await tester.pumpWidget(
      ChangeNotifierProvider<SessionProvider>.value(
        value: session,
        child: MaterialApp(theme: DeskconnTheme.light(), home: const SharesScreen()),
      ),
    );
    await tester.pumpAndSettle();
    return session;
  }

  testWidgets('says nothing is shared yet', (tester) async {
    await pump(tester, []);
    expect(find.text('Nothing shared yet. Share a file or folder from its menu in Files.'), findsOneWidget);
  });

  testWidgets('splits shares into Active and Recent, with Stop only on active ones', (tester) async {
    await pump(tester, [
      _share('s1', 'report.pdf', recipients: ['a@example.com']),
      _share('s2', 'old.txt', status: 'expired'),
    ]);
    expect(find.text('ACTIVE · 1'), findsOneWidget);
    expect(find.text('RECENT · 1'), findsOneWidget);
    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.text('a@example.com'), findsOneWidget);
    expect(find.text('Anyone with the link'), findsOneWidget);
    expect(find.text('Office · 2.0 KB · 1 of 5 downloads'), findsNWidgets(2));
    expect(find.textContaining('Expires'), findsOneWidget);
    expect(find.text('Active'), findsOneWidget);
    expect(find.text('Expired'), findsOneWidget);
    expect(find.byTooltip('Stop sharing'), findsOneWidget);
    // Active comes first.
    expect(tester.getTopLeft(find.text('report.pdf')).dy, lessThan(tester.getTopLeft(find.text('old.txt')).dy));
  });

  testWidgets('finds shares by name, desktop or email', (tester) async {
    await pump(tester, [
      _share('s1', 'report.pdf', recipients: ['ann@example.com']),
      _share('s2', 'photos', status: 'expired'),
    ]);
    await tester.enterText(find.byType(TextField), 'ANN@');
    await tester.pump();
    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.text('photos'), findsNothing);
    expect(find.text('RECENT · 1'), findsNothing);

    await tester.enterText(find.byType(TextField), 'nothing like it');
    await tester.pump();
    expect(find.text('No shares match “nothing like it”.'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear'));
    await tester.pump();
    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.text('photos'), findsOneWidget);
  });

  testWidgets('stops a share after confirming, and moves it to Recent', (tester) async {
    final session = await pump(tester, [_share('s1', 'report.pdf')]);

    await tester.tap(find.byTooltip('Stop sharing'));
    await tester.pumpAndSettle();
    expect(find.text('Stop sharing?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(session.calls.where((c) => c.$1 == shareRevokeProcedure), isEmpty);

    await tester.tap(find.byTooltip('Stop sharing'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Stop sharing'));
    await tester.pumpAndSettle();
    expect(session.calls.where((c) => c.$1 == shareRevokeProcedure).single.$2, ['s1']);
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.text('RECENT · 1'), findsOneWidget);
    expect(find.byTooltip('Stop sharing'), findsNothing);
  });

  testWidgets('shows a stopped share as stopped even when the reload fails', (tester) async {
    final session = await pump(tester, [_share('s1', 'report.pdf')]);
    session.failLists = true;

    await tester.tap(find.byTooltip('Stop sharing'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Stop sharing'));
    await tester.pumpAndSettle();
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.byTooltip('Stop sharing'), findsNothing);
    expect(find.text('Could not load your shares. Check your connection and try again.'), findsOneWidget);
  });
}
