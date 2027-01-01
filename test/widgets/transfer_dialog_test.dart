import 'package:deskconn_mobile_app/widgets/transfer_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late GlobalKey<NavigatorState> navigatorKey;

  Future<TransferDialog> showDialogFor(WidgetTester tester) async {
    navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: const Scaffold(body: Text('home')),
      ),
    );
    final dialog = TransferDialog(navigatorKey.currentState!, title: 'bug.png', action: 'Uploading')..show();
    await tester.pump(const Duration(milliseconds: 500));
    return dialog;
  }

  testWidgets('shows the progress, and Cancel cancels', (tester) async {
    final dialog = await showDialogFor(tester);
    expect(find.text('bug.png'), findsOneWidget);
    expect(find.text('Uploading…'), findsOneWidget);

    dialog.update(1024, 4096);
    await tester.pump();
    expect(find.text('1.0 KB / 4.0 KB  (25%)'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(dialog.cancelled, isTrue);
    expect(find.text('Cancelling…'), findsOneWidget);
    expect(find.text('bug.png'), findsOneWidget, reason: 'it stays until the transfer stops');

    dialog.close();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('bug.png'), findsNothing);
  });

  testWidgets('back cancels instead of closing it', (tester) async {
    final dialog = await showDialogFor(tester);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(dialog.cancelled, isTrue);
    expect(find.text('bug.png'), findsOneWidget);
  });

  testWidgets('closing removes only the dialog, even under another screen', (tester) async {
    final dialog = await showDialogFor(tester);
    navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('on top'))));
    await tester.pump(const Duration(milliseconds: 500));

    dialog.close();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('on top'), findsOneWidget);
    navigatorKey.currentState!.pop();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('bug.png'), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });
}
