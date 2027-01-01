import 'dart:ui' as ui;

import 'package:deskconn_mobile_app/core/wamp/machine_view_prefs.dart';
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/screens/access_management_screen.dart';
import 'package:deskconn_mobile_app/screens/more_screen.dart';
import 'package:deskconn_mobile_app/theme/overlay.dart';
import 'package:deskconn_mobile_app/theme/page_transitions.dart';
import 'package:deskconn_mobile_app/theme/system_ui.dart';
import 'package:deskconn_mobile_app/theme/type_scale.dart';
import 'package:deskconn_mobile_app/widgets/desktop_nav_bar.dart';
import 'package:deskconn_mobile_app/widgets/machine_grid.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// Opens the Machines tab over the open desktop. Each callback gets the tab's own route context,
/// for closing the tab before acting.
Future<void> switchMachine(
  BuildContext context, {
  String? currentRealm,
  required void Function(BuildContext routeContext) onApps,
  required void Function(BuildContext routeContext) onSettings,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  return navigator.push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      barrierColor: DeskconnOverlay.barrier,
      transitionDuration: const Duration(milliseconds: 250),
      reverseTransitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (routeContext, animation, _) => MachinesTab(
        currentRealm: currentRealm,
        animation: animation,
        blurBackground: true,
        onMachines: () => Navigator.pop(routeContext),
        onApps: () => onApps(routeContext),
        onSettings: () => onSettings(routeContext),
      ),
      transitionsBuilder: (_, _, _, child) => child,
    ),
  );
}

/// The Machines tab: the machines on the wallpaper with the Machines / Apps / More bar below.
/// One widget for both places it appears, over an open desktop and as the home screen after
/// sign-in, so the two always look and behave the same; only the callbacks differ.
class MachinesTab extends StatelessWidget {
  final String? currentRealm;

  /// The home screen: nothing underneath to close back to.
  final bool home;

  /// Fades the machines in while the bar stays put.
  final Animation<double>? animation;

  /// Blurs whatever is behind, such as the open desktop.
  final bool blurBackground;

  /// Shows More in place of the machines, keeping the bar, as a desktop's More tab does.
  final bool showSettings;

  final VoidCallback? onMachines;
  final VoidCallback onApps;
  final VoidCallback onSettings;

  const MachinesTab({
    super.key,
    this.currentRealm,
    this.home = false,
    this.animation,
    this.blurBackground = false,
    this.showSettings = false,
    this.onMachines,
    required this.onApps,
    required this.onSettings,
  });

  @override
  Widget build(BuildContext context) {
    Widget machines = MachinesScreen(currentRealm: currentRealm, overlay: true, home: home);
    if (blurBackground) {
      machines = BackdropFilter(filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16), child: machines);
    }
    final fade = animation;
    if (fade != null) machines = pageFadeTransition(fade, machines, context: context);

    return Column(
      children: [
        Expanded(
          child: ClipRect(
            child: MediaQuery.removePadding(
              context: context,
              removeBottom: true,
              // More is built only while shown; the machines stay underneath, so they keep
              // their state when the user comes back.
              child: IndexedStack(
                index: showSettings ? 1 : 0,
                children: [machines, if (showSettings) const MoreScreen()],
              ),
            ),
          ),
        ),
        DesktopNavBar(
          machinesSelected: !showSettings,
          settingsSelected: showSettings,
          onMachineTap: onMachines ?? () {},
          onWindowsTap: onApps,
          onSettingsTap: onSettings,
        ),
      ],
    );
  }
}

class MachinesScreen extends StatefulWidget {
  final String? currentRealm;
  final bool overlay;

  /// Shown as the app's home screen after sign-in rather than over an open desktop: there is
  /// nothing underneath to close back to.
  final bool home;

  const MachinesScreen({super.key, this.currentRealm, this.overlay = false, this.home = false});

  @override
  State<MachinesScreen> createState() => _MachinesScreenState();
}

