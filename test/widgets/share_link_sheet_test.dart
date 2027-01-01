import 'dart:async';

import 'package:deskconn_mobile_app/core/file_explorer/share_links.dart';
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/theme/app_theme.dart';
import 'package:deskconn_mobile_app/widgets/share_link_sheet.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _Session extends SessionProvider {
  final calls = <(String, List<dynamic>, Map<String, dynamic>)>[];

  _Session({String? role = 'owner'}) {
    loggedIn = true;
    desktops = [
      {'id': 'd1', 'name': 'Office', 'realm': 'realm-1', 'authid': 'machine-1', 'role': role},
    ];
  }

  @override
  Future<List<dynamic>> cloudCall(
    String procedure, {
    List<dynamic> args = const [],
    Map<String, dynamic> kwargs = const {},
  }) async {
    calls.add((procedure, args, kwargs));
    return [
      {'share_url': 'https://share.example'},
    ];
  }
}

void main() {
  final added = <Map<String, dynamic>>[];

  Future<_Session> pump(WidgetTester tester, {String? role = 'owner'}) async {
    added.clear();
    final session = _Session(role: role);
    await tester.pumpWidget(
      ChangeNotifierProvider<SessionProvider>.value(
        value: session,
        child: MaterialApp(
          theme: DeskconnTheme.light(),
          home: Scaffold(
            body: ShareLinkSheet(
              realm: 'realm-1',
              path: '/home/u/report.pdf',
              name: 'report.pdf',
              addOnDesktop: (add) async {
                added.add(add);
                return const SharedContent(contentType: 'file', name: 'report.pdf', size: 10);
              },
              removeFromDesktop: (_) async {},
            ),
          ),
        ),
      ),
    );
    return session;
  }

  testWidgets('only owners and admins of a signed-in desktop can share', (tester) async {
    for (final (role, expected) in [('owner', true), ('admin', true), (null, false), ('member', false)]) {
      final session = _Session(role: role);
      expect(shareableDesktop(session, 'realm-1') != null, expected, reason: 'role $role');
    }
    final signedOut = _Session()..loggedIn = false;
    expect(shareableDesktop(signedOut, 'realm-1'), isNull);
    expect(shareableDesktop(_Session(), 'other-realm'), isNull);
  });

  testWidgets('creates a public link for 7 days by default and shows it to copy', (tester) async {
    final session = await pump(tester);

    await tester.tap(find.text('Create link'));
    await tester.pumpAndSettle();

    expect(added.single['path'], '/home/u/report.pdf');
    final (procedure, args, kwargs) = session.calls.single;
    expect(procedure, shareCreateProcedure);
    expect(args, [added.single['id'], 'machine-1', 'file', 'report.pdf']);
    expect(kwargs, contains('auth_token_hash'));
    final link = tester.widget<TextField>(find.widgetWithText(TextField, 'Link')).controller!.text;
    expect(link, startsWith('https://share.example/#'));
    expect(find.textContaining('isn’t shown again'), findsOneWidget);

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(copied, link);
    expect(find.text('Copied'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('a link for named people takes their emails, expiry and download limit', (tester) async {
    final session = await pump(tester);

    await tester.tap(find.text('Only these people'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create link'));
    await tester.pumpAndSettle();
    expect(find.text('Add at least one email'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Emails'), 'a@example.com, bob@');
    await tester.tap(find.text('Create link'));
    await tester.pumpAndSettle();
    expect(find.text('Invalid email: bob@'), findsOneWidget);
    expect(added, isEmpty);

    await tester.enterText(find.widgetWithText(TextField, 'Emails'), 'a@example.com, b@example.com');
    await tester.tap(find.text('30 days'));
    await tester.enterText(find.widgetWithText(TextField, 'Downloads'), '3');
    await tester.tap(find.text('Create link'));
    await tester.pumpAndSettle();

    final kwargs = session.calls.single.$3;
    expect(kwargs['recipients'], ['a@example.com', 'b@example.com']);
    expect(kwargs['max_downloads'], 3);
    final days = DateTime.parse(kwargs['not_after'] as String).difference(DateTime.now()).inHours / 24;
    expect(days, closeTo(30, 0.1));
    expect(kwargs, isNot(contains('auth_token_hash')));
    final link = tester.widget<TextField>(find.widgetWithText(TextField, 'Link')).controller!.text;
    expect(link, 'https://share.example/s/${added.single['id']}');
  });

  testWidgets('a download limit must be 1 or more', (tester) async {
    final session = await pump(tester);

    await tester.enterText(find.widgetWithText(TextField, 'Downloads'), '0');
    await tester.tap(find.text('Create link'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Enter 1 or more'), findsOneWidget);
    expect(added, isEmpty);
    expect(session.calls, isEmpty);
  });

  testWidgets('the sheet cannot be closed while the link is being made', (tester) async {
    final release = Completer<void>();
    final session = _Session();
    var closed = false;
    await tester.pumpWidget(
      ChangeNotifierProvider<SessionProvider>.value(
        value: session,
        child: MaterialApp(
          theme: DeskconnTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  await showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    enableDrag: false,
                    builder: (_) => ShareLinkSheet(
                      realm: 'realm-1',
                      path: '/x',
                      name: 'x',
                      addOnDesktop: (add) async {
                        await release.future;
                        return const SharedContent(contentType: 'file', name: 'x', size: 1);
                      },
                      removeFromDesktop: (_) async {},
                    ),
                  );
                  closed = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create link'));
    await tester.pump();

    await tester.tapAt(const Offset(10, 10));
    await tester.pump(const Duration(milliseconds: 500));
    expect(closed, isFalse);
    expect(find.text('Create link'), findsNothing); // still working: the button shows a spinner

    release.complete();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Link'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(closed, isTrue);
  });

  testWidgets('a member sees why sharing is refused', (tester) async {
    await pump(tester, role: 'member');

    await tester.tap(find.text('Create link'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Only owners and admins'), findsOneWidget);
    expect(added, isEmpty);
  });
}
