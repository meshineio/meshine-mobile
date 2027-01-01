import 'dart:async';

import 'package:deskconn_mobile_app/core/background/background_work.dart';
import 'package:deskconn_mobile_app/core/file_explorer/models.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_background_service.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_controller.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_opens.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_registry.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_screen.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_stream.dart';
import 'package:deskconn_mobile_app/screens/terminal_open.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

DesktopSessionLaunchConfig _desktop(String realm, {String name = 'office'}) => DesktopSessionLaunchConfig(
  sessionKey: realm,
  desktopName: name,
  realm: realm,
  authId: 'user',
  privateKey: 'key',
  webRtcEnabled: false,
);

TerminalOpenRequest _request(String path, {String realm = 'r'}) =>
    TerminalOpenRequest(config: _desktop(realm), path: path);

class _FakeTerminalController extends TerminalController {
  _FakeTerminalController(DesktopSessionLaunchConfig config) : super(config: config);

  @override
  bool get isActive => true;

  @override
  bool get isReady => true;

  @override
  void dispose({bool endSession = true}) {}
}

void main() {
  group('the open message', () {
    test('gives its path', () {
      expect(terminalOpenPath({'op': 'open', 'path': '/home/me/plot.png'}), '/home/me/plot.png');
      expect(terminalOpenPath({'op': 'open', 'path': r'C:\Users\me\plot.png'}), r'C:\Users\me\plot.png');
    });

    test('is ignored without a path, and other ops are not it', () {
      expect(terminalOpenPath({'op': 'open'}), isNull);
      expect(terminalOpenPath({'op': 'open', 'path': ''}), isNull);
      expect(terminalOpenPath({'op': 'open', 'path': 3}), isNull);
      expect(terminalOpenPath({'op': 'ping', 'path': '/x'}), isNull);
    });
  });

  test('a request is named by the last part of its path', () {
    expect(_request('/home/me/plot.png').name, 'plot.png');
    expect(_request('/home/me/project/').name, 'project');
    expect(_request(r'C:\Users\me\report.docx').name, 'report.docx');
    expect(_request('/').name, '/');
  });

  group('requests', () {
    late TerminalOpens opens;
    late List<String> opened;
    late Completer<void> back;

    setUp(() {
      opened = [];
      back = Completer<void>();
      opens = TerminalOpens(
        opener: (request) {
          opened.add(request.path);
          return back.future;
        },
      );
    });

    test('from the terminal on screen open at once', () {
      opens.receive(_request('/a.png'), onScreen: true);
      expect(opened, ['/a.png']);
      expect(opens.isOpening, isTrue);
      expect(opens.waiting, isEmpty);
    });

    test('from a terminal not on screen wait, to be opened from the banner', () {
      opens.receive(_request('/a.png'), onScreen: false);
      expect(opened, isEmpty);
      expect([for (final r in opens.waiting) r.path], ['/a.png']);

      opens.openNext();
      expect(opened, ['/a.png']);
      expect(opens.waiting, isEmpty);
    });

    test('wait while one is open, one at a time', () async {
      opens.receive(_request('/a.png'), onScreen: true);
      opens.receive(_request('/b.png'), onScreen: true);
      opens.receive(_request('/c.png'), onScreen: true);
      expect(opened, ['/a.png']);
      expect([for (final r in opens.waiting) r.path], ['/b.png', '/c.png']);

      opens.openNext();
      expect(opened, ['/a.png'], reason: 'screens are not stacked');

      back.complete();
      await Future<void>.delayed(Duration.zero);
      expect(opens.isOpening, isFalse);
      expect([for (final r in opens.waiting) r.path], ['/b.png', '/c.png'], reason: 'the rest are not opened unasked');

      back = Completer<void>();
      opens.openNext();
      expect(opened, ['/a.png', '/b.png']);
    });

    test('for the same path wait once, and may be dismissed', () {
      opens.receive(_request('/a.png'), onScreen: false);
      opens.receive(_request('/b.png'), onScreen: false);
      opens.receive(_request('/a.png'), onScreen: false);
      expect([for (final r in opens.waiting) r.path], ['/b.png', '/a.png']);

      opens.receive(_request('/a.png', realm: 'other'), onScreen: false);
      expect(opens.waiting, hasLength(3), reason: 'the same path on another desktop is another file');

      opens.dismiss();
      expect(opens.waiting, isEmpty);
    });

    test('that wait are capped, dropping the oldest', () {
      for (var i = 0; i < TerminalOpens.maxWaiting + 5; i++) {
        opens.receive(_request('/f$i'), onScreen: false);
      }
      expect(opens.waiting, hasLength(TerminalOpens.maxWaiting));
      expect(opens.waiting.first.path, '/f5');
    });

    test('that fail to open let the next one open', () async {
      final failing = TerminalOpens(opener: (_) async => throw Exception('gone'));
      failing.receive(_request('/a.png'), onScreen: true);
      await Future<void>.delayed(Duration.zero);
      expect(failing.isOpening, isFalse);
    });
  });

  group('a file opens', () {
    test('in the viewer when the app can show it', () {
      for (final name in ['plot.PNG', 'clip.mp4', 'song.mp3', 'paper.pdf']) {
        expect(terminalOpenKind(name), TerminalOpenKind.preview, reason: name);
      }
    });

    test('in the editor when it is text', () {
      for (final name in ['main.go', 'notes.md', 'Makefile', 'Dockerfile', 'README', '.bashrc', '.env']) {
        expect(terminalOpenKind(name), TerminalOpenKind.text, reason: name);
      }
    });

    test('in Downloads when it is an APK', () {
      expect(terminalOpenKind('app-release.apk'), TerminalOpenKind.apk);
    });

    test('in another app otherwise', () {
      for (final name in ['report.docx', 'book.epub', 'archive.zip', 'a.out']) {
        expect(terminalOpenKind(name), TerminalOpenKind.other, reason: name);
      }
    });
  });

  test('a link is followed from the folder it is in', () {
    expect(resolveLinkTarget('/home/me/latest', 'build/out.png'), '/home/me/build/out.png');
    expect(resolveLinkTarget('/home/me/latest', '/srv/out.png'), '/srv/out.png');
    expect(resolveLinkTarget(r'C:\Users\me\latest', 'out.png'), r'C:\Users\me\out.png');
    expect(resolveLinkTarget(r'C:\Users\me\latest', r'D:\out.png'), r'D:\out.png');
  });

  test('browsing a file describes it', () {
    final file = FileBrowseResult.fromJson({
      'path': '/home/me/plot.png',
      'home_path': '/home/me',
      'is_dir': false,
      'size': 2048,
      'is_symlink': false,
      'has_more': false,
    });
    expect(file.isDir, isFalse);
    expect(file.size, 2048);

    final link = FileBrowseResult.fromJson({
      'path': '/home/me/latest',
      'home_path': '/home/me',
      'is_dir': false,
      'is_symlink': true,
      'link_target': 'build/out.png',
    });
    expect(link.isSymlink, isTrue);
    expect(link.linkTarget, 'build/out.png');

    final older = FileBrowseResult.fromJson({'path': '/home/me', 'home_path': '/home/me', 'entries': []});
    expect(older.isDir, isTrue, reason: 'a desktop that does not say only browses folders');
  });

  test('cancelled work ends without a notice', () async {
    final notices = <bool>[];
    final sub = BackgroundWork.instance.finished.listen((f) => notices.add(f.succeeded));
    addTearDown(sub.cancel);
    BackgroundWorkItem item(String id) =>
        BackgroundWorkItem(id: id, realm: 'r', kind: BackgroundWorkKind.download, file: 'a.docx');

    await expectLater(
      BackgroundWork.instance.track(item('cancelled'), () async => throw const TransferCancelled()),
      throwsA(isA<TransferCancelled>()),
    );
    await expectLater(
      BackgroundWork.instance.track(item('failed'), () async => throw Exception('gone')),
      throwsException,
    );
    await Future<void>.delayed(Duration.zero);
    expect(notices, [false], reason: 'only the failure is told of');
  });

  group('a terminal tab', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    testWidgets('opens what its terminal sends while on screen, and offers what others send', (tester) async {
      const realm = 'open-test-realm';
      final opened = <String>[];
      final saved = TerminalOpens.instance.opener;
      TerminalOpens.instance.opener = (request) async => opened.add(request.path);
      addTearDown(() {
        TerminalOpens.instance.opener = saved;
        TerminalOpens.instance.dismiss();
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      final group = TerminalRegistry().groupFor(realm);
      addTearDown(() => TerminalRegistry().closeTerminal(realm, release: false));
      final shown = _FakeTerminalController(_desktop(realm));
      final hidden = _FakeTerminalController(_desktop(realm));
      group.addTab(hidden);
      group.addTab(shown);
      group.selectTab(group.tabs.last.id);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TerminalTabsView(realm: realm, desktopName: 'office', webRtcEnabled: false, embedded: true),
          ),
        ),
      );
      await tester.pump();

      shown.onOpen!('/home/me/plot.png');
      await tester.pump();
      expect(opened, ['/home/me/plot.png']);

      hidden.onOpen!('/home/me/notes.md');
      await tester.pump();
      expect(opened, ['/home/me/plot.png']);
      expect([for (final r in TerminalOpens.instance.waiting) r.path], ['/home/me/notes.md']);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      shown.onOpen!('/home/me/later.png');
      await tester.pump();
      expect(opened, ['/home/me/plot.png'], reason: 'nothing opens while the app is in the background');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
  });

  group('the banner', () {
    testWidgets('offers the first that waits, opens it on a tap, and dismisses them all', (tester) async {
      final opened = <String>[];
      final back = Completer<void>();
      final opens = TerminalOpens(
        opener: (request) {
          opened.add(request.path);
          return back.future;
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => Stack(
            fit: StackFit.expand,
            children: [
              child!,
              TerminalOpenBanner(opens: opens),
            ],
          ),
          home: const Scaffold(body: SizedBox()),
        ),
      );
      expect(find.textContaining('Tap to open'), findsNothing);

      opens.receive(_request('/home/me/plot.png'), onScreen: false);
      opens.receive(_request('/home/me/notes.md'), onScreen: false);
      await tester.pump();
      expect(find.text('Tap to open plot.png'), findsOneWidget);
      expect(find.text('From office, and 1 more'), findsOneWidget);

      await tester.tap(find.text('Tap to open plot.png'));
      await tester.pump();
      expect(opened, ['/home/me/plot.png']);
      expect(find.textContaining('Tap to open'), findsNothing, reason: 'hidden while one is open');

      back.complete();
      await tester.pump();
      expect(find.text('Tap to open notes.md'), findsOneWidget);
      expect(find.text('From office'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();
      expect(find.textContaining('Tap to open'), findsNothing);
      expect(opened, ['/home/me/plot.png']);
    });
  });
}
