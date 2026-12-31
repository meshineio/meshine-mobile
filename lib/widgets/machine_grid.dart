import 'package:deskconn_mobile_app/core/app_foreground.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:deskconn_mobile_app/core/constants.dart';
import 'package:deskconn_mobile_app/core/errors/deskconn_error_mapper.dart';
import 'package:deskconn_mobile_app/core/wamp/ui.dart';
import 'package:deskconn_mobile_app/core/device/device_identity.dart';
import 'package:deskconn_mobile_app/core/network/connectivity_service.dart';
import 'package:deskconn_mobile_app/core/responsive.dart';
import 'package:deskconn_mobile_app/core/wallpaper/wallpaper_cache.dart';
import 'package:deskconn_mobile_app/core/wallpaper/wallpaper_gradients.dart';
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/machine_disconnect.dart';
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/screens/desktop_details_screen.dart';
import 'package:deskconn_mobile_app/theme/colors.dart';
import 'package:deskconn_mobile_app/theme/overlay.dart';
import 'package:deskconn_mobile_app/theme/type_scale.dart';
import 'package:deskconn_mobile_app/widgets/app_empty_state.dart';
import 'package:deskconn_mobile_app/widgets/app_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

enum _RowStatus { connecting, p2p, routed, offline }

class MachineGrid extends StatefulWidget {
  final String? currentRealm;

  final bool overlay;

  final List<Map<String, dynamic>>? preview;
  final bool previewConnecting;

  const MachineGrid({super.key, this.currentRealm, this.overlay = false, this.preview, this.previewConnecting = false});

  @override
  State<MachineGrid> createState() => _MachineGridState();
}

