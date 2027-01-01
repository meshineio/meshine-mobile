import 'package:deskconn_mobile_app/core/background/background_work.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart';
import 'package:deskconn_mobile_app/core/wamp/core_webrtc.dart' as web_rtc;
import 'package:deskconn_mobile_app/core/constants.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_encryption.dart';
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/session_encryption.dart';
import 'package:deskconn_mobile_app/core/wamp/file_stream_service.dart';

import 'models.dart';
import 'share_links.dart';

/// Whether [error] is a desktop saying a path isn't there, Windows ones included.
bool isMissingPathError(Object error) {
  final text = error.toString().toLowerCase();
  return text.contains('no such file') ||
      text.contains('cannot find the file') ||
      text.contains('cannot find the path');
}

/// What an upload's destination is before it starts.
enum _UploadTarget { none, file, folder, unknown }

// What a stopped upload already sent may still be on its way ahead of the delete.
const Duration _cleanUpTimeout = Duration(seconds: 30);

class FileExplorerController {
  final Session session;
  final String realm;
  final web_rtc.WebRTCSession? webRtcSession;
  Encryption? _encryption;
  FileStreamService? _fileStream;

  static final Map<String, Uint8List> _thumbnailCache = {};
  static final Map<String, Future<Uint8List>> _thumbnailFutures = {};
  static final Map<String, Uint8List> _readCache = {};
  static final Map<String, Future<Uint8List>> _readFutures = {};

  static int _activeDownloads = 0;
  static const int _maxConcurrentDownloads = 4;
  static final List<Completer<void>> _downloadWaiters = [];

  FileExplorerController(this.session, this.realm, {this.webRtcSession});

  FileStreamService get _fs {
    return _fileStream ??= FileStreamService(session);
  }

  bool get isKeyExchanged => _encryption != null;

  Future<void> ensureKeyExchanged() async {
    _encryption = await SessionEncryption.deskconnd(session).keys();
  }

  Future<T> _withKeys<T>(Future<T> Function(Encryption encryption) run) async {
    final crypto = SessionEncryption.deskconnd(session);
    for (var attempt = 0; ; attempt++) {
      final encryption = _encryption = await crypto.keys();
      try {
        return await run(encryption);
      } catch (e) {
        if (attempt == 0 && isKeysRejectedError(e)) {
          crypto.invalidate(encryption);
          continue;
        }
        rethrow;
      }
    }
  }

  Future<FileBrowseResult> browse(String path, {String? cursor, int? limit}) async {
    final payload = <String, dynamic>{
      'path': path,
      if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      if (limit != null && limit > 0) 'limit': limit,
    };
    return _withKeys((encryption) async {
      final encryptedPayload = encryption.encrypt(utf8.encode(jsonEncode(payload)));
      final res = await session
          .call(DeskconnProcedures.deskconndFileBrowse, args: [encryptedPayload])
          .timeout(DeskconnConfig.callTimeout);
      if (res.args.isEmpty) throw Exception('Browse failed: empty response');
      final decrypted = encryption.decrypt(_coerceBytes(res.args[0]));
      return FileBrowseResult.fromJson(jsonDecode(utf8.decode(decrypted)) as Map<String, dynamic>);
    });
  }

  /// What [path] is, a folder, file or link, without listing a folder's entries.
  Future<FileBrowseResult> stat(String path) => browse(path, limit: 1);

  /// media-app serves the index with its own keys, not deskconnd's.
  Future<FileBrowseResult> index(String category) async {
    final result = await SessionEncryption.media(session).call(
      DeskconnProcedures.deskconndIndexQuery,
      arg: {
        'categories': [category],
      },
    );
    return FileBrowseResult.fromJson(result as Map<String, dynamic>);
  }

