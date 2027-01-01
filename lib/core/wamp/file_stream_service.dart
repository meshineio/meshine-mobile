import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../background/background_work.dart';
import 'core_client.dart';
import 'rpc_stream.dart';

class FileStreamRangeResult {
  FileStreamRangeResult({required this.offset, required this.length, required this.chunks});

  final int offset;
  final int length;
  final Stream<Uint8List> chunks;
}

// Confirmed one by one, and the connection may buffer all that's in flight: they start small, so a
// slow connection confirms one well within the stall timeout, and grow while they are confirmed fast.
const int _minUploadChunkSize = 256 * 1024;
const int _maxUploadChunkSize = 512 * 1024;
const Duration _fastUploadChunk = Duration(seconds: 2);
const int _uploadAttempts = 3;
const Duration _uploadStallTimeout = Duration(seconds: 30);
const Duration _uploadRetryDelay = Duration(seconds: 1);
const int _downloadChunkSize = 1024 * 1024;
const int _defaultParallelWorkers = 4;
const int _wireChunkSize = 64 * 1024;
const Duration _requestTimeout = Duration(seconds: 15);

/// The desktop refused a request: asking again gets the same answer.
class _RemoteFileError extends StateError {
  _RemoteFileError(super.message);
}

/// Gives up on an upload's steps once [stopped] returns an error, or nothing in the whole upload has
/// moved for [stallTimeout], times the step's patience.
class UploadWatch {
  UploadWatch({required this.stallTimeout, required this.stopped});

  final Duration stallTimeout;
  final Object? Function() stopped;
  final _clock = Stopwatch()..start();
  var _lastMove = Duration.zero;

  void moved() => _lastMove = _clock.elapsed;

  Future<T> wait<T>(Future<T> step, {double patience = 1}) {
    final limit = stallTimeout * patience;
    final result = Completer<T>();
    final began = _clock.elapsed;
    final timer = Timer.periodic(const Duration(milliseconds: 200), (timer) {
      final since = _lastMove > began ? _lastMove : began;
      final error =
          stopped() ?? (_clock.elapsed - since >= limit ? TimeoutException('The upload stalled', limit) : null);
      if (error == null) return;
      timer.cancel();
      if (!result.isCompleted) result.completeError(error);
    });
    step.then(
      (value) {
        timer.cancel();
        if (result.isCompleted) return;
        moved();
        result.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        timer.cancel();
        if (!result.isCompleted) result.completeError(error, stack);
      },
    );
    return result.future;
  }
}

class _FileStreamChannel {
  _FileStreamChannel(this._stream);

  final RPCFeatureStream _stream;

  static Future<_FileStreamChannel> open(
    Session session,
    String operation, {
    Future<Uint8List> Function(Future<Uint8List> key)? wait,
  }) async => _FileStreamChannel(
    await RPCFeatureStream.open(
      session,
      'com.deskconn.file.stream.$operation',
      input: operation == 'init' || operation == 'write',
      wait: wait,
    ),
  );

  Future<Map<String, dynamic>> _response() async => _parse(await _stream.readEncrypted().timeout(_requestTimeout));

  Map<String, dynamic> _parse(Uint8List bytes) {
    final response = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (response['ok'] != true) {
      throw _RemoteFileError(response['error'] as String? ?? 'Remote file operation failed');
    }
    return response;
  }

  Future<Map<String, dynamic>> request(Map<String, dynamic> request) async {
    await _stream.writeEncrypted(utf8.encode(jsonEncode(request)));
    return _response();
  }

  Stream<Uint8List> readAsStream(String path, String relPath, int offset, int length) async* {
    try {
      await request({'op': 'read', 'path': path, 'rel_path': relPath, 'offset': offset, 'length': length});
      var remaining = length;
      while (remaining > 0) {
        final bytes = await _stream.readEncrypted().timeout(_requestTimeout);
        if (bytes.isEmpty || bytes.length > remaining) throw StateError('Invalid file stream chunk length');
        remaining -= bytes.length;
        yield bytes;
      }
    } finally {
      await close();
    }
  }

  Future<void> readChunk(
    String path,
    String relPath,
    int offset,
    int length,
    void Function(int offset, Uint8List bytes) onPiece,
  ) async {
    await request({'op': 'read', 'path': path, 'rel_path': relPath, 'offset': offset, 'length': length});
    var received = 0;
    while (received < length) {
      final bytes = await _stream.readEncrypted().timeout(_requestTimeout);
      if (bytes.isEmpty || bytes.length > length - received) throw StateError('Invalid file stream chunk length');
      onPiece(offset + received, bytes);
      received += bytes.length;
    }
  }