class _MachinesScreenState extends State<MachinesScreen> {
  final _search = TextEditingController();
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    MachineViewPrefs.instance.addListener(_onViewChanged);
    _search.addListener(_onViewChanged);
  }

  @override
  void dispose() {
    MachineViewPrefs.instance.removeListener(_onViewChanged);
    _search.dispose();
    super.dispose();
  }

  void _onViewChanged() {
    if (mounted) setState(() {});
  }

  void _closeSearch() {
    _search.clear();
    setState(() => _searching = false);
  }

  @override
  Widget build(BuildContext context) {
    final overlay = widget.overlay;
    final foreground = overlay ? DeskconnOverlay.foreground : null;
    final prefs = MachineViewPrefs.instance;
    final canManageAccess = context.watch<SessionProvider>().account != null;

    final screen = Scaffold(
      backgroundColor: overlay ? Colors.transparent : null,
      appBar: AppBar(
        // A top-level tab: system Back still closes it, as before.
        automaticallyImplyLeading: false,
        titleSpacing: _searching ? 4 : null,
        title: _searching
            ? TextField(
                controller: _search,
                autofocus: true,
                autofillHints: const [],
                textInputAction: TextInputAction.search,
                style: DeskconnText.subtitle.copyWith(color: foreground),
                cursorColor: foreground,
                decoration: InputDecoration(
                  hintText: 'Search machines',
                  hintStyle: overlay ? DeskconnText.subtitle.copyWith(color: DeskconnOverlay.foregroundMuted) : null,
                  prefixIcon: Icon(Icons.search, color: foreground),
                  filled: false,
                  isCollapsed: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
              )
            : const Text('Machines'),
        backgroundColor: overlay ? Colors.transparent : null,
        foregroundColor: foreground,
        surfaceTintColor: overlay ? Colors.transparent : null,
        scrolledUnderElevation: overlay ? 0 : null,
        systemOverlayStyle: overlay ? DeskconnSystemUi.darkScreen : null,
        actions: [
          if (_searching)
            IconButton(tooltip: 'Close search', icon: const Icon(Icons.close), onPressed: _closeSearch)
          else
            IconButton(
              tooltip: 'Search machines',
              icon: const Icon(Icons.search),
              onPressed: () => setState(() => _searching = true),
            ),
          MenuAnchor(
            builder: (context, menu, _) => IconButton(
              tooltip: 'More options',
              icon: const Icon(Icons.more_vert),
              onPressed: () => menu.isOpen ? menu.close() : menu.open(),
            ),
            menuChildren: [
              MenuItemButton(
                leadingIcon: Icon(prefs.list ? Icons.grid_view : Icons.view_list),
                onPressed: () => prefs.setList(!prefs.list),
                child: Text(prefs.list ? 'Grid view' : 'List view'),
              ),
              SubmenuButton(
                leadingIcon: const Icon(Icons.sort),
                menuChildren: [
                  for (final sort in MachineSort.values)
                    MenuItemButton(
                      leadingIcon: Icon(sort == prefs.sort ? Icons.check : null),
                      onPressed: () => prefs.setSort(sort),
                      child: Text(sort.label),
                    ),
                ],
                child: const Text('Sort by'),
              ),
              if (canManageAccess) ...[
                const Divider(height: 1),
                MenuItemButton(
                  leadingIcon: const Icon(Icons.manage_accounts_outlined),
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccessManagementScreen())),
                  child: const Text('Manage access'),
                ),
              ],
            ],
          ),
        ],
      ),
      body: MachineGrid(currentRealm: widget.currentRealm, overlay: overlay, query: _search.text),
    );

    // Back closes the search first, then the tab as before.
    final searchAware = PopScope(
      canPop: !_searching,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _closeSearch();
      },
      child: screen,
    );
    if (!overlay || widget.home) return searchAware;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.maybePop(context),
      child: searchAware,
    );
  }
}
