import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import 'package:deskconn_mobile_app/core/background/background_work.dart';
import 'package:deskconn_mobile_app/core/file_explorer/file_explorer_controller.dart';
import 'package:deskconn_mobile_app/core/file_explorer/models.dart';
import 'package:deskconn_mobile_app/core/file_explorer/utils.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_opens.dart';
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/screens/file_explorer_screen.dart';
import 'package:deskconn_mobile_app/screens/manifest_app_screen.dart';
import 'package:deskconn_mobile_app/screens/text_editor_screen.dart';

/// How this app opens a file a desktop's terminal sent it.
enum TerminalOpenKind {
  /// In the app's viewer: an image, video, audio file or PDF.
  preview,

  /// In the text editor, to change and save.
  text,

  /// Saved to Downloads, to install from there: the app may not open Android's installer.
  apk,

  /// Downloaded, then opened with one of the device's own apps.
  other,
}

/// Names of text files that have no extension.
const _textNames = {'makefile', 'dockerfile', 'readme', 'license', 'changelog', 'authors', 'contributing'};

/// How a file called [name] opens, by its extension.
TerminalOpenKind terminalOpenKind(String name) {
  final lower = name.toLowerCase();
  final dot = lower.lastIndexOf('.');
  final ext = dot >= 0 ? lower.substring(dot + 1) : '';
  if (kImageExts.contains(ext) || kVideoExts.contains(ext) || kAudioExts.contains(ext) || ext == 'pdf') {
    return TerminalOpenKind.preview;
  }
  // A dotfile, such as .bashrc or .gitignore, is configuration: text.
  if (kTextExts.contains(ext) || _textNames.contains(lower) || (dot == 0 && ext.isNotEmpty)) {
    return TerminalOpenKind.text;
  }
  if (ext == 'apk') return TerminalOpenKind.apk;
  return TerminalOpenKind.other;
}

/// Where [target], a link at [path], points, as an absolute path.
@visibleForTesting
String resolveLinkTarget(String path, String target) {
  if (target.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(target)) return target;
  final cut = path.lastIndexOf(RegExp(r'[/\\]'));
  return cut < 0 ? target : '${path.substring(0, cut)}${path[cut]}$target';
}

/// Opens [request] over [navigator], done once the user is back from it: a folder in Files, a
/// file in the app's viewer or editor, or in another app once downloaded. Says why when it can't.
Future<void> openFromTerminal(NavigatorState navigator, TerminalOpenRequest request) async {
  final name = request.name;
  final desktop = request.config.desktopName;
  void say(String message) {
    if (!navigator.mounted) return;
    ScaffoldMessenger.maybeOf(navigator.context)?.showSnackBar(SnackBar(content: Text(message)));
  }

  String turnedOff(String app) =>
      '$app is turned off on $desktop, so $name can\'t be opened. Turn it on there with '
      '`desk setup`.';

  final connection = DesktopConnectionManager().get(request.config.realm);
  if (connection == null) return say('Couldn\'t open $name: $desktop isn\'t connected.');
  final controller = connection.explorerController ??= FileExplorerController(
    connection.session,
    request.config.realm,
    webRtcSession: connection.webRtcSession,
  );

  // Unknown on desktops that can't list their apps: opening then says what fails.
  Map<String, bool> apps = const {};
  try {
    apps = (await listDesktopApps(connection.session)).capabilities;
  } catch (_) {}
  if (apps['files'] == false) return say(turnedOff('Files'));

  final FileBrowseResult info;
  try {
    info = await _stat(controller, request.path);
  } catch (e) {
    if (e.toString().contains('no_such_procedure')) return say(turnedOff('Files'));
    return say(fileErrorMessage(e, 'Couldn\'t open $name.'));
  }
  if (!navigator.mounted) return;
  if (info.isSymlink) {
    return say('Couldn\'t open $name: it\'s a link that leads to too many others, or back to itself.');
  }

  if (info.isDir) {
    await navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => FileExplorerScreen(config: request.config, initialPath: info.path),
      ),
    );
    return;
  }

  // Of what a link points to: the viewer, too, goes by its name.
  final target = TerminalOpenRequest(config: request.config, path: info.path).name;
  switch (terminalOpenKind(target)) {
    case TerminalOpenKind.preview:
      final entry = FileEntry(
        name: target,
        path: info.path,
        isDir: false,
        size: info.size,
        mtime: 0,
        mode: 0,
        isSymlink: false,
      );
      await navigator.push(
        PageRouteBuilder<bool>(
          pageBuilder: (_, _, _) => FilePreviewScreen(controller: controller, entry: entry, path: info.path),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
        ),
      );
    case TerminalOpenKind.text:
      if (apps['text-editor'] == false) return say(turnedOff('Text Editor'));
      await navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => TextEditorScreen(controller: controller, path: info.path),
        ),
      );
      controller.invalidate(info.path);
    case TerminalOpenKind.apk:
      final saved = await _download(navigator, controller, request, info);
      if (saved != null) say('$name is in Downloads. Install it from there with the phone\'s Files app.');
    case TerminalOpenKind.other:
      final saved = await _download(navigator, controller, request, info);
      if (saved != null && navigator.mounted) await _openWithDeviceApp(navigator, saved, name, say);
  }
}

/// What [path] is, following links to what they point to.
Future<FileBrowseResult> _stat(FileExplorerController controller, String path) async {
  var info = await controller.stat(path);
  for (var hops = 0; info.isSymlink && hops < 8; hops++) {
    final target = info.linkTarget;
    if (target == null || target.isEmpty) break;
    info = await controller.stat(resolveLinkTarget(info.path, target));
  }
  return info;
}