  /// Has the desktop make the file, at its full size.
  Future<void> create(
    String path,
    String relPath,
    int size,
    int mode,
    Future<T> Function<T>(Future<T> step) wait,
  ) async {
    final request = {
      'op': 'init',
      'path': path,
      'entries': [
        {'rel_path': relPath, 'size': size, 'mode': mode, 'is_dir': false},
      ],
      'source_is_dir': false,
      'target_is_dir_hint': false,
    };
    await wait(_stream.writeEncrypted(utf8.encode(jsonEncode(request))));
    _parse(await wait(_stream.readEncrypted()));
  }

  Future<void> writeChunk(
    String path,
    String relPath,
    int offset,
    Uint8List data,
    Future<T> Function<T>(Future<T> step) wait,
  ) async {
    final request = {
      'op': 'write',
      'path': path,
      'rel_path': relPath,
      'offset': offset,
      'length': data.length,
      'source_is_dir': false,
      'target_is_dir_hint': false,
    };
    await wait(_stream.writeEncrypted(utf8.encode(jsonEncode(request))));
    _parse(await wait(_stream.readEncrypted()));
    for (var offset = 0; offset < data.length; offset += _wireChunkSize) {
      await wait(_stream.writeEncrypted(data.sublist(offset, min(offset + _wireChunkSize, data.length))));
    }
    _parse(await wait(_stream.readEncrypted()));
  }

  Future<void> close() => _stream.close();

  /// Closes it once all it carried is confirmed, so failing to is no matter.
  Future<void> closeQuietly() async {
    try {
      await close().timeout(const Duration(seconds: 5));
    } catch (_) {
      await abort();
    }
  }

  /// Closes it without waiting for the desktop, or for what the connection has yet to send.
  Future<void> abort() async {
    try {
      await _stream.abort();
    } catch (_) {}
  }
}

class FileStreamService {
  FileStreamService(this._session, {this.uploadStallTimeout = _uploadStallTimeout});

  final Session _session;

  /// How long an upload may go with nothing moving before the chunks in flight are sent again.
  final Duration uploadStallTimeout;

  Future<_FileStreamChannel> _openChannel(String operation) => _FileStreamChannel.open(_session, operation);

  Future<FileStreamRangeResult> openRange(String path, int offset, int length) async {
    final fsChannel = await _openChannel('read');
    final relPath = path.split('/').last;
    return FileStreamRangeResult(
      offset: offset,
      length: length,
      chunks: fsChannel.readAsStream(path, relPath, offset, length),
    );
  }

  Future<void> downloadFile(
    String path,
    RandomAccessFile destination, {
    int numWorkers = _defaultParallelWorkers,
    void Function(int received, int total)? onProgress,
    // Asked between chunks: once true, the download stops with TransferCancelled.
    bool Function()? cancelled,
  }) async {
    final listChannel = await _openChannel('list');
    final Map<String, dynamic> listResp;
    try {
      listResp = await listChannel.request({'op': 'list', 'path': path, 'recursive': false});
    } finally {
      await listChannel.close();
    }

    final entries = listResp['entries'] as List<dynamic>?;
    if (entries == null || entries.isEmpty) {
      throw Exception('$path: no such file or directory');
    }
    final entry = entries.first as Map<String, dynamic>;
    final relPath = entry['rel_path'] as String;
    final size = entry['size'] as int;

    if (size == 0) {
      onProgress?.call(0, 0);
      return;
    }

    final offsets = <int>[for (var off = 0; off < size; off += _downloadChunkSize) off];
    var nextIndex = 0;
    var totalReceived = 0;
    Object? workerError;

    Future<void> runWorker() async {
      final worker = await _openChannel('read');
      try {
        while (workerError == null) {
          // Done first: cancelled as the last chunk arrived, the transfer has finished.
          if (nextIndex >= offsets.length) return;
          if (cancelled?.call() ?? false) throw const TransferCancelled();
          final offset = offsets[nextIndex++];
          final length = min(_downloadChunkSize, size - offset);
          await worker.readChunk(path, relPath, offset, length, (pieceOffset, piece) {
            destination.setPositionSync(pieceOffset);
            destination.writeFromSync(piece);
            totalReceived += piece.length;
            onProgress?.call(totalReceived, size);
          });
        }
      } finally {
        await worker.close();
      }
    }

    final workerCount = min(numWorkers, offsets.length);
    await Future.wait(List.generate(workerCount, (_) => runWorker().catchError((Object e) => workerError ??= e)));

    if (workerError != null) throw workerError!;
  }

  /// Creates the folder [name] in [parentDir] with [mode], and the folders leading to it with the
  /// same mode, unless they exist: those are left as they are.
  Future<void> makeDirectory(String parentDir, String name, {required int mode}) async {
    final initChannel = await _openChannel('init');
    try {
      await initChannel.request({
        'op': 'init',
        'path': parentDir,
        'entries': [
          {'rel_path': name, 'size': 0, 'mode': mode, 'is_dir': true},
        ],
        'source_is_dir': true,
        'target_is_dir_hint': true,
      });
    } finally {
      await initChannel.close();
    }
  }

