import 'dart:async';

import 'package:flutter/foundation.dart';

import '../background/background_work.dart';
import '../errors/deskconn_error_mapper.dart';
import '../file_explorer/file_explorer_controller.dart';
import '../file_explorer/models.dart';
import '../wamp/desktop_connection_manager.dart';

/// Where attachments go on the desktop, from its user's home: out of their projects, where they
/// could be committed by accident.
const attachmentsParent = '.cache/deskconn';
const attachmentsFolder = 'attachments';

/// Attachments older than this are deleted as others are uploaded.
const attachmentsKept = Duration(days: 7);

/// The folder is the user's own (0700), and so is each file (0600).
const _folderMode = 448;
const _fileMode = 384;

/// A file on this device to attach.
typedef AttachmentFile = ({String path, String name, int size});

/// The name a file called [name] is uploaded as: [now] first, so that names don't clash, then
/// [name] with anything but letters, digits, dots, dashes and underscores made an underscore, so
/// that its path needs no quoting.
String attachmentName(String name, DateTime now) {
  String two(int n) => n.toString().padLeft(2, '0');
  final stamp = '${now.year}${two(now.month)}${two(now.day)}-${two(now.hour)}${two(now.minute)}${two(now.second)}';
  var safe = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_').replaceAll(RegExp(r'^[._]+'), '');
  if (safe.length > 80) {
    final dot = safe.lastIndexOf('.');
    final ext = dot > 0 && safe.length - dot <= 10 ? safe.substring(dot) : '';
    safe = safe.substring(0, 80 - ext.length) + ext;
  }
  return '$stamp-${safe.isEmpty ? 'file' : safe}';
}