class _MachineGridState extends State<MachineGrid> {
  Future<void> _showMachineActions(BuildContext context, Map<String, dynamic> desktop) async {
    final name = desktop['name'] as String? ?? 'this machine';
    final realm = desktop['realm']?.toString() ?? '';
    final isOwner = desktop['role'] == null || desktop['role'] == 'owner';
    final canDisconnect = _statusFor(realm) != _RowStatus.offline;
    if (!isOwner && !canDisconnect) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canDisconnect)
              ListTile(
                leading: const Icon(Icons.link_off),
                title: const Text('Disconnect'),
                onTap: () => Navigator.pop(context, 'disconnect'),
              ),
            if (isOwner)
              ListTile(
                leading: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
                title: Text('Delete machine', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                onTap: () => Navigator.pop(context, 'delete'),
              ),
          ],
        ),
      ),
    );
    if (action == 'disconnect') {
      _supersede(realm);
      _connectingRealms.remove(realm);
      await disconnectMachine(realm);
      if (mounted) setState(() {});
      return;
    }
    if (action != 'delete' || !context.mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete $name?'),
        content: const Text(
          'It is removed from your account and everyone it was shared with loses access. '
          'To add it back, attach it again from the desktop.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<SessionProvider>().deleteDesktop(desktop);
      messenger.showSnackBar(SnackBar(content: Text('Deleted $name')));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(DeskconnErrorMapper.messageFor(e, fallback: 'Could not delete $name.'))),
      );
    }
  }

  final Set<String> _connectingRealms = {};
  final Map<String, Uint8List?> _wallpapers = {};
  Timer? _livenessTimer;

  /// Checks the machines every 15 seconds, only while the app is on screen.
  void _startLivenessChecks() {
    _livenessTimer?.cancel();
    _livenessTimer = AppForeground.instance.isForeground.value
        ? Timer.periodic(const Duration(seconds: 15), (_) => _verifyAllLiveness())
        : null;
  }

  // No check the moment the app is back: the network may still be waking up, and the app checks
  // its sessions on resuming anyway (see DesktopConnectionManager.verifyConnections).
  void _onForegroundChanged() => _startLivenessChecks();

  StreamSubscription<void>? _networkSubscription;

  void _onWallpaperChoice() {
    if (mounted) setState(() {});
  }

  void _ensureWallpaperLoaded(String realm) {
    if (_wallpapers.containsKey(realm)) return;
    _wallpapers[realm] = null;
    unawaited(WallpaperChoice.load(realm));
    WallpaperCache.load(realm).then((value) {
      if (!mounted || value == null) return;
      setState(() => _wallpapers[realm] = value);
    });
  }

  _RowStatus _statusFor(String realm) {
    if (!ConnectivityService().hasConnection) return _RowStatus.offline;
    if (DesktopConnectionManager().isDisconnectedByUser(realm)) return _RowStatus.offline;
    if (DesktopConnectionManager().reconnectingRealms.value.contains(realm) || _connectingRealms.contains(realm)) {
      return _RowStatus.connecting;
    }
    // Built on every path change, so it must not drop a dead session before it is disposed.
    final connection = DesktopConnectionManager().peek(realm);
    if (connection != null && connection.isAgentOnline) {
      return connection.isP2P ? _RowStatus.p2p : _RowStatus.routed;
    }
    return _RowStatus.offline;
  }

  @override
  void initState() {
    super.initState();
    _startLivenessChecks();
    AppForeground.instance.isForeground.addListener(_onForegroundChanged);
    WallpaperChoice.choices.addListener(_onWallpaperChoice);
    ConnectivityService().addListener(_handleConnectivityChanged);
    DesktopConnectionManager().reconnectingRealms.addListener(_handleReconnectingChanged);
    DesktopConnectionManager().agentStatusRevision.addListener(_handleReconnectingChanged);
    _networkSubscription = ConnectivityService().onNetworkChanged.listen((_) => _handleNetworkChanged());
    DesktopConnectionManager().directRealms.addListener(_handleDirectChanged);
  }

  @override
  void dispose() {
    _livenessTimer?.cancel();
    AppForeground.instance.isForeground.removeListener(_onForegroundChanged);
    WallpaperChoice.choices.removeListener(_onWallpaperChoice);
    ConnectivityService().removeListener(_handleConnectivityChanged);
    DesktopConnectionManager().reconnectingRealms.removeListener(_handleReconnectingChanged);
    DesktopConnectionManager().agentStatusRevision.removeListener(_handleReconnectingChanged);
    DesktopConnectionManager().directRealms.removeListener(_handleDirectChanged);
    _networkSubscription?.cancel();
    super.dispose();
  }

  void _handleReconnectingChanged() {
    if (mounted) setState(() {});
  }

  void _handleDirectChanged() {
    if (mounted) setState(() {});
  }

  void _handleNetworkChanged() {
    if (mounted) setState(() {});
  }

  void _handleConnectivityChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _verifyAllLiveness() async {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (!ConnectivityService().hasConnection) return;

    final desktops = context.read<SessionProvider>().desktops;
    await Future.wait(
      desktops.map((d) async {
        final realm = d['realm']?.toString();
        if (realm == null) return;
        await _verifyLiveness(realm);
      }),
    );
  }

  Future<void> _verifyLiveness(String realm) async {
    final connection = DesktopConnectionManager().get(realm);
    if (connection == null) return;

    try {
      await DesktopConnectionManager.checkAgentOnline(connection.session, const Duration(seconds: 5));
    } catch (_) {
      await DesktopConnectionManager().releaseConnection(realm, connection);
      if (mounted) setState(() {});
    }
  }

  Future<bool> _connect(String realm, bool webRtcEnabled) async {
    if (!ConnectivityService().hasConnection) return false;
    final authId = await DeviceIdentity.desktopAuthId();
    final privateKey = await DeviceIdentity.desktopPrivateKey();
    if (authId == null || privateKey == null) return false;

    try {
      final connection = await DesktopConnectionManager().acquire(
        realm: realm,
        authId: authId,
        privateKey: privateKey,
        webRtcEnabled: webRtcEnabled,
      );
      await DesktopConnectionManager().ensureAgentOnline(connection);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The latest attempt to connect each machine, or the disconnect after it: earlier ones no
  /// longer matter.
  final Map<String, int> _attempts = {};

  /// The attempts that open their machine once connected.
  final Map<String, int> _opening = {};

  int _startAttempt(String realm) {
    DesktopConnectionManager().allowReconnect(realm);
    if (mounted) setState(() => _connectingRealms.add(realm));
    return _supersede(realm);
  }

  int _supersede(String realm) => _attempts[realm] = (_attempts[realm] ?? 0) + 1;

  /// Whether [attempt] is still the latest, whose result counts.
  bool _endAttempt(String realm, int attempt) {
    if (!mounted || _attempts[realm] != attempt) return false;
    setState(() => _connectingRealms.remove(realm));
    return true;
  }

  /// Null when the user tapped or disconnected it again meanwhile.
  Future<bool?> _ensureConnected(String realm) async {
    final attempt = _opening[realm] = _startAttempt(realm);
    final cached = DesktopConnectionManager().get(realm);
    final success = (cached != null && cached.isAgentOnline) || await _connect(realm, defaultWebRtcEnabled);
    if (_opening[realm] == attempt) _opening.remove(realm);
    return _endAttempt(realm, attempt) ? success : null;
  }

  Future<void> _openDesktop(BuildContext context, Map<String, dynamic> desktop) async {
    final realm = desktop['realm']?.toString();
    if (realm == null) return;

    final current = realm == widget.currentRealm;
    final opening = _opening[realm];
    if (!current && opening != null && opening == _attempts[realm]) return;
    if (!current || DesktopConnectionManager().isDisconnectedByUser(realm)) {
      final connected = await _ensureConnected(realm);
      if (connected == null || !context.mounted) return;
      if (!connected) {
        final retried = await _showConnectionDialog(context, desktop);
        if (!retried || !context.mounted) return;
      }
    }

    if (!context.mounted) return;
    if (!current) {
      await _enterDesktop(context, desktop);
    } else if (ModalRoute.of(context)?.isCurrent ?? false) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _enterDesktop(BuildContext context, Map<String, dynamic> desktop) {
    return Navigator.of(
      context,
    ).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => MachinePager(desktop: desktop)), (route) => false);
  }

  Future<bool> _showConnectionDialog(BuildContext context, Map<String, dynamic> desktop) async {
    final realm = desktop['realm']?.toString();
    if (realm == null) return false;

    final status = _statusFor(realm);
    if (status == _RowStatus.connecting) return false;

    final (title, description) = switch (status) {
      _RowStatus.p2p => ('Connected (Direct)', 'Using a direct connection.'),
      _RowStatus.routed => ('Connected (Routed)', 'Using a routed connection through the server.'),
      _RowStatus.offline => ('Offline', 'Could not reach this desktop.'),
      _RowStatus.connecting => ('Connecting…', ''),
    };

    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(title),
          content: Text(description),
          actions: [
            if (status != _RowStatus.p2p)
              TextButton(onPressed: () => Navigator.of(dialogContext).pop('p2p'), child: const Text('Retry direct')),
            if (status != _RowStatus.routed)
              TextButton(onPressed: () => Navigator.of(dialogContext).pop('routed'), child: const Text('Try routed')),
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Close')),
          ],
        );
      },
    );

    if (action == null || !mounted) return false;
    return _forceReconnect(realm, action == 'p2p');
  }

  Future<bool> _forceReconnect(String realm, bool webRtcEnabled) async {
    final attempt = _startAttempt(realm);
    await DesktopConnectionManager().releaseAndAbandon(realm);
    final success = await _connect(realm, webRtcEnabled);
    if (!_endAttempt(realm, attempt) || !mounted) return false;
    if (!success) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not connect to desktop.')));
    }
    return success;
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionProvider>();
    final gridDelegate = breakpointOf(context) == DeskconnBreakpoint.expanded
        ? const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: DeskconnUI.gridMaxExtent,
            crossAxisSpacing: 20,
            mainAxisSpacing: 20,
            childAspectRatio: 1.3,
          )
        : breakpointOf(context) == DeskconnBreakpoint.medium
        ? const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            crossAxisSpacing: 14,
            mainAxisSpacing: 14,
            childAspectRatio: 1.1,
          )
        : const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 14,
            mainAxisSpacing: 14,
            childAspectRatio: 1.1,
          );

    final preview = widget.preview;
    if (preview != null) return _machineGrid(preview, gridDelegate, enabled: false);

    return RefreshIndicator(
      onRefresh: () async {
        if (!ConnectivityService().hasConnection) {
          if (mounted) setState(() {});
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No internet connection')));
          }
          return;
        }
        await context.read<SessionProvider>().loadDesktops();
        await _verifyAllLiveness();
      },
      child: session.desktopsLoading || session.desktops.isEmpty
          ? CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverFillRemaining(
                  child: session.desktopsLoading
                      ? GridView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                          gridDelegate: gridDelegate,
                          itemCount: 6,
                          itemBuilder: (_, _) => const _MachineCardSkeleton(),
                        )
                      : session.error != null
                      ? AppEmptyState(
                          icon: Icons.cloud_off_outlined,
                          title: 'Could not load your machines',
                          subtitle: 'Pull down to try again',
                          onOverlay: widget.overlay,
                        )
                      : AppEmptyState(
                          icon: Icons.desktop_windows_outlined,
                          title: 'No desktop attached yet',
                          subtitle: 'Connected desktops will appear here',
                          onOverlay: widget.overlay,
                        ),
                ),
              ],
            )
          : _machineGrid(session.desktops, gridDelegate, enabled: true),
    );
  }

  Widget _machineGrid(List<Map<String, dynamic>> machines, SliverGridDelegate gridDelegate, {required bool enabled}) {
    return GridView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewPaddingOf(context).bottom),
      gridDelegate: gridDelegate,
      itemCount: machines.length,
      itemBuilder: (context, i) {
        final d = machines[i];
        final name = d['name'] as String? ?? 'Unnamed Desktop';
        final realm = d['realm']?.toString() ?? '';
        final status = enabled
            ? _statusFor(realm)
            : widget.previewConnecting
            ? _RowStatus.connecting
            : _RowStatus.offline;
        _ensureWallpaperLoaded(realm);

        return _MachineCard(
          name: name,
          status: status,
          wallpaper: _wallpapers[realm],
          gradient: wallpaperGradientById(WallpaperChoice.choices.value[realm]),
          selected: realm.isNotEmpty && realm == widget.currentRealm,
          onTap: enabled ? () => _openDesktop(context, d) : null,
          onLongPress: enabled ? () => _showMachineActions(context, d) : null,
          onStatusTap: enabled ? () => _showConnectionDialog(context, d) : null,
          overlay: widget.overlay,
        );
      },
    );
  }
}

