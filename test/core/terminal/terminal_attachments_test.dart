import 'dart:async';

import 'package:deskconn_mobile_app/core/background/background_work.dart';
import 'package:deskconn_mobile_app/core/file_explorer/models.dart';
import 'package:deskconn_mobile_app/core/terminal/attachment_strip.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_attachments.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime(2026, 12, 30, 14, 25, 1);

AttachmentFile _file(String name, {int size = 100}) => (path: '/phone/$name', name: name, size: size);

FileEntry _entry(String name, DateTime mtime) => FileEntry(
  name: name,
  path: '/home/me/.cache/deskconn/attachments/$name',
  isDir: false,
  size: 1,
  mtime: mtime.millisecondsSinceEpoch ~/ 1000,
  mode: 384,
  isSymlink: false,
);

class _FakeUploader implements AttachmentUploader {
  final uploads = <String>[];
  final deleted = <String>[];
  var prepared = 0;
  List<FileEntry> existing = const [];

  /// Fails the next prepare or upload with this, once.
  Object? failPrepare;
  Object? failUpload;

  /// How many uploads succeed before [failUpload] fails one.
  var failAfter = 0;

  /// While set, an upload waits on it.
  Completer<void>? hold;

  @override
  Future<FileBrowseResult> prepare() async {
    prepared++;
    if (failPrepare case final error?) {
      failPrepare = null;
      throw error;
    }
    return FileBrowseResult(path: '/home/me/.cache/deskconn/attachments', homePath: '/home/me', entries: existing);
  }

  @override
  Future<void> upload(
    AttachmentFile file,
    String dir,
    String name, {
    required void Function(int sent, int total) onProgress,
    required bool Function() cancelled,
  }) async {
    onProgress(file.size ~/ 2, file.size);
    if (hold case final hold?) await hold.future;
    if (cancelled()) throw const TransferCancelled();
    if (failUpload case final error? when uploads.length >= failAfter) {
      failUpload = null;
      throw error;
    }
    uploads.add(name);
  }

  @override
  Future<void> delete(String path) async => deleted.add(path);
}