/// The paths to paste: each in [dir] (the desktop's, which may be Windows), separated and followed
/// by a space. Quoted only if the folder has more than letters, digits and `._-~:/\` in it (the
/// names have none): single quotes for a shell, double on Windows.
String attachmentPaste(String dir, List<String> names) {
  final windows = dir.contains(r'\') && !dir.contains('/');
  final separator = windows ? r'\' : '/';
  final plain = RegExp(r'^[A-Za-z0-9._\-~:/\\]*$');
  String quoted(String path) {
    if (plain.hasMatch(path)) return path;
    return windows ? '"$path"' : "'${path.replaceAll("'", r"'\''")}'";
  }

  return '${[for (final name in names) quoted(dir.endsWith(separator) ? '$dir$name' : '$dir$separator$name')].join(' ')} ';
}

/// Why attaching to a terminal on [desktop] failed, for the strip with Retry.
String attachmentErrorMessage(Object error, String desktop) {
  if (error is UploadFailed) return '${attachmentErrorMessage(error.cause, desktop)} ${error.note}';
  if (error is UploadNameIsFolder) return '$error';
  final raw = error.toString().toLowerCase();
  if (raw.contains('no_such_procedure') || raw.contains('disabled')) {
    return 'Files is turned off on $desktop. Turn it on there with `desk setup`.';
  }
  if (raw.contains('no space left')) return '$desktop is out of disk space.';
  if (raw.contains('permission denied')) return 'Permission denied on $desktop.';
  if (raw.contains('not connected')) return '$desktop isn\'t connected.';
  return DeskconnErrorMapper.messageFor(error, fallback: 'Couldn\'t upload.');
}

/// What uploads attachments to a desktop.
abstract class AttachmentUploader {
  /// Makes the attachments folder and returns its absolute path, with what's in it.
  Future<FileBrowseResult> prepare();

  Future<void> upload(
    AttachmentFile file,
    String dir,
    String name, {
    required void Function(int sent, int total) onProgress,
    required bool Function() cancelled,
  });

  Future<void> delete(String path);
}

/// The attachments being sent: their files, how far along, and whether it failed.
@immutable
class AttachmentBatch {
  const AttachmentBatch({required this.files, this.uploaded = 0, this.sent = 0, this.error, this.cancelling = false});

  final List<AttachmentFile> files;

  /// How many files are up, and the bytes of the next one sent.
  final int uploaded;
  final int sent;

  /// Why it failed, to say with Retry.
  final String? error;
  final bool cancelling;

  int get total => files.fold(0, (sum, f) => sum + f.size);

  /// Done so far, from 0 to 1; null while unknown.
  double? get progress {
    final total = this.total;
    if (total <= 0) return null;
    final done = files.take(uploaded).fold(0, (sum, f) => sum + f.size) + sent;
    return (done / total).clamp(0.0, 1.0);
  }

  AttachmentBatch copyWith({int? uploaded, int? sent, String? error, bool clearError = false, bool? cancelling}) =>
      AttachmentBatch(
        files: files,
        uploaded: uploaded ?? this.uploaded,
        sent: sent ?? this.sent,
        error: clearError ? null : error ?? this.error,
        cancelling: cancelling ?? this.cancelling,
      );
}

/// A terminal's attachments: uploads files to the desktop, and pastes their paths into that
/// terminal once all are up, never pressing Enter. One batch at a time.
class TerminalAttachments extends ChangeNotifier {
  TerminalAttachments({
    required this.uploader,
    required this.paste,
    required this.describeError,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final AttachmentUploader uploader;

  /// Pastes into the terminal the upload was started from.
  final void Function(String text) paste;

  /// Says why an upload failed.
  final String Function(Object error) describeError;
  final DateTime Function() _now;

  AttachmentBatch? _batch;
  List<String> _names = const [];
  String? _dir;
  bool _running = false;

  /// What's being sent, or failed: null when nothing is.
  AttachmentBatch? get batch => _batch;

  bool get busy => _batch != null;

  /// Uploads [files], then pastes their paths. Ignored while another batch is sent or failed.
  Future<void> send(List<AttachmentFile> files) async {
    if (files.isEmpty || _batch != null) return;
    final now = _now();
    final names = <String>[];
    for (final file in files) {
      var name = attachmentName(file.name, now);
      // Two of the same name in one batch: the second gets a number.
      for (var n = 2; names.contains(name); n++) {
        name = attachmentName('$n-${file.name}', now);
      }
      names.add(name);
    }
    _names = names;
    _dir = null;
    _set(AttachmentBatch(files: List.unmodifiable(files)));
    await _run();
  }

  /// Tries a failed batch again, from the file it failed on.
  Future<void> retry() async {
    final batch = _batch;
    if (batch == null || batch.error == null || _running) return;
    _set(batch.copyWith(clearError: true, sent: 0));
    await _run();
  }

  /// Stops the upload under way, or drops a failed batch. Nothing is pasted.
  void cancel() {
    final batch = _batch;
    if (batch == null) return;
    if (!_running) {
      _set(null);
      return;
    }
    if (!batch.cancelling) _set(batch.copyWith(cancelling: true));
  }

  Future<void> _run() async {
    _running = true;
    try {
      var dir = _dir;
      if (dir == null) {
        final folder = await uploader.prepare();
        dir = _dir = folder.path;
        // A batch of the same name sent in the same second would overwrite it.
        final taken = {for (final entry in folder.entries) entry.name};
        final batch = _batch!;
        _names = [
          for (var i = 0; i < _names.length; i++)
            if (taken.contains(_names[i])) _unique(batch.files[i].name, taken, _names) else _names[i],
        ];
        unawaited(_cleanUp(folder));
      }
      while (true) {
        final batch = _batch!;
        if (batch.uploaded >= batch.files.length) break;
        await uploader.upload(
          batch.files[batch.uploaded],
          dir,
          _names[batch.uploaded],
          onProgress: (sent, _) => _set(_batch?.copyWith(sent: sent)),
          cancelled: () => _batch?.cancelling ?? true,
        );
        if (_batch!.cancelling) throw const TransferCancelled();
        _set(_batch!.copyWith(uploaded: batch.uploaded + 1, sent: 0));
      }
      _set(null);
      paste(attachmentPaste(dir, _names));
    } on TransferCancelled {
      _set(null);
    } catch (e) {
      final batch = _batch;
      if (batch != null) _set(batch.cancelling ? null : batch.copyWith(error: describeError(e), sent: 0));
    } finally {
      _running = false;
    }
  }

  String _unique(String name, Set<String> taken, List<String> names) {
    final now = _now();
    for (var n = 2; ; n++) {
      final candidate = attachmentName('$n-$name', now);
      if (!taken.contains(candidate) && !names.contains(candidate)) return candidate;
    }
  }

  /// Deletes what was attached more than [attachmentsKept] ago. What it can't is left for later.
  Future<void> _cleanUp(FileBrowseResult folder) async {
    final before = _now().subtract(attachmentsKept).millisecondsSinceEpoch ~/ 1000;
    for (final entry in folder.entries) {
      if (entry.isDir || entry.mtime <= 0 || entry.mtime >= before) continue;
      try {
        await uploader.delete(entry.path.isNotEmpty ? entry.path : '${folder.path}/${entry.name}');
      } catch (_) {}
    }
  }

  void _set(AttachmentBatch? batch) {
    _batch = batch;
    notifyListeners();
  }
}

/// Uploads attachments to the desktop at [realm], over its connection.
class DesktopAttachmentUploader implements AttachmentUploader {
  DesktopAttachmentUploader(this.realm);

  final String realm;

  FileExplorerController _controller() {
    final connection = DesktopConnectionManager().get(realm);
    if (connection == null) throw StateError('The machine is not connected.');
    return connection.explorerController ??= FileExplorerController(
      connection.session,
      realm,
      webRtcSession: connection.webRtcSession,
    );
  }

  @override
  Future<FileBrowseResult> prepare() async {
    final controller = _controller();
    await controller.makeDirectory(attachmentsParent, attachmentsFolder, mode: _folderMode);
    return controller.browse('$attachmentsParent/$attachmentsFolder');
  }

  @override
  Future<void> upload(
    AttachmentFile file,
    String dir,
    String name, {
    required void Function(int sent, int total) onProgress,
    required bool Function() cancelled,
  }) => _controller().upload(file.path, dir, name: name, mode: _fileMode, onProgress: onProgress, cancelled: cancelled);

  @override
  Future<void> delete(String path) => _controller().delete(path);
}