  Future<Uint8List> read(String path) async {
    final cacheKey = '$realm:$path';
    if (_readCache.containsKey(cacheKey)) {
      return _readCache[cacheKey]!;
    }
    if (_readFutures.containsKey(cacheKey)) {
      return _readFutures[cacheKey]!;
    }

    final future = _runReadDownload(cacheKey, path);
    _readFutures[cacheKey] = future;
    return future;
  }

  Future<Uint8List> _runReadDownload(String cacheKey, String path) async {
    try {
      final data = await _download(path, false);
      _readCache[cacheKey] = data;
      return data;
    } finally {
      _readFutures.remove(cacheKey);
    }
  }

  Future<Uint8List> thumbnail(String path) async {
    final cacheKey = '$realm:$path';
    if (_thumbnailCache.containsKey(cacheKey)) {
      return _thumbnailCache[cacheKey]!;
    }
    if (_thumbnailFutures.containsKey(cacheKey)) {
      return _thumbnailFutures[cacheKey]!;
    }

    final future = _runThumbnailDownload(cacheKey, path);
    _thumbnailFutures[cacheKey] = future;
    return future;
  }

  Future<Uint8List> _runThumbnailDownload(String cacheKey, String path) async {
    try {
      final data = await _download(path, true);
      _thumbnailCache[cacheKey] = data;
      return data;
    } finally {
      _thumbnailFutures.remove(cacheKey);
    }
  }

  Future<Uint8List> _download(String path, bool isThumbnail) async {
    await _acquireSlot();
    try {
      return await _executeDownload(path, isThumbnail);
    } finally {
      _releaseSlot();
    }
  }

  Future<void> _acquireSlot() async {
    if (_activeDownloads < _maxConcurrentDownloads) {
      _activeDownloads++;
      return;
    }
    final waiter = Completer<void>();
    _downloadWaiters.add(waiter);
    await waiter.future;
  }

  void _releaseSlot() {
    if (_downloadWaiters.isNotEmpty) {
      _downloadWaiters.removeAt(0).complete();
    } else {
      _activeDownloads--;
    }
  }

