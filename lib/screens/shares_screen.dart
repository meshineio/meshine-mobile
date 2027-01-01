import 'package:deskconn_mobile_app/widgets/content_width.dart';
import 'package:deskconn_mobile_app/core/file_explorer/share_links.dart';
import 'package:deskconn_mobile_app/core/file_explorer/utils.dart' show formatSize;
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/theme/colors.dart';
import 'package:deskconn_mobile_app/theme/spacing.dart';
import 'package:deskconn_mobile_app/widgets/app_card.dart';
import 'package:deskconn_mobile_app/widgets/section_header.dart';
import 'package:material_ui/material_ui.dart';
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
  final _search = TextEditingController();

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
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _matches(ShareRecord share, String query) =>
      query.isEmpty ||
      share.name.toLowerCase().contains(query) ||
      share.desktopName.toLowerCase().contains(query) ||
      share.recipients.any((r) => r.toLowerCase().contains(query));

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurface.withValues(alpha: 0.6);
    final shares = _shares;
    final query = _search.text.trim().toLowerCase();

    int newestFirst(ShareRecord a, ShareRecord b) => (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0));
    final found = [
      for (final s in shares ?? const <ShareRecord>[])
        if (_matches(s, query)) s,
    ];
    final active = [
      for (final s in found)
        if (s.isActive) s,
    ]..sort(newestFirst);
    final recent = [
      for (final s in found)
        if (!s.isActive) s,
    ]..sort(newestFirst);

    Widget message(String text) => Padding(
      padding: const EdgeInsets.all(DeskconnSpacing.xl),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(color: muted),
      ),
    );

    Widget section(String title, List<ShareRecord> items) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(title: '$title · ${items.length}'),
        AppCard(
          child: Column(
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0) const AppCardDivider(),
                _ShareTile(share: items[i], stopping: _stopping.contains(items[i].id), onStop: () => _stop(items[i])),
              ],
            ],
          ),
        ),
        const SizedBox(height: DeskconnSpacing.lg),
      ],
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Shares')),
      body: ContentWidth(
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(DeskconnSpacing.md),
            children: [
              if (shares != null && shares.isNotEmpty) ...[
                TextField(
                  controller: _search,
                  decoration: InputDecoration(
                    hintText: 'Search by name, desktop or email',
                    prefixIcon: const Icon(Icons.search, size: 20),
                    suffixIcon: query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear',
                            icon: const Icon(Icons.close, size: 20),
                            onPressed: () => setState(_search.clear),
                          ),
                    isDense: true,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: DeskconnSpacing.md),
              ],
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
                message('Nothing shared yet. Share a file or folder from its menu in Files.')
              else if (shares != null && found.isEmpty)
                message('No shares match “${_search.text.trim()}”.')
              else ...[
                if (active.isNotEmpty) section('ACTIVE', active),
                if (recent.isNotEmpty) section('RECENT', recent),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ShareTile extends StatelessWidget {
  final ShareRecord share;
  final bool stopping;
  final VoidCallback onStop;

  const _ShareTile({required this.share, required this.stopping, required this.onStop});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = DeskconnPalette.of(context);
    final l10n = MaterialLocalizations.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);
    final small = theme.textTheme.bodySmall?.copyWith(color: muted);

    final (icon, tint) = switch (share.contentType) {
      'folder' => (Icons.folder_outlined, palette.iconFolder),
      'secret' => (Icons.lock_outline, palette.muted),
      _ => (Icons.insert_drive_file_outlined, palette.iconFile),
    };
    String when(DateTime t) => '${l10n.formatMediumDate(t)}, ${l10n.formatTimeOfDay(TimeOfDay.fromDateTime(t))}';

    final who = share.recipients.isEmpty ? 'Anyone with the link' : share.recipients.join(', ');
    final details = [
      if (share.desktopName.isNotEmpty) share.desktopName,
      if (share.size != null && share.contentType != 'secret') formatSize(share.size!),
    ].join(' · ');
    final count = share.downloads == 1 ? '1 download' : '${share.downloads} downloads';
    final downloads = share.maxDownloads != null ? '${share.downloads} of ${share.maxDownloads} downloads' : count;
    final end = share.notAfter;
    final created = share.createdAt;
    final timing = share.isActive && end != null
        ? 'Expires ${when(end)}'
        : created != null
        ? 'Shared ${when(created)}'
        : null;

    final (label, color) = switch (share.status) {
      _ when share.revoked => ('Stopped', palette.muted),
      ShareStatus.available => ('Active', palette.statusOnline),
      ShareStatus.notYet => ('Not yet open', palette.statusRouted),
      ShareStatus.expired => ('Expired', palette.muted),
      ShareStatus.exhausted => ('Used up', palette.muted),
      ShareStatus.revoked => ('Stopped', palette.muted),
      ShareStatus.unknown => ('Unknown', palette.muted),
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DeskconnSpacing.md,
        DeskconnSpacing.sm,
        DeskconnSpacing.xs,
        DeskconnSpacing.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: tint.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, color: tint, size: 22),
          ),
          const SizedBox(width: DeskconnSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        share.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                    const SizedBox(width: DeskconnSpacing.xs),
                    _StatusBadge(label: label, color: color),
                  ],
                ),
                const SizedBox(height: 2),
                Text(who, maxLines: 1, overflow: TextOverflow.ellipsis, style: small),
                Text(
                  [if (details.isNotEmpty) details, downloads].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: small,
                ),
                if (timing != null) Text(timing, maxLines: 1, overflow: TextOverflow.ellipsis, style: small),
              ],
            ),
          ),
          if (share.canStop)
            SizedBox(
              width: 48,
              height: 40,
              child: stopping
                  ? const Center(
                      child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  : IconButton(
                      tooltip: 'Stop sharing',
                      icon: Icon(Icons.link_off, color: theme.colorScheme.error),
                      onPressed: onStop,
                    ),
            )
          else
            const SizedBox(width: DeskconnSpacing.sm),
        ],
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  final String label;
  final Color color;

  const _StatusBadge({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(6)),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w600),
      ),
    );
  }
}