void main() {
  group('an attachment is named', () {
    test('with the time first, so that names do not clash', () {
      expect(attachmentName('bug.png', _now), '20261230-142501-bug.png');
    });

    test('with only characters a path needs no quoting for', () {
      expect(attachmentName('Screen Shot (2).png', _now), '20261230-142501-Screen_Shot_2_.png');
      expect(attachmentName("it's ünïcode.txt", _now), '20261230-142501-it_s_n_code.txt');
      expect(attachmentName('.hidden', _now), '20261230-142501-hidden');
      expect(attachmentName('???', _now), '20261230-142501-file');
    });

    test('short enough, keeping its extension', () {
      final name = attachmentName('${'a' * 200}.jpeg', _now);
      expect(name, endsWith('.jpeg'));
      expect(name.length, '20261230-142501-'.length + 80);
    });
  });

  group('the paths pasted', () {
    test('are full, separated and followed by a space', () {
      expect(attachmentPaste('/home/me/a', ['x.png']), '/home/me/a/x.png ');
      expect(attachmentPaste('/home/me/a', ['x.png', 'y.pdf']), '/home/me/a/x.png /home/me/a/y.pdf ');
    });

    test('use the desktop\'s separator', () {
      expect(
        attachmentPaste(r'C:\Users\me\.cache\deskconn\attachments', ['x.png']),
        r'C:\Users\me\.cache\deskconn\attachments\x.png ',
      );
    });

    test('are quoted only when the folder needs it', () {
      expect(attachmentPaste(r'C:\Users\Jo Ann\a', ['x.png']), r'"C:\Users\Jo Ann\a\x.png" ');
      expect(attachmentPaste('/home/jo ann/a', ['x.png']), "'/home/jo ann/a/x.png' ");
      expect(attachmentPaste("/home/o'brien/a", ['x.png']), r"'/home/o'\''brien/a/x.png' ");
      expect(attachmentPaste(r'/home/$me/a', ['x.png']), r"'/home/$me/a/x.png' ");
      expect(attachmentPaste('/home/me/a', ['x.png']), '/home/me/a/x.png ', reason: 'plain paths stay plain');
    });

    test('never press Enter', () {
      expect(attachmentPaste('/a', ['x', 'y']), isNot(contains('\n')));
      expect(attachmentPaste('/a', ['x', 'y']), isNot(contains('\r')));
    });
  });

  group('attachments', () {
    late _FakeUploader uploader;
    late List<String> pasted;
    late TerminalAttachments attachments;

    setUp(() {
      uploader = _FakeUploader();
      pasted = [];
      attachments = TerminalAttachments(
        uploader: uploader,
        paste: pasted.add,
        describeError: (e) => 'failed: $e',
        now: () => _now,
      );
    });

    test('are uploaded, then their paths pasted once', () async {
      await attachments.send([_file('bug.png'), _file('log.txt')]);
      expect(uploader.uploads, ['20261230-142501-bug.png', '20261230-142501-log.txt']);
      expect(pasted, [
        '/home/me/.cache/deskconn/attachments/20261230-142501-bug.png '
            '/home/me/.cache/deskconn/attachments/20261230-142501-log.txt ',
      ]);
      expect(attachments.batch, isNull);
    });

    test('do not overwrite one of the same name sent before', () async {
      uploader.existing = [_entry('20261230-142501-bug.png', _now)];
      await attachments.send([_file('bug.png')]);
      expect(uploader.uploads, ['20261230-142501-2-bug.png']);
      expect(pasted.single, endsWith('/20261230-142501-2-bug.png '));
    });

    test('of the same name in one batch are kept apart', () async {
      await attachments.send([_file('image.jpg'), _file('image.jpg')]);
      expect(uploader.uploads, ['20261230-142501-image.jpg', '20261230-142501-2-image.jpg']);
    });

    test('show how far along they are', () async {
      uploader.hold = Completer();
      final sending = attachments.send([_file('a.png', size: 100), _file('b.png', size: 300)]);
      await Future<void>.delayed(Duration.zero);
      expect(attachments.batch!.progress, closeTo(50 / 400, 0.001));
      uploader.hold!.complete();
      await sending;
    });

    test('cancelled are not pasted, and the next batch may start', () async {
      uploader.hold = Completer();
      final sending = attachments.send([_file('a.png'), _file('b.png')]);
      await Future<void>.delayed(Duration.zero);
      attachments.cancel();
      expect(attachments.batch!.cancelling, isTrue);
      uploader.hold!.complete();
      await sending;
      expect(pasted, isEmpty);
      expect(uploader.uploads, isEmpty);
      expect(attachments.batch, isNull);

      uploader.hold = null;
      await attachments.send([_file('c.png')]);
      expect(pasted, hasLength(1));
    });

    test('that fail say why, and Retry goes on from the one that failed', () async {
      // The first is up; the second fails.
      uploader.failAfter = 1;
      uploader.failUpload = Exception('disk full');
      await attachments.send([_file('a.png'), _file('b.png'), _file('c.png')]);
      expect(uploader.uploads, ['20261230-142501-a.png']);
      expect(attachments.batch!.error, 'failed: Exception: disk full');
      expect(pasted, isEmpty);

      await attachments.retry();
      expect(uploader.uploads, ['20261230-142501-a.png', '20261230-142501-b.png', '20261230-142501-c.png']);
      expect(uploader.prepared, 1, reason: 'the folder is ready already');
      expect(pasted.single.split(' ').where((p) => p.isNotEmpty), hasLength(3), reason: 'every path, once');
      expect(attachments.batch, isNull);
    });

    test('whose folder could not be made are retried from the start', () async {
      uploader.failPrepare = Exception('no_such_procedure');
      await attachments.send([_file('a.png')]);
      expect(attachments.batch!.error, isNotNull);
      await attachments.retry();
      expect(uploader.prepared, 2);
      expect(pasted, hasLength(1));
    });

    test('that failed may be dismissed', () async {
      uploader.failUpload = Exception('gone');
      await attachments.send([_file('a.png')]);
      attachments.cancel();
      expect(attachments.batch, isNull);
      expect(pasted, isEmpty);
    });

    test('wait for the batch being sent', () async {
      uploader.hold = Completer();
      final sending = attachments.send([_file('a.png')]);
      await attachments.send([_file('b.png')]);
      uploader.hold!.complete();
      await sending;
      expect(uploader.uploads, ['20261230-142501-a.png']);
    });

    test('older than a week are deleted as others are sent', () async {
      uploader.existing = [
        _entry('old.png', _now.subtract(const Duration(days: 8))),
        _entry('recent.png', _now.subtract(const Duration(days: 2))),
      ];
      await attachments.send([_file('a.png')]);
      await Future<void>.delayed(Duration.zero);
      expect(uploader.deleted, ['/home/me/.cache/deskconn/attachments/old.png']);
    });
  });

  test('Files turned off is said plainly', () {
    expect(
      attachmentErrorMessage(Exception('wamp.error.no_such_procedure'), 'work-laptop'),
      'Files is turned off on work-laptop. Turn it on there with `desk setup`.',
    );
  });

  group('the strip', () {
    late _FakeUploader uploader;
    late TerminalAttachments attachments;

    Future<void> pumpStrip(WidgetTester tester) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AttachmentStrip(attachments: attachments)),
      ),
    );

    setUp(() {
      uploader = _FakeUploader();
      attachments = TerminalAttachments(uploader: uploader, paste: (_) {}, describeError: (e) => 'Disk full');
    });

    testWidgets('shows the upload, and its ✕ cancels it', (tester) async {
      await pumpStrip(tester);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      uploader.hold = Completer();
      unawaited(attachments.send([_file('bug.png')]));
      await tester.pump();
      expect(find.text('bug.png'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();
      expect(find.text('Cancelling'), findsOneWidget);
      uploader.hold!.complete();
      await tester.pump();
      expect(find.text('bug.png'), findsNothing);
    });

    testWidgets('says why it failed, with Retry', (tester) async {
      await pumpStrip(tester);
      uploader.failUpload = Exception('x');
      await tester.runAsync(() => attachments.send([_file('a.png'), _file('b.png')]));
      await tester.pump();
      expect(find.text('2 files'), findsOneWidget);
      expect(find.text('Disk full'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.text('Retry'));
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pump();
      expect(find.text('Disk full'), findsNothing);
      expect(find.text('2 files'), findsNothing);
    });
  });
}