  /// Fetches [path] without counting it as background work, for a caller that tracks the
  /// download itself (see downloadToPhone).
  Future<Uint8List> fetchBytes(
    String path, {
    void Function(int received, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final tempFile = File('${(await getTemporaryDirectory()).path}/.dl_${DateTime.now().microsecondsSinceEpoch}');
    final raf = await tempFile.open(mode: FileMode.write);
    try {
      try {
        await _fs.downloadFile(
          path,
          raf,
          onProgress: (received, total) {
            if (total > 0) onProgress?.call(received, total);
          },
          cancelled: cancelled,
        );
      } finally {
        await raf.close();
      }
      return await tempFile.readAsBytes();
    } finally {
      // Also when the download failed or was cancelled part way.
      unawaited(tempFile.delete().catchError((Object _) => tempFile));
    }
  }

  Future<Uint8List> _executeDownload(String path, bool isThumbnail) async {
    final fs = _fs;

    final tempFile = File('${(await getTemporaryDirectory()).path}/.rd_${DateTime.now().microsecondsSinceEpoch}');
    final raf = await tempFile.open(mode: FileMode.write);
    try {
      if (isThumbnail) {
        await fs.downloadFile(path, raf);
      } else {
        // Opening a file keeps the desktop connected even if the user leaves the app meanwhile.
        final work = BackgroundWorkItem(
          id: 'download:${tempFile.path}',
          realm: realm,
          kind: BackgroundWorkKind.download,
          file: path.split('/').last,
        );
        await BackgroundWork.instance.track(
          work,
          () => fs.downloadFile(
            path,
            raf,
            onProgress: (received, total) {
              if (total > 0) BackgroundWork.instance.update(work.id, done: received, total: total);
            },
          ),
        );
      }
    } finally {
      await raf.close();
    }
    try {
      return await tempFile.readAsBytes();
    } finally {
      unawaited(tempFile.delete());
    }
  }

  /// Uploads a file into [remoteDir]. Once [cancelled] is set it stops, with TransferCancelled,
  /// and deletes what it wrote: the desktop creates the file at its full size before any of it
  /// arrives. The user disconnecting the desktop cancels it too, unless [stopOnDisconnect] is false.
  Future<void> upload(
    String localFilePath,
    String remoteDir, {
    String? name,
    int? mode,
    void Function(int sent, int total)? onProgress,
    bool Function()? cancelled,
    bool stopOnDisconnect = true,
  }) async {
    bool disconnected() => stopOnDisconnect && DesktopConnectionManager().isDisconnectedByUser(realm);
    // Before it starts, which empties a file of the same name.
    if (disconnected()) throw const MachineDisconnected();
    final done = Completer<void>();
    final running = _uploads.putIfAbsent(realm, () => {})..add(done.future);
    try {
      await _upload(
        localFilePath,
        remoteDir,
        name: name,
        mode: mode,
        onProgress: onProgress,
        cancelled: () => (cancelled?.call() ?? false) || disconnected(),
        deleteIfFailed: stopOnDisconnect,
      );
    } catch (error) {
      if (disconnected() && error is! TransferCancelled) {
        throw TransferCancelled(note: error is UploadFailed ? error.note : null);
      }
      rethrow;
    } finally {
      running.remove(done.future);
      done.complete();
    }
  }

  static final Map<String, Set<Future<void>>> _uploads = {};

  /// Completes once the uploads to [realm] have ended and cleaned up.
  static Future<void> uploadsEnded(String realm) => Future.wait([...?_uploads[realm]]);

  Future<_UploadTarget> _uploadTarget(String path) async {
    try {
      final found = await stat(path);
      if (found.isSymlink) return _UploadTarget.unknown;
      return found.isDir ? _UploadTarget.folder : _UploadTarget.file;
    } catch (e) {
      return isMissingPathError(e) ? _UploadTarget.none : _UploadTarget.unknown;
    }
  }

  Future<void> _upload(
    String localFilePath,
    String remoteDir, {
    String? name,
    int? mode,
    void Function(int sent, int total)? onProgress,
    bool Function()? cancelled,
    required bool deleteIfFailed,
  }) async {
    final fs = _fs;
    final file = File(localFilePath);
    if (!await file.exists()) throw Exception('File not found: $localFilePath');

    final fileName = name ?? localFilePath.split('/').last;
    final remoteFilePath = remoteDir.isEmpty || remoteDir == '/' ? '/$fileName' : '$remoteDir/$fileName';

    final work = BackgroundWorkItem(
      id: 'upload:${identityHashCode(file)}',
      realm: realm,
      kind: BackgroundWorkKind.upload,
      file: fileName,
      notifyWhenDone: true,
    );
    var existing = _UploadTarget.unknown;
    bool? created;

    /// Deletes what a stopped upload wrote, and returns what to tell the user about it, if anything.
    /// Deleting is by name, and takes a folder with all that's in it: only what's known to be the file.
    Future<String?> cleanUp() async {
      final confirmed = created;
      if (confirmed == null) return null;
      final before = existing;
      // The desktop has made the file, so a file there now is it.
      if (confirmed && before == _UploadTarget.unknown) existing = await _uploadTarget(remoteFilePath);
      final ours = existing == _UploadTarget.none || (existing == _UploadTarget.file && confirmed);
      if (!ours) return UploadFailed.partLeft;
      try {
        await delete(remoteFilePath, timeout: _cleanUpTimeout);
      } catch (e) {
        // Not there yet, if the desktop hasn't answered: it may still make it.
        if (!confirmed || !isMissingPathError(e)) return UploadFailed.partLeft;
      }
      return before == _UploadTarget.file ? UploadFailed.replacedFileGone : null;
    }

    // An upload keeps the desktop connected even if the user leaves the app meanwhile, from before it
    // first asks the desktop anything until it has cleaned up.
    try {
      await BackgroundWork.instance.track(work, () async {
        if (deleteIfFailed) {
          existing = await UploadWatch(
            stallTimeout: DeskconnConfig.callTimeout,
            stopped: () => (cancelled?.call() ?? false) ? const TransferCancelled() : null,
          ).wait(_uploadTarget(remoteFilePath));
          if (existing == _UploadTarget.folder) throw UploadNameIsFolder(fileName);
        }
        try {
          await fs.uploadFile(
            localFilePath,
            remoteDir,
            remoteName: name,
            mode: mode ?? 420,
            onCreated: (confirmed) => created = confirmed,
            onProgress: (sent, total) {
              if (total > 0) BackgroundWork.instance.update(work.id, done: sent, total: total);
              onProgress?.call(sent, total);
            },
            cancelled: cancelled,
          );
        } on TransferCancelled {
          throw TransferCancelled(note: await cleanUp());
        } catch (error) {
          final note = deleteIfFailed ? await cleanUp() : null;
          if (note == null) rethrow;
          throw UploadFailed(error, note);
        }
      });
    } finally {
      _invalidateCache(remoteFilePath);
    }
  }

  /// Creates the folder [name] in [parentDir] with [mode], unless it exists.
  Future<void> makeDirectory(String parentDir, String name, {required int mode}) =>
      _fs.makeDirectory(parentDir, name, mode: mode);

  Future<void> rename(String oldPath, String newPath) async {
    await _callEncrypted(DeskconnProcedures.deskconndFileRename, {'old_path': oldPath, 'new_path': newPath});
    _invalidateCache(oldPath);
    _invalidateCache(newPath);
  }

  Future<void> delete(String path, {Duration timeout = DeskconnConfig.callTimeout}) async {
    await _callEncrypted(DeskconnProcedures.deskconndFileDelete, {'path': path}, timeout: timeout);
    _invalidateCache(path);
  }

  void invalidate(String path) => _invalidateCache(path);

  void _invalidateCache(String path) {
    final cacheKey = '$realm:$path';
    _readCache.remove(cacheKey);
    _thumbnailCache.remove(cacheKey);
  }

  Future<void> copy(String srcPath, String destPath) async =>
      _callEncrypted(DeskconnProcedures.deskconndFileCopy, {'src': srcPath, 'dst': destPath});

  /// Has the desktop serve [add] (a share's id, path, end and, for a public link, its
  /// key) and returns what it serves.
  Future<SharedContent> shareAdd(Map<String, dynamic> add) => _withKeys((encryption) async {
    final res = await session
        .call(shareAddProcedure, args: [encryption.encrypt(utf8.encode(jsonEncode(add)))])
        .timeout(DeskconnConfig.callTimeout);
    if (res.args.isEmpty) throw Exception('Share failed: empty response');
    final answer = jsonDecode(utf8.decode(encryption.decrypt(_coerceBytes(res.args[0])))) as Map<String, dynamic>;
    return SharedContent(
      contentType: answer['content_type']?.toString() ?? 'file',
      name: answer['name']?.toString() ?? '',
      size: (answer['size'] as num?)?.toInt() ?? 0,
    );
  });

  /// Has the desktop stop serving the share [id].
  Future<void> shareRemove(String id) async {
    await session.call(shareRemoveProcedure, args: [id]).timeout(DeskconnConfig.callTimeout);
  }

  Future<void> _callEncrypted(
    String procedure,
    Map<String, dynamic> payload, {
    Duration timeout = DeskconnConfig.callTimeout,
  }) => _withKeys((encryption) async {
    final encrypted = encryption.encrypt(utf8.encode(jsonEncode(payload)));
    await session.call(procedure, args: [encrypted]).timeout(timeout);
  });

  Uint8List _coerceBytes(dynamic raw) {
    if (raw is Uint8List) return raw;
    if (raw is List<int>) return Uint8List.fromList(raw);
    if (raw is String) return Uint8List.fromList(base64.decode(raw));
    throw FormatException('Unsupported payload type: ${raw.runtimeType}');
  }
}