  /// Uploads [localPath] into [remoteDir], as [remoteName] (by default its own name), with [mode]
  /// (by default 0644) if the file is new. [onCreated] is called once the desktop has made the file,
  /// at its full size and empty of any earlier contents: from then on, failing leaves it part written.
  /// It is given false if the desktop was asked to but never answered, so it may have.
  Future<void> uploadFile(
    String localPath,
    String remoteDir, {
    String? remoteName,
    int mode = 420,
    int numWorkers = _defaultParallelWorkers,
    void Function(bool confirmed)? onCreated,
    void Function(int sent, int total)? onProgress,
    // Asked throughout: once true, the upload stops with TransferCancelled, leaving the file on the
    // desktop part written (see FileExplorerController.upload).
    bool Function()? cancelled,
  }) async {
    final file = File(localPath);
    final size = await file.length();
    final fileName = remoteName ?? localPath.split('/').last;
    final remotePath = remoteDir.isEmpty || remoteDir == '/' ? '/$fileName' : '$remoteDir/$fileName';

    Object? workerError;
    final watch = UploadWatch(
      stallTimeout: uploadStallTimeout,
      stopped: () => workerError ?? ((cancelled?.call() ?? false) ? const TransferCancelled() : null),
    );

    Future<_FileStreamChannel> open(String operation, {double patience = 1}) {
      final opening = _FileStreamChannel.open(_session, operation, wait: (key) => watch.wait(key, patience: patience));
      return watch.wait(opening, patience: patience).catchError((Object error) {
        opening.then((late) => late.abort()).ignore();
        throw error;
      });
    }

    final initChannel = await open('init');
    try {
      await initChannel.create(remotePath, fileName, size, mode, watch.wait);
    } on _RemoteFileError {
      unawaited(initChannel.closeQuietly());
      rethrow;
    } catch (_) {
      await initChannel.abort();
      onCreated?.call(false);
      rethrow;
    }
    unawaited(initChannel.closeQuietly());
    onCreated?.call(true);
    if (cancelled?.call() ?? false) throw const TransferCancelled();

    if (size == 0) {
      onProgress?.call(0, 0);
      return;
    }

    var nextOffset = 0;
    var chunkSize = _minUploadChunkSize;
    var totalSent = 0;

    Future<void> runWorker() async {
      _FileStreamChannel? worker;
      final raf = await file.open();

      // What fails is sent again on a new stream, in small pieces: each is written at its offset, so
      // twice does no harm.
      Future<void> send(int offset, Uint8List data) async {
        var done = 0;
        var pieceSize = data.length;
        for (var attempt = 1; done < data.length;) {
          // What was sent before still takes its share of a slow connection, so each try waits longer.
          final patience = 1 + (attempt - 1) / 2;
          try {
            final channel = worker ??= await open('write', patience: patience);
            final piece = Uint8List.sublistView(data, done, min(done + pieceSize, data.length));
            await channel.writeChunk(
              remotePath,
              fileName,
              offset + done,
              piece,
              <T>(step) => watch.wait<T>(step, patience: patience),
            );
            done += piece.length;
            attempt = 1;
            totalSent += piece.length;
            onProgress?.call(totalSent, size);
          } catch (error) {
            await worker?.abort();
            worker = null;
            final stop = watch.stopped();
            if (stop != null) throw stop;
            if (error is _RemoteFileError || attempt++ >= _uploadAttempts) rethrow;
            pieceSize = chunkSize = _minUploadChunkSize;
            await Future<void>.delayed(_uploadRetryDelay);
          }
        }
      }

      try {
        while (workerError == null) {
          // Done first: cancelled as the last chunk arrived, the transfer has finished.
          if (nextOffset >= size) break;
          if (cancelled?.call() ?? false) throw const TransferCancelled();
          final offset = nextOffset;
          final length = min(chunkSize, size - offset);
          nextOffset += length;
          await raf.setPosition(offset);
          final data = await raf.read(length);
          if (data.length != length) throw StateError('The file changed while it was uploaded');
          final took = Stopwatch()..start();
          await send(offset, data);
          if (length == chunkSize && took.elapsed < _fastUploadChunk) {
            chunkSize = min(chunkSize * 2, _maxUploadChunkSize);
          }
        }
        await worker?.closeQuietly();
      } catch (_) {
        await worker?.abort();
        rethrow;
      } finally {
        await raf.close();
      }
    }

    final workerCount = min(numWorkers, (size / _minUploadChunkSize).ceil());
    await Future.wait(List.generate(workerCount, (_) => runWorker().catchError((Object e) => workerError ??= e)));

    if (workerError != null) throw workerError!;
  }
}
