import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../core/file_explorer/file_explorer_controller.dart';
import '../core/file_explorer/share_links.dart';
import '../providers/session_provider.dart';
import '../theme/spacing.dart';
import 'validators.dart';

/// The signed-in desktop entry for [realm] when its files may be shared: owners and
/// admins only, as on the website, and never in standalone mode, which has no account.
Map<String, dynamic>? shareableDesktop(SessionProvider session, String realm) {
  if (session.standalone != null || !session.loggedIn) return null;
  for (final desktop in session.desktops) {
    if (desktop['realm'] != realm) continue;
    final role = desktop['role'];
    final authid = desktop['authid']?.toString() ?? '';
    final canShare = role == 'owner' || role == 'admin';
    return canShare && authid.isNotEmpty ? desktop : null;
  }
  return null;
}

/// Whether Files offers Share for [realm].
bool canShareLinks(BuildContext context, String realm) =>
    shareableDesktop(context.read<SessionProvider>(), realm) != null;

/// Asks who may download [path] and for how long, creates the share and shows its link.
Future<void> showShareLinkSheet(
  BuildContext context, {
  required FileExplorerController controller,
  required String path,
  required String name,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    // Dragging away while a link is being made would lose a public link's only copy of its key.
    enableDrag: false,
    builder: (_) => ShareLinkSheet(
      realm: controller.realm,
      path: path,
      name: name,
      addOnDesktop: controller.shareAdd,
      removeFromDesktop: controller.shareRemove,
    ),
  );
}

class ShareLinkSheet extends StatefulWidget {
  final String realm;
  final String path;
  final String name;
  final DesktopShareAdd addOnDesktop;
  final DesktopShareRemove removeFromDesktop;

  const ShareLinkSheet({
    super.key,
    required this.realm,
    required this.path,
    required this.name,
    required this.addOnDesktop,
    required this.removeFromDesktop,
  });

  @override
  State<ShareLinkSheet> createState() => _ShareLinkSheetState();
}

enum _Who { link, people }

class _ShareLinkSheetState extends State<ShareLinkSheet> {
  static const _expiryDays = [1, 7, 30];

  final _emails = TextEditingController();
  final _maxDownloads = TextEditingController();
  final _linkField = TextEditingController();
  var _who = _Who.link;
  var _days = 7;
  var _working = false;
  String? _emailsError;
  String? _downloadsError;
  String? _error;
  String? _link;
  var _copied = false;

  @override
  void dispose() {
    _emails.dispose();
    _maxDownloads.dispose();
    _linkField.dispose();
    super.dispose();
  }

  List<String>? _recipients() {
    if (_who == _Who.link) return const [];
    final emails = _emails.text.split(RegExp(r'[\s,;]+')).where((e) => e.isNotEmpty).toList();
    if (emails.isEmpty) {
      setState(() => _emailsError = 'Add at least one email');
      return null;
    }
    final invalid = emails.where((e) => Validators.email(e) != null).toList();
    if (invalid.isNotEmpty) {
      setState(() => _emailsError = 'Invalid email: ${invalid.first}');
      return null;
    }
    return emails;
  }

  Future<void> _create() async {
    final recipients = _recipients();
    if (recipients == null) return;
    final downloadsText = _maxDownloads.text.trim();
    final maxDownloads = downloadsText.isEmpty ? null : int.tryParse(downloadsText);
    if (downloadsText.isNotEmpty && (maxDownloads == null || maxDownloads < 1)) {
      setState(() => _downloadsError = 'Enter 1 or more, or leave empty for unlimited');
      return;
    }
    final session = context.read<SessionProvider>();
    final desktop = shareableDesktop(session, widget.realm);
    if (desktop == null) {
      setState(() => _error = 'Only owners and admins of this desktop can share its files.');
      return;
    }
    setState(() {
      _working = true;
      _error = null;
      _emailsError = null;
    });
    try {
      final link = await createShare(
        path: widget.path,
        desktopAuthid: desktop['authid'].toString(),
        options: ShareOptions(recipients: recipients, expiresInDays: _days, maxDownloads: maxDownloads),
        signedIn: () => session.loggedIn,
        addOnDesktop: widget.addOnDesktop,
        removeFromDesktop: widget.removeFromDesktop,
        cloudCall: (procedure, args, kwargs) => session.cloudCall(procedure, args: args, kwargs: kwargs),
      );
      if (mounted) {
        _linkField.text = link;
        setState(() => _link = link);
      }
    } on ShareServiceError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not share. Check the desktop is online and try again.');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _link!));
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.viewInsetsOf(context);
    return PopScope(canPop: !_working, child: _content(context, insets));
  }

