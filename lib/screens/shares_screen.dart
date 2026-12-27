import 'package:deskconn_mobile_app/core/file_explorer/share_links.dart';
import 'package:deskconn_mobile_app/core/file_explorer/utils.dart' show formatSize;
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/theme/spacing.dart';
import 'package:deskconn_mobile_app/widgets/app_card.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// The account's shares, with a way to stop each one, as in the website's Settings → Shares.
class SharesScreen extends StatefulWidget {
  const SharesScreen({super.key});

  @override
  State<SharesScreen> createState() => _SharesScreenState();
}

class _SharesScreenState extends State<SharesScreen> {
  List<ShareRecord>? _shares;
  String? _error;
  final Set<String> _stopping = {};

  /// Counts loads, so an older one that answers last can't overwrite a newer list.
  int _loads = 0;

  CloudCall get _cloudCall {
    final session = context.read<SessionProvider>();
    return (procedure, args, kwargs) => session.cloudCall(procedure, args: args, kwargs: kwargs);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    final load = ++_loads;
    setState(() => _error = null);
    String? error;
    List<ShareRecord>? shares;
    try {
      shares = await listShares(_cloudCall);
    } on ShareServiceError catch (e) {
      error = e.message;
    } catch (_) {
      error = 'Could not load your shares. Check your connection and try again.';
    }
    if (!mounted || load != _loads) return;
    setState(() {
      if (shares != null) _shares = shares;
      _error = error;
    });
  }

  Future<void> _stop(ShareRecord share) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        return AlertDialog(
          title: const Text('Stop sharing?'),
          content: Text('The link to “${share.name}” will stop working. This cannot be undone.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Stop sharing'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    setState(() => _stopping.add(share.id));
    try {
      await revokeShare(_cloudCall, share.id);
      // Shown as stopped at once, so a failed reload can't leave it looking active.
      if (mounted) {
        setState(
          () => _shares = [for (final s in _shares ?? const <ShareRecord>[]) s.id == share.id ? s.stopped() : s],
        );
      }
      await _load();
    } on ShareServiceError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not stop sharing. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _stopping.remove(share.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shares = _shares;

    return Scaffold(
      appBar: AppBar(title: const Text('Shares')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(DeskconnSpacing.md),
          children: [
            if (_error != null) ...[
              Text(_error!, style: TextStyle(color: scheme.error)),
              const SizedBox(height: DeskconnSpacing.md),
            ],
            if (shares == null && _error == null)
              const Padding(
                padding: EdgeInsets.all(DeskconnSpacing.xl),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (shares != null && shares.isEmpty)
              Padding(
                padding: const EdgeInsets.all(DeskconnSpacing.xl),
                child: Text(
                  'Nothing shared yet. Share a file or folder from its menu in Files.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.6)),
                ),
              )
            else if (shares != null)
              AppCard(
                child: Column(
                  children: [
                    for (var i = 0; i < shares.length; i++) ...[
                      if (i > 0) const AppCardDivider(),
                      _ShareTile(
                        share: shares[i],
                        stopping: _stopping.contains(shares[i].id),
                        onStop: () => _stop(shares[i]),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

const _statusLabel = {
  ShareStatus.available: 'Active',
  ShareStatus.notYet: 'Not yet open',
  ShareStatus.expired: 'Expired',
  ShareStatus.exhausted: 'Used up',
  ShareStatus.revoked: 'Stopped',
  ShareStatus.unknown: 'Unknown',
};

class _ShareTile extends StatelessWidget {
  final ShareRecord share;
  final bool stopping;
  final VoidCallback onStop;

  const _ShareTile({required this.share, required this.stopping, required this.onStop});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    final error = Theme.of(context).colorScheme.error;
    final icon = switch (share.contentType) {
      'folder' => Icons.folder_outlined,
      'secret' => Icons.lock_outline,
      _ => Icons.insert_drive_file_outlined,
    };
    final who = share.recipients.isEmpty ? 'Anyone with the link' : share.recipients.join(', ');
    final where = [
      if (share.desktopName.isNotEmpty) share.desktopName,
      if (share.size != null && share.contentType != 'secret') formatSize(share.size!),
      who,
    ].join(' · ');
    final l10n = MaterialLocalizations.of(context);
    final end = share.notAfter;
    final until = share.status == ShareStatus.available && end != null
        ? ' until ${l10n.formatMediumDate(end)}, ${l10n.formatTimeOfDay(TimeOfDay.fromDateTime(end))}'
        : '';
    final downloads = '${share.downloads}${share.maxDownloads != null ? ' of ${share.maxDownloads}' : ''} downloads';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: DeskconnSpacing.md, vertical: DeskconnSpacing.sm),
      child: Row(
        children: [
          Icon(icon),
          const SizedBox(width: DeskconnSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(share.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(where, style: TextStyle(color: muted, fontSize: 13)),
                Text('${_statusLabel[share.status]}$until · $downloads', style: TextStyle(color: muted, fontSize: 13)),
              ],
            ),
          ),
          if (share.canStop) ...[
            const SizedBox(width: DeskconnSpacing.sm),
            stopping
                ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: error,
                      side: BorderSide(color: error.withValues(alpha: 0.6)),
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: DeskconnSpacing.sm),
                    ),
                    onPressed: onStop,
                    child: const Text('Stop sharing'),
                  ),
          ],
        ],
      ),
    );
  }
}