class _MachineCard extends StatelessWidget {
  final String name;
  final _RowStatus status;
  final Uint8List? wallpaper;
  final WallpaperGradient? gradient;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onStatusTap;

  final bool overlay;

  const _MachineCard({
    required this.name,
    required this.status,
    required this.wallpaper,
    required this.gradient,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
    required this.onStatusTap,
    this.overlay = false,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final palette = DeskconnPalette.of(context);
    final wallpaperBytes = wallpaper;
    final ringColor = selected ? palette.googleBlue : colorScheme.outlineVariant;

    return Column(
      children: [
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              boxShadow: selected
                  ? [BoxShadow(color: palette.googleBlue.withValues(alpha: 0.45), blurRadius: 16, spreadRadius: 1)]
                  : null,
            ),
            child: Material(
              color: colorScheme.surfaceContainerHighest,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: ringColor, width: selected ? 2 : 1),
              ),
              child: InkWell(
                onTap: onTap,
                onLongPress: onLongPress,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (gradient != null)
                      DecoratedBox(decoration: BoxDecoration(gradient: gradient!.gradient))
                    else if (wallpaperBytes != null)
                      Image.memory(
                        wallpaperBytes,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Center(child: Icon(Icons.computer, size: 46, color: palette.subtle)),
                      )
                    else
                      Center(child: Icon(Icons.computer, size: 46, color: palette.subtle)),
                    Positioned(
                      top: 4,
                      right: 4,
                      child: _StatusDot(status: status, onTap: onStatusTap),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.computer, size: 14, color: palette.subtle),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DeskconnText.labelStrong.copyWith(
                  color: overlay ? DeskconnOverlay.foreground : colorScheme.onSurface,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _StatusDot extends StatelessWidget {
  final _RowStatus status;
  final VoidCallback? onTap;

  const _StatusDot({required this.status, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final palette = DeskconnPalette.of(context);
    final (dotColor, label) = switch (status) {
      _RowStatus.connecting => (palette.subtle, 'Connecting…'),
      _RowStatus.p2p => (palette.statusOnline, 'Connected (Direct)'),
      _RowStatus.routed => (palette.statusRouted, 'Connected (Routed)'),
      _RowStatus.offline => (palette.statusOffline, 'Offline'),
    };

    return Semantics(
      button: onTap != null,
      label: 'Connection status: $label',
      child: Tooltip(
        message: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            customBorder: const CircleBorder(),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                  boxShadow: [BoxShadow(color: DeskconnOverlay.dotShadow, blurRadius: 4)],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MachineCardSkeleton extends StatelessWidget {
  const _MachineCardSkeleton();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: AppSkeletonBox(borderRadius: BorderRadius.circular(14))),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.center,
          child: AppSkeletonBox(width: 90, height: 12, borderRadius: BorderRadius.circular(4)),
        ),
      ],
    );
  }
}