  Widget _content(BuildContext context, EdgeInsets insets) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        DeskconnSpacing.lg,
        DeskconnSpacing.lg,
        DeskconnSpacing.lg,
        DeskconnSpacing.lg + insets.bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Share “${widget.name}”',
              style: Theme.of(context).textTheme.titleLarge,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: DeskconnSpacing.md),
            ...(_link == null ? _form(context) : _result(context)),
          ],
        ),
      ),
    );
  }

  List<Widget> _form(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return [
      RadioGroup<_Who>(
        groupValue: _who,
        onChanged: (value) {
          if (_working || value == null) return;
          setState(() {
            _who = value;
            _emailsError = null;
          });
        },
        child: const Column(
          children: [
            RadioListTile<_Who>(contentPadding: EdgeInsets.zero, title: Text('Anyone with the link'), value: _Who.link),
            RadioListTile<_Who>(contentPadding: EdgeInsets.zero, title: Text('Only these people'), value: _Who.people),
          ],
        ),
      ),
      if (_who == _Who.people) ...[
        TextField(
          controller: _emails,
          enabled: !_working,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          minLines: 1,
          maxLines: 3,
          decoration: InputDecoration(
            labelText: 'Emails',
            hintText: 'name@example.com, other@example.com',
            errorText: _emailsError,
          ),
          onChanged: (_) {
            if (_emailsError != null) setState(() => _emailsError = null);
          },
        ),
        const SizedBox(height: DeskconnSpacing.md),
      ],
      Text('Expires after', style: Theme.of(context).textTheme.labelLarge),
      const SizedBox(height: DeskconnSpacing.sm),
      SegmentedButton<int>(
        segments: [
          for (final days in _expiryDays) ButtonSegment(value: days, label: Text(days == 1 ? '1 day' : '$days days')),
        ],
        selected: {_days},
        onSelectionChanged: _working ? null : (selection) => setState(() => _days = selection.first),
      ),
      const SizedBox(height: DeskconnSpacing.md),
      TextField(
        controller: _maxDownloads,
        enabled: !_working,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(labelText: 'Downloads', hintText: 'Unlimited', errorText: _downloadsError),
        onChanged: (_) {
          if (_downloadsError != null) setState(() => _downloadsError = null);
        },
      ),
      const SizedBox(height: DeskconnSpacing.md),
      Text(
        'It downloads straight from this desktop, so the desktop has to be on. '
        '${_who == _Who.people ? 'They sign in to Deskconn to open it.' : 'Anyone who has the link can download it.'}',
        style: TextStyle(color: muted),
      ),
      if (_error != null) ...[
        const SizedBox(height: DeskconnSpacing.md),
        Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
      ],
      const SizedBox(height: DeskconnSpacing.lg),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(onPressed: _working ? null : () => Navigator.pop(context), child: const Text('Cancel')),
          const SizedBox(width: DeskconnSpacing.sm),
          FilledButton(
            onPressed: _working ? null : _create,
            child: _working
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Create link'),
          ),
        ],
      ),
    ];
  }

  List<Widget> _result(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return [
      TextField(
        controller: _linkField,
        readOnly: true,
        maxLines: 3,
        minLines: 1,
        decoration: const InputDecoration(labelText: 'Link'),
      ),
      const SizedBox(height: DeskconnSpacing.md),
      Text(
        _who == _Who.people
            ? 'Send this link to them. Stop sharing from the website, in Settings → Shares.'
            : 'Copy the link now: it holds the key, and isn’t shown again. '
                  'Stop sharing from the website, in Settings → Shares.',
        style: TextStyle(color: muted),
      ),
      const SizedBox(height: DeskconnSpacing.lg),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
          const SizedBox(width: DeskconnSpacing.sm),
          OutlinedButton.icon(
            onPressed: _copy,
            icon: Icon(_copied ? Icons.check : Icons.copy, size: 18),
            label: Text(_copied ? 'Copied' : 'Copy'),
          ),
          const SizedBox(width: DeskconnSpacing.sm),
          FilledButton.icon(
            onPressed: () => SharePlus.instance.share(ShareParams(text: _link, subject: widget.name)),
            icon: const Icon(Icons.send, size: 18),
            label: const Text('Send…'),
          ),
        ],
      ),
    ];
  }
}
