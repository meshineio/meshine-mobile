import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:deskconn_mobile_app/core/file_explorer/utils.dart';
import 'package:deskconn_mobile_app/theme/type_scale.dart';

/// A dialog showing a transfer's progress, with Cancel. The transfer asks [cancelled] between
/// chunks and stops with TransferCancelled once it's set.
class TransferDialog {
  TransferDialog(this._navigator, {required this.title, required this.action});

  final NavigatorState _navigator;

  /// What is transferred: the file's name.
  final String title;

  /// What is done with it, such as "Uploading", shown until progress is known.
  final String action;

  final ValueNotifier<({int done, int total})?> _progress = ValueNotifier(null);
  final ValueNotifier<bool> _cancelling = ValueNotifier(false);
  DialogRoute<void>? _route;

  /// The user cancelled.
  bool get cancelled => _cancelling.value;

  void show() {
    if (_route != null) return;
    final route = _route = DialogRoute<void>(
      context: _navigator.context,
      barrierDismissible: false,
      builder: (_) => TransferDialogView(
        title: title,
        action: action,
        progress: _progress,
        cancelling: _cancelling,
        onCancel: cancel,
      ),
    );
    unawaited(_navigator.push(route));
  }

  void update(int done, int total) => _progress.value = (done: done, total: total);

  void cancel() => _cancelling.value = true;

  /// Closes the dialog: removed by itself, not popped, as another route may be on top of it.
  /// Its notifiers aren't disposed, as it may still be animating out.
  void close() {
    final route = _route;
    _route = null;
    if (route != null && route.isActive && _navigator.mounted) _navigator.removeRoute(route);
  }
}

class TransferDialogView extends StatelessWidget {
  const TransferDialogView({
    super.key,
    required this.title,
    required this.action,
    required this.progress,
    required this.cancelling,
    required this.onCancel,
  });

  final String title;
  final String action;
  final ValueNotifier<({int done, int total})?> progress;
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
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: DeskconnText.subtitle),
        content: ListenableBuilder(
          listenable: Listenable.merge([progress, cancelling]),
          builder: (context, _) {
            final p = progress.value;
            final fraction = p == null || p.total <= 0 ? null : (p.done / p.total).clamp(0.0, 1.0);
            final status = cancelling.value
                ? 'Cancelling…'
                : fraction == null
                ? '$action…'
                : '${formatSize(p!.done)} / ${formatSize(p.total)}  (${(fraction * 100).toStringAsFixed(0)}%)';
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(value: fraction),
                const SizedBox(height: 10),
                Text(status, style: DeskconnText.label),
              ],
            );
          },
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
