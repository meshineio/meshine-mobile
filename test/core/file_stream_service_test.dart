import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:deskconn_mobile_app/core/background/background_work.dart';
import 'package:deskconn_mobile_app/core/file_explorer/file_explorer_controller.dart';
import 'package:deskconn_mobile_app/core/file_explorer/models.dart';
import 'package:deskconn_mobile_app/core/wamp/core_webrtc.dart' as rtc;
import 'package:deskconn_mobile_app/core/wamp/file_stream_service.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart' hide Invocation;
import 'package:flutter_test/flutter_test.dart';
import 'package:xconn/webrtc.dart' as core;
import 'package:xconn/xconn.dart' show ProtocolError;

class _NativeChannel implements core.DataChannel {
  final packet = Completer<Object>();
  var reads = 0;

  @override
  Future<void> get closed => Future.value();

  @override
  Future<Object> receive() async {
    if (reads++ == 0) return packet.future;
    throw ProtocolError('WebRTC receive queue overflow');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Peer implements Session {
  _Peer([this.contents = const []]);

  final List<int> contents;
  final channels = <_FileChannel>[];

  /// How each write is answered once its data is in, by its number from 0; null for at once.
  Future<Map<String, Object?>>? Function(int write)? answerWrite;
  var writes = 0;
  var answersInit = true;
  var initAsked = false;
  final pieces = <(int, int)>[];

  /// The offsets and sizes written, in order of offset, each once.
  List<(int, int)> get written => pieces.toSet().toList()..sort((a, b) => a.$1.compareTo(b.$1));

  @override
  Future<RPCByteStream> openRPCStream(String procedure, {bool input = false}) async {
    final operation = procedure.split('.').last;
    expect(procedure, 'com.deskconn.file.stream.$operation');
    expect(input, operation == 'init' || operation == 'write');
    final channel = _FileChannel(contents, operation, this);
    channels.add(channel);
    return channel;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// The fake server speaks the same length-framed encrypted protocol as DeskConn.
class _FileChannel implements RPCByteStream {
  _FileChannel(this.contents, this.operation, this.peer) {
    _reader = StreamIterator(_output.stream);
  }

  final List<int> contents;
  final String operation;
  final _Peer peer;
  final _output = StreamController<Uint8List>();
  late final StreamIterator<Uint8List> _reader;
  Uint8List _buffer = Uint8List(0);
  final DartChacha20 cipher = Chacha20.poly1305Aead().toSync();
  SecretKeyData? sendKey;
  SecretKeyData? receiveKey;
  var closed = false;
  var remainingWrite = 0;
  final requests = <String>[];
  final bodies = <Map<String, dynamic>>[];
  final readLengths = <int>[];

  void _frame(List<int> payload) {
    final frame = Uint8List(4 + payload.length);
    ByteData.sublistView(frame).setUint32(0, payload.length);
    frame.setRange(4, frame.length, payload);
    _output.add(frame);
  }

  void _encrypted(List<int> payload) {
    final box = cipher.encryptSync(payload, secretKey: sendKey!);
    _frame([...box.nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  void _reply(Map<String, Object?> response) {
    if (!closed) _encrypted(utf8.encode(jsonEncode(response)));
  }

  @override
  Future<Uint8List> readExact(int size) async {
    while (_buffer.length < size) {
      if (!await _reader.moveNext()) throw StateError('RPC stream ended');
      _buffer = Uint8List.fromList([..._buffer, ..._reader.current]);
    }
    final value = Uint8List.sublistView(_buffer, 0, size);
    _buffer = Uint8List.sublistView(_buffer, size);
    return value;
  }

  @override
  Future<void> writeAll(Uint8List frame) async {
    expect(ByteData.sublistView(frame).getUint32(0), frame.length - 4);
    final bytes = frame.sublist(4);
    if (receiveKey == null) {
      final key = (jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>)['public_key'] as String;
      final pair = await X25519().newKeyPair();
      final shared = await X25519().sharedSecretKey(
        keyPair: pair,
        remotePublicKey: SimplePublicKey(base64Decode(key), type: KeyPairType.x25519),
      );
      final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
      sendKey = await hkdf.deriveKey(secretKey: shared, info: utf8.encode('backendToFrontend'));
      receiveKey = await hkdf.deriveKey(secretKey: shared, info: utf8.encode('frontendToBackend'));
      final public = await pair.extractPublicKey();
      _frame(utf8.encode(jsonEncode({'public_key': base64Encode(public.bytes)})));
      return;
    }
    final plain = cipher.decryptSync(
      SecretBox(
        bytes.sublist(12, bytes.length - 16),
        nonce: bytes.sublist(0, 12),
        mac: Mac(bytes.sublist(bytes.length - 16)),
      ),
      secretKey: receiveKey!,
    );
    if (remainingWrite > 0) {
      remainingWrite -= plain.length;
      if (remainingWrite == 0) {
        final answer = peer.answerWrite?.call(peer.writes++);
        if (answer != null) {
          unawaited(answer.then(_reply));
        } else {
          _reply({'ok': true});
        }
        peer.pieces.add((bodies.last['offset'] as int, bodies.last['length'] as int));
      }
      return;
    }
    final request = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
    if (request['op'] == 'init') peer.initAsked = true;
    if (request['op'] == 'init' && !peer.answersInit) return;
    final op = request['op'] as String;
    expect(op, operation);
    requests.add(op);
    bodies.add(request);
    _reply({
      'ok': true,
      if (op == 'list')
        'entries': [
          {'rel_path': 'file', 'size': contents.length},
        ],
    });
    if (op == 'write') remainingWrite = request['length'] as int;
    if (op == 'read') {
      final offset = request['offset'] as int;
      final length = request['length'] as int;
      readLengths.add(length);
      for (var start = offset; start < offset + length; start += 64 * 1024) {
        final end = min(start + 64 * 1024, offset + length);
        _encrypted(contents.sublist(start, end));
      }
    }
  }

  var aborted = false;

  @override
  Future<void> abort() {
    aborted = true;
    return close();
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    await _reader.cancel();
    await _output.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('channel delivers final queued packet before remote close notification', () async {
    final native = _NativeChannel();
    final channel = rtc.AppDataChannel(native);
    final messages = <String>[];
    final closed = Completer<void>();
    channel.onMessage = (message) => messages.add(message.text);
    channel.onDataChannelState = (_) => closed.complete();
    await Future<void>.delayed(Duration.zero);
    native.packet.complete('final acknowledgement');
    await closed.future.timeout(const Duration(seconds: 2));
    expect(messages, ['final acknowledgement']);
    expect(channel.failure.toString(), contains('WebRTC receive queue overflow'));
  });

  test('download receives a framed list reply and closes its RPC stream', () async {
    final directory = await Directory.systemTemp.createTemp('file-stream-test-');
    addTearDown(() => directory.delete(recursive: true));
    final destination = await File('${directory.path}/download').open(mode: FileMode.write);
    addTearDown(destination.close);
    final peer = _Peer();
    await FileStreamService(peer).downloadFile('/empty', destination);
    expect(peer.channels.single.requests, ['list']);
    expect(peer.channels.single.closed, isTrue);
  });

  test('download preserves file bytes when the read reply arrives during send', () async {
    final directory = await Directory.systemTemp.createTemp('file-stream-test-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/download');
    final destination = await file.open(mode: FileMode.write);
    addTearDown(destination.close);
    final peer = _Peer([1, 2, 3, 4]);
    await FileStreamService(peer).downloadFile('/file', destination);
    expect(await file.readAsBytes(), [1, 2, 3, 4]);
    expect(peer.channels.every((channel) => channel.closed), isTrue);
  });

  test('large parallel download bounds response bursts and preserves every byte', () async {
    final directory = await Directory.systemTemp.createTemp('file-stream-test-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/download');
    final destination = await file.open(mode: FileMode.write);
    addTearDown(destination.close);
    final contents = Uint8List(14 * 1024 * 1024 + 123);
    for (var i = 0; i < contents.length; i++) {
      contents[i] = i % 251;
    }
    final peer = _Peer(contents);
    var progress = 0;
    await FileStreamService(peer).downloadFile(
      '/large-file',
      destination,
      onProgress: (received, total) {
        expect(total, contents.length);
        progress = received;
      },
    );
    expect(await file.readAsBytes(), contents);
    expect(progress, contents.length);
    expect(peer.channels.expand((channel) => channel.readLengths), everyElement(lessThanOrEqualTo(1024 * 1024)));
    expect(peer.channels.every((channel) => channel.closed), isTrue);
  });

  test('a cancelled download stops between chunks and closes its streams', () async {
    final directory = await Directory.systemTemp.createTemp('file-stream-test-');
    addTearDown(() => directory.delete(recursive: true));
    final destination = await File('${directory.path}/download').open(mode: FileMode.write);
    addTearDown(destination.close);
    final peer = _Peer(Uint8List(8 * 1024 * 1024));
    var received = 0;
    var cancel = false;
    await expectLater(
      FileStreamService(peer).downloadFile(
        '/large-file',
        destination,
        onProgress: (done, total) {
          received = done;
          if (done >= 1024 * 1024) cancel = true;
        },
        cancelled: () => cancel,
      ),
      throwsA(isA<TransferCancelled>()),
    );
    expect(received, lessThan(8 * 1024 * 1024));
    expect(peer.channels.every((channel) => channel.closed), isTrue);
  });

  test('a cancelled upload stops between chunks and closes its streams', () async {
    final directory = await Directory.systemTemp.createTemp('file-stream-test-');
    addTearDown(() => directory.delete(recursive: true));
    // Chunks of 1 MB, sent by one worker: cancelled once the first is sent.
    final file = await File('${directory.path}/upload').writeAsBytes(Uint8List(12 * 1024 * 1024));
    final peer = _Peer();
    var sent = 0;
    await expectLater(
      FileStreamService(
        peer,
      ).uploadFile(file.path, '/', numWorkers: 1, onProgress: (done, total) => sent = done, cancelled: () => sent > 0),
      throwsA(isA<TransferCancelled>()),
    );
    expect(sent, 256 * 1024);
    expect(peer.channels.every((channel) => channel.closed), isTrue);
  });

  test('an upload cancelled as its last chunk is sent has finished', () async {
    final directory = await Directory.systemTemp.createTemp('file-stream-test-');
    addTearDown(() => directory.delete(recursive: true));
    final file = await File('${directory.path}/upload').writeAsBytes(Uint8List(1024 * 1024));
    var sent = 0;
    await FileStreamService(
      _Peer(),
    ).uploadFile(file.path, '/', onProgress: (done, total) => sent = done, cancelled: () => sent >= 1024 * 1024);
    expect(sent, 1024 * 1024);
  });

  test('an empty file cancelled while its upload starts is cancelled', () async {
    final directory = await Directory.systemTemp.createTemp('file-stream-test-');
    addTearDown(() => directory.delete(recursive: true));
    final file = await File('${directory.path}/empty').writeAsBytes(const []);
    await expectLater(
      FileStreamService(_Peer()).uploadFile(file.path, '/', cancelled: () => true),
      throwsA(isA<TransferCancelled>()),
    );
  });

  test('a folder is made with the mode asked for', () async {
    final peer = _Peer();
    await FileStreamService(peer).makeDirectory('.cache/deskconn', 'attachments', mode: 448);
    final init = peer.channels.single.bodies.single;
    expect(init['path'], '.cache/deskconn');
    expect(init['entries'], [
      {'rel_path': 'attachments', 'size': 0, 'mode': 448, 'is_dir': true},
    ]);
    expect(init['target_is_dir_hint'], isTrue, reason: 'so the folder is made in the parent, not as it');
    expect(peer.channels.single.closed, isTrue);
  });

  test('an upload may name the file and give its mode', () async {
    final directory = await Directory.systemTemp.createTemp('file-stream-test-');
    addTearDown(() => directory.delete(recursive: true));
    final file = await File('${directory.path}/IMG 1.png').writeAsBytes([1, 2, 3]);
    final peer = _Peer();
    await FileStreamService(peer).uploadFile(file.path, '/home/me/a', remoteName: 'x-IMG_1.png', mode: 384);
    final init = peer.channels.first.bodies.single;
    expect(init['path'], '/home/me/a/x-IMG_1.png');
    expect(init['entries'], [
      {'rel_path': 'x-IMG_1.png', 'size': 3, 'mode': 384, 'is_dir': false},
    ]);
  });

  test('upload retains ready and final acknowledgements received during send', () async {
    final directory = await Directory.systemTemp.createTemp('file-stream-test-');
    addTearDown(() => directory.delete(recursive: true));
    final file = await File('${directory.path}/upload').writeAsBytes([1, 2, 3]);
    final peer = _Peer();
    await FileStreamService(peer).uploadFile(file.path, '/');
    expect(peer.channels.map((channel) => channel.requests), [
      ['init'],
      ['write'],
    ]);
    expect(peer.channels.every((channel) => channel.closed), isTrue);
  });

  group('on a bad connection', () {
    const kb = 1024;
    const mb = 1024 * kb;
    const ok = {'ok': true};
    Future<Map<String, Object?>> never() => Completer<Map<String, Object?>>().future;

    Future<File> upload(int size) async {
      final directory = await Directory.systemTemp.createTemp('file-stream-test-');
      addTearDown(() => directory.delete(recursive: true));
      return File('${directory.path}/upload').writeAsBytes(Uint8List(size));
    }

    void expectWhole(_Peer peer, int size) {
      var end = 0;
      for (final (offset, length) in peer.written) {
        expect(offset, end);
        end += length;
      }
      expect(end, size);
    }

    test('chunks grow while they are confirmed fast', () async {
      final peer = _Peer();
      await FileStreamService(peer).uploadFile((await upload(4 * mb)).path, '/', numWorkers: 1);
      expectWhole(peer, 4 * mb);
      expect(peer.pieces.map((piece) => piece.$2 ~/ kb), [256, 512, 512, 512, 512, 512, 512, 512, 256]);
    });

    test('a slow chunk is waited for while others still arrive', () async {
      final peer = _Peer()..answerWrite = (n) => Future.delayed(Duration(milliseconds: n == 0 ? 1500 : 200), () => ok);
      await FileStreamService(
        peer,
        uploadStallTimeout: const Duration(milliseconds: 800),
      ).uploadFile((await upload(12 * mb)).path, '/', numWorkers: 2);
      expectWhole(peer, 12 * mb);
      expect(peer.pieces, hasLength(peer.written.length), reason: 'nothing is sent twice');
    });

    test('a chunk that stalls is sent again in small pieces on a new stream', () async {
      final peer = _Peer()..answerWrite = (n) => n == 1 ? never() : null;
      var sent = 0;
      await FileStreamService(
        peer,
        uploadStallTimeout: const Duration(milliseconds: 500),
      ).uploadFile((await upload(768 * kb + 5)).path, '/', numWorkers: 1, onProgress: (done, _) => sent = done);
      expect(peer.pieces, [
        (0, 256 * kb),
        (256 * kb, 512 * kb),
        (256 * kb, 256 * kb),
        (512 * kb, 256 * kb),
        (768 * kb, 5),
      ]);
      expect(sent, 768 * kb + 5);
      expect(peer.channels.map((channel) => (channel.operation, channel.aborted)), [
        ('init', false),
        ('write', true),
        ('write', false),
      ]);
      expect(peer.channels.every((channel) => channel.closed), isTrue);
    });

    test('a chunk that keeps stalling fails the upload and drops its streams', () async {
      final peer = _Peer()..answerWrite = (_) => never();
      await expectLater(
        FileStreamService(
          peer,
          uploadStallTimeout: const Duration(milliseconds: 300),
        ).uploadFile((await upload(256 * kb)).path, '/'),
        throwsA(isA<TimeoutException>()),
      );
      expect(peer.pieces, hasLength(3));
      expect(peer.channels.skip(1).every((channel) => channel.aborted), isTrue);
    });

    test('a chunk the desktop refuses is not sent again', () async {
      final peer = _Peer()..answerWrite = (_) async => {'ok': false, 'error': 'no space left on device'};
      await expectLater(
        FileStreamService(peer).uploadFile((await upload(256 * kb)).path, '/'),
        throwsA(isA<StateError>()),
      );
      expect(peer.pieces, hasLength(1));
    });

    test('a stalled upload can be cancelled at once', () async {
      final peer = _Peer()..answerWrite = (_) => never();
      final watch = Stopwatch()..start();
      await expectLater(
        FileStreamService(peer).uploadFile((await upload(mb)).path, '/', cancelled: () => peer.writes > 0),
        throwsA(isA<TransferCancelled>()),
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    group('a failed upload', () {
      _Peer refusing() => _Peer()..answerWrite = (_) async => {'ok': false, 'error': 'no space left on device'};
      Future<void> run(_Explorer explorer, {bool save = false, bool Function()? cancelled}) async =>
          explorer.upload((await upload(mb)).path, '/dir', stopOnDisconnect: !save, cancelled: cancelled);
      Matcher left(String cause, {String note = UploadFailed.partLeft}) => throwsA(
        isA<UploadFailed>().having((e) => '${e.cause}', 'cause', contains(cause)).having((e) => e.note, 'note', note),
      );

      test('deletes what it wrote while still counted as work', () async {
        for (final there in [_nothing, _nothingOnWindows]) {
          final explorer = _Explorer(refusing(), there: there);
          await expectLater(run(explorer), throwsA(isA<StateError>()));
          expect(explorer.deleted, ['/dir/upload']);
          expect(explorer.workingAtDelete, isTrue);
        }
      });

      test('says so when the file it was replacing is gone', () async {
        final explorer = _Explorer(refusing(), there: _entry());
        await expectLater(run(explorer), left('no space left', note: UploadFailed.replacedFileGone));
        expect(explorer.deleted, ['/dir/upload']);

        final peer = _Peer()..answerWrite = (_) => never();
        await expectLater(
          run(_Explorer(peer, there: _entry()), cancelled: () => peer.writes > 0),
          throwsA(isA<TransferCancelled>().having((e) => e.note, 'note', UploadFailed.replacedFileGone)),
        );
      });

      test('looks again when what was there was not known', () async {
        final explorer = _Explorer(refusing(), there: StateError('timed out'), thereLater: _entry());
        await expectLater(run(explorer), throwsA(isA<StateError>()));
        expect(explorer.deleted, ['/dir/upload']);
      });

      test('counts as work from the start, and can be cancelled then', () async {
        final peer = _Peer();
        final explorer = _Explorer(peer, there: Completer<FileBrowseResult>().future);
        await expectLater(
          run(explorer, cancelled: () => explorer.workingAtStat != null),
          throwsA(isA<TransferCancelled>()),
        );
        expect(explorer.workingAtStat, isTrue);
        expect(peer.channels, isEmpty);
      });

      test('says so when it cannot delete what it wrote', () async {
        await expectLater(run(_Explorer(refusing(), canDelete: false)), left('no space left'));
      });

      test('never starts over a folder of the same name', () async {
        final peer = _Peer();
        final explorer = _Explorer(peer, there: _entry(isDir: true));
        await expectLater(run(explorer), throwsA(isA<UploadNameIsFolder>()));
        expect(peer.channels, isEmpty);
        expect(explorer.deleted, isEmpty);
      });

      test('deletes nothing when what was there is a link or unknown', () async {
        for (final there in [_entry(isSymlink: true), StateError('timed out')]) {
          final explorer = _Explorer(refusing(), there: there);
          await expectLater(run(explorer), left('no space left'));
          expect(explorer.deleted, isEmpty);

          final peer = _Peer()..answerWrite = (_) => never();
          final stopped = _Explorer(peer, there: there);
          await expectLater(
            run(stopped, cancelled: () => peer.writes > 0),
            throwsA(isA<TransferCancelled>().having((e) => e.note, 'note', UploadFailed.partLeft)),
          );
          expect(stopped.deleted, isEmpty);
        }
      });

      test('leaves a file being saved', () async {
        final explorer = _Explorer(refusing());
        await expectLater(run(explorer, save: true), throwsA(isA<StateError>()));
        expect(explorer.deleted, isEmpty);
      });

      test('leaves the file that was there when it never began', () async {
        final explorer = _Explorer(_Unreachable(), there: _entry());
        await expectLater(run(explorer), throwsA(isA<StateError>()));
        expect(explorer.deleted, isEmpty);
      });

      test('that may have begun deletes only a file that was not there', () async {
        Future<_Explorer> stopped({Object? there, bool madeYet = true}) async {
          final peer = _Peer()..answersInit = false;
          final explorer = _Explorer(peer, there: there, madeYet: madeYet);
          await expectLater(
            run(explorer, cancelled: () => peer.initAsked),
            throwsA(
              isA<TransferCancelled>().having(
                (e) => e.note,
                'note',
                there == null && madeYet ? null : UploadFailed.partLeft,
              ),
            ),
          );
          expect(peer.channels.single.aborted, isTrue);
          return explorer;
        }

        expect((await stopped()).deleted, ['/dir/upload']);
        expect((await stopped(madeYet: false)).deleted, isEmpty);
        expect((await stopped(there: _entry())).deleted, isEmpty);
      });
    });
  });
}

final Object _nothing = StateError('lstat /dir/upload: no such file or directory');
final Object _nothingOnWindows = StateError('CreateFile upload: The system cannot find the file specified.');

FileBrowseResult _entry({bool isDir = false, bool isSymlink = false}) =>
    FileBrowseResult(path: '/dir/upload', homePath: '/', entries: const [], isDir: isDir, isSymlink: isSymlink);

class _Unreachable extends _Peer {
  @override
  Future<RPCByteStream> openRPCStream(String procedure, {bool input = false}) async => throw StateError('unreachable');
}

class _Explorer extends FileExplorerController {
  _Explorer(Session session, {this.canDelete = true, this.madeYet = true, Object? there, Object? thereLater})
    : there = [there ?? _nothing, thereLater ?? there ?? _nothing],
      super(session, 'test.upload');

  final bool canDelete;

  /// Whether the desktop has made the file when it's asked to delete it.
  final bool madeYet;

  /// What the upload's name is on the desktop beforehand and later, or why that's not known.
  final List<Object> there;
  final deleted = <String>[];
  bool? workingAtStat;
  bool? workingAtDelete;

  bool get _working => BackgroundWork.instance.items.value.isNotEmpty;

  @override
  Future<FileBrowseResult> stat(String path) async {
    final answer = workingAtStat == null ? there.first : there.last;
    workingAtStat ??= _working;
    if (answer is FileBrowseResult) return answer;
    if (answer is Future<FileBrowseResult>) return answer;
    throw answer;
  }

  @override
  Future<void> delete(String path, {Duration timeout = Duration.zero}) async {
    workingAtDelete = _working;
    if (!canDelete) throw StateError('unreachable');
    if (!madeYet) throw _nothing;
    deleted.add(path);
  }
}