/// Downloads [info] to the phone's Downloads, showing its progress with a way to cancel. Null if
/// it wasn't downloaded: cancelled, failed (which it says), or already there and opened instead.
Future<SavedDownload?> _download(
  NavigatorState navigator,
  FileExplorerController controller,
  TerminalOpenRequest request,
  FileBrowseResult info,
) async {
  final name = request.name;
  final progress = ValueNotifier<double?>(null);
  final cancelling = ValueNotifier<bool>(false);
  DialogRoute<void>? dialog;
  // Removed by itself, not popped: another route may be on top of it by then.
  void closeDialog() {
    final route = dialog;
    dialog = null;
    if (route != null && route.isActive && navigator.mounted) navigator.removeRoute(route);
  }

  try {
    final saved = await downloadToPhone(
      navigator.context,
      realm: request.config.realm,
      name: name,
      size: info.size,
      fetch: (onProgress) => controller.fetchBytes(
        info.path,
        onProgress: (received, total) {
          onProgress(received, total);
          progress.value = total > 0 ? received / total : null;
        },
        cancelled: () => cancelling.value,
      ),
      onDownloading: () {
        final route = dialog = DialogRoute<void>(
          context: navigator.context,
          barrierDismissible: false,
          builder: (_) => _DownloadDialog(
            name: name,
            progress: progress,
            cancelling: cancelling,
            onCancel: () => cancelling.value = true,
          ),
        );
        unawaited(navigator.push(route));
      },
    );
    // Cancelled as the last of it arrived: saved, but not to be opened.
    return cancelling.value ? null : saved;
  } on TransferCancelled {
    return null;
  } catch (e) {
    closeDialog();
    if (navigator.mounted) {
      ScaffoldMessenger.maybeOf(
        navigator.context,
      )?.showSnackBar(SnackBar(content: Text(fileErrorMessage(e, 'Couldn\'t download $name.'))));
    }
    return null;
  } finally {
    // The notifiers aren't disposed: the dialog may still be closing.
    closeDialog();
  }
}

/// Opens a downloaded file with an app on the phone: "Open with" on Android, the share sheet on
/// iOS (and on Android before 10, which gives no URI to open by).
Future<void> _openWithDeviceApp(
  NavigatorState navigator,
  SavedDownload saved,
  String name,
  void Function(String message) say,
) async {
  final uri = saved.uri;
  if (uri != null) {
    if (!await openDeviceFile(uri, name)) say('No app on this phone can open $name. It\'s in Downloads.');
    return;
  }
  if (!File(saved.path).existsSync()) return say('Saved $name to ${saved.path}.');
  // An iPad shows the share sheet as a popover, which needs somewhere to point.
  final box = navigator.context.findRenderObject() as RenderBox?;
  final origin = box == null || !box.hasSize
      ? null
      : Rect.fromCenter(center: box.size.center(Offset.zero), width: 1, height: 1);
  try {
    await SharePlus.instance.share(ShareParams(files: [XFile(saved.path)], sharePositionOrigin: origin));
  } catch (_) {
    say('No app on this device can open $name. It\'s saved in the app\'s Downloads.');
  }
}

class _DownloadDialog extends StatelessWidget {
  const _DownloadDialog({required this.name, required this.progress, required this.cancelling, required this.onCancel});

  final String name;
  final ValueNotifier<double?> progress;
  final ValueNotifier<bool> cancelling;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        // Back cancels, as the button does.
        if (!didPop) onCancel();
      },
      child: AlertDialog(
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ValueListenableBuilder<double?>(
              valueListenable: progress,
              builder: (_, value, _) => LinearProgressIndicator(value: value),
            ),
            const SizedBox(height: 10),
            ValueListenableBuilder<bool>(
              valueListenable: cancelling,
              builder: (_, cancelling, _) => Text(cancelling ? 'Cancelling…' : 'Downloading to open it on this phone…'),
            ),
          ],
        ),
        actions: [
          ValueListenableBuilder<bool>(
            valueListenable: cancelling,
            builder: (_, cancelling, _) =>
                TextButton(onPressed: cancelling ? null : onCancel, child: const Text('Cancel')),
          ),
        ],
      ),
    );
  }
}

/// Offers what the desktops' terminals asked to open meanwhile: tapping opens the first, and the
/// rest wait on. Hidden while one is open, so that screens don't stack.
class TerminalOpenBanner extends StatelessWidget {
  const TerminalOpenBanner({super.key, required this.opens});

  final TerminalOpens opens;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: opens,
      builder: (context, _) {
        final waiting = opens.waiting;
        if (waiting.isEmpty || opens.isOpening) return const SizedBox.shrink();
        final first = waiting.first;
        final more = waiting.length - 1;
        final scheme = Theme.of(context).colorScheme;
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Material(
                  color: scheme.inverseSurface,
                  elevation: 6,
                  borderRadius: BorderRadius.circular(12),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: opens.openNext,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
                      child: Row(
                        children: [
                          Icon(Icons.open_in_new, color: scheme.onInverseSurface, size: 20),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Tap to open ${first.name}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: scheme.onInverseSurface, fontWeight: FontWeight.w600),
                                ),
                                Text(
                                  more > 0
                                      ? 'From ${first.config.desktopName}, and $more more'
                                      : 'From ${first.config.desktopName}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: scheme.onInverseSurface.withValues(alpha: 0.8), fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                          // No tooltip: above the navigator, there's no overlay to show one in.
                          IconButton(
                            icon: Icon(Icons.close, color: scheme.onInverseSurface, semanticLabel: 'Dismiss'),
                            onPressed: opens.dismiss,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
