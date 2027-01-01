import 'dart:async';

import 'package:deskconn_mobile_app/core/wamp/cloud_protocol.dart';
import 'package:deskconn_mobile_app/theme/spacing.dart';
import 'package:deskconn_mobile_app/theme/type_scale.dart';
import 'package:material_ui/material_ui.dart';

class LaunchStatus extends StatefulWidget {
  const LaunchStatus({
    super.key,
    required this.failed,
    required this.protocol,
    required this.onRetry,
    required this.onUseAutomatic,
    required this.onSignIn,
    this.slow = false,
  });

  static const slowAfter = Duration(seconds: 5);

  final bool failed;
  final CloudProtocol protocol;
  final VoidCallback onRetry;
  final VoidCallback onUseAutomatic;
  final VoidCallback onSignIn;
  final bool slow;

  @override
  State<LaunchStatus> createState() => _LaunchStatusState();
}

class _LaunchStatusState extends State<LaunchStatus> {
  Timer? _slowTimer;
  bool _slow = false;

  @override
  void initState() {
    super.initState();
    if (widget.slow) {
      _slow = true;
    } else {
      _startTimer();
    }
  }

  @override
  void didUpdateWidget(LaunchStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.failed && !widget.failed) _startTimer();
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    super.dispose();
  }

  void _startTimer() {
    _slowTimer?.cancel();
    _slow = false;
    _slowTimer = Timer(LaunchStatus.slowAfter, () => setState(() => _slow = true));
  }

  void _restart(VoidCallback action) {
    setState(_startTimer);
    action();
  }

  @override
  Widget build(BuildContext context) {
    final failed = widget.failed;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: DeskconnSpacing.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!failed) const SizedBox(height: 24, width: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
          if (failed || _slow) ...[
            if (!failed) const SizedBox(height: DeskconnSpacing.md),
            Text(
              failed
                  ? 'Could not connect to Deskconn. You are still signed in on this device.'
                  : 'Still connecting. Your network may be slow.',
              textAlign: TextAlign.center,
              style: DeskconnText.body,
            ),
            const SizedBox(height: DeskconnSpacing.md),
            FilledButton(onPressed: () => _restart(widget.onRetry), child: const Text('Try again')),
            if (widget.protocol != CloudProtocol.automatic)
              TextButton(
                onPressed: () => _restart(widget.onUseAutomatic),
                child: Text('Using ${widget.protocol.label} only. Switch to Automatic'),
              ),
            if (failed) TextButton(onPressed: widget.onSignIn, child: const Text('Sign in another way')),
          ],
        ],
      ),
    );
  }
}
