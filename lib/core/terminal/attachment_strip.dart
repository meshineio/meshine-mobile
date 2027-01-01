import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'package:deskconn_mobile_app/core/file_explorer/utils.dart';
import 'package:deskconn_mobile_app/theme/terminal_colors.dart';
import 'package:deskconn_mobile_app/theme/type_scale.dart';

import 'terminal_attachments.dart';

/// Where to pick attachments from.
enum AttachmentSource { photos, files }

/// Asks where to attach from, then lets the user pick there. Empty if they picked nothing.
Future<List<AttachmentFile>> pickAttachments(BuildContext context, {required String desktopName}) async {
  final source = await showModalBottomSheet<AttachmentSource>(
    context: context,
    backgroundColor: DeskconnTerminal.bar,
    useSafeArea: true,
    builder: (context) => AttachSheet(desktopName: desktopName),
  );
  if (source == null) return const [];
  final picked = await FilePicker.pickFiles(type: source == AttachmentSource.photos ? FileType.image : FileType.any);
  return [
    for (final file in picked)
      if (file.path case final path?) (path: path, name: file.name, size: await File(path).length()),
  ];
}

class AttachSheet extends StatelessWidget {
  const AttachSheet({super.key, required this.desktopName});

  final String desktopName;

  @override
  Widget build(BuildContext context) {
    Widget option(AttachmentSource source, IconData icon, String label) => ListTile(
      leading: Icon(icon, color: DeskconnTerminal.foreground),
      title: Text(label, style: DeskconnText.body.copyWith(color: DeskconnTerminal.foreground)),
      onTap: () => Navigator.of(context).pop(source),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text(
            'Send to $desktopName',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DeskconnText.subtitle.copyWith(color: DeskconnTerminal.foreground),
          ),
        ),
        option(AttachmentSource.photos, Icons.image_outlined, 'Photos'),
        option(AttachmentSource.files, Icons.description_outlined, 'Files'),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// A slim strip above the keys while attachments upload, with the user still typing: their
/// progress and a way to cancel, or why they failed and Retry. Nothing while none are sent.
class AttachmentStrip extends StatelessWidget {
  const AttachmentStrip({super.key, required this.attachments});

  final TerminalAttachments attachments;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: attachments,
      builder: (context, _) {
        final batch = attachments.batch;
        if (batch == null) return const SizedBox.shrink();
        final files = batch.files;
        final image = files.every((f) => kImageExts.contains(_ext(f.name)));
        final name = files.length == 1 ? files.single.name : '${files.length} files';
        final progress = batch.progress;
        final error = batch.error;
        final muted = DeskconnText.caption.copyWith(color: DeskconnTerminal.foregroundMuted);

        return Container(
          color: DeskconnTerminal.bar,
          padding: const EdgeInsets.fromLTRB(12, 4, 0, 4),
          child: Row(
            children: [
              Icon(
                image ? Icons.image_outlined : Icons.description_outlined,
                size: 18,
                color: DeskconnTerminal.foregroundSoft,
              ),
              const SizedBox(width: 8),
              Flexible(
                flex: 2,
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DeskconnText.caption.copyWith(color: DeskconnTerminal.foreground),
                ),
              ),
              const SizedBox(width: 10),
              if (error != null) ...[
                Expanded(
                  flex: 3,
                  child: Text(
                    error,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: DeskconnText.caption.copyWith(color: DeskconnTerminal.error),
                  ),
                ),
                TextButton(onPressed: attachments.retry, child: const Text('Retry')),
              ] else ...[
                Expanded(
                  flex: 3,
                  child: LinearProgressIndicator(
                    value: batch.cancelling ? null : progress,
                    minHeight: 4,
                    color: DeskconnTerminal.accent,
                    backgroundColor: DeskconnTerminal.border,
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 72,
                  child: Text(
                    batch.cancelling
                        ? 'Cancelling'
                        : progress == null
                        ? 'Preparing'
                        : '${(progress * 100).toStringAsFixed(0)}%',
                    textAlign: TextAlign.end,
                    style: muted,
                  ),
                ),
              ],
              IconButton(
                tooltip: error != null ? 'Dismiss' : 'Cancel upload',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close, size: 18, color: DeskconnTerminal.foregroundSoft),
                onPressed: batch.cancelling ? null : attachments.cancel,
              ),
            ],
          ),
        );
      },
    );
  }
}

String _ext(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}
