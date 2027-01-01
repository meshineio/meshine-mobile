import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:deskconn_mobile_app/theme/terminal_colors.dart';

import 'terminal_theme.dart';

/// Where the floating terminal button rests: against the left or right edge, at a fraction of
/// the height it can move in. Kept as fractions so it stays on screen when the keyboard opens or
/// the phone turns.
@immutable
class TerminalMenuButtonPosition {
  final bool right;
  final double y;

  const TerminalMenuButtonPosition({required this.right, required this.y});

  static const initial = TerminalMenuButtonPosition(right: true, y: 0);

  String encode() => '${right ? 'r' : 'l'}:${y.toStringAsFixed(4)}';

  static TerminalMenuButtonPosition? decode(String? raw) {
    if (raw == null || raw.length < 3 || raw[1] != ':') return null;
    final y = double.tryParse(raw.substring(2));
    if (y == null || (raw[0] != 'r' && raw[0] != 'l')) return null;
    return TerminalMenuButtonPosition(right: raw[0] == 'r', y: y.clamp(0.0, 1.0));
  }

  @override
  bool operator ==(Object other) => other is TerminalMenuButtonPosition && other.right == right && other.y == y;

  @override
  int get hashCode => Object.hash(right, y);
}

/// A small button that floats over the terminal and opens New tab, Sessions and Tabs. It can be
/// dragged anywhere, snaps to the nearest side edge, and remembers where it was left.
class TerminalMenuButton extends StatefulWidget {
  final int tabCount;
  final bool addingTab;
  final VoidCallback onTabs;
  final VoidCallback onAdd;
  final VoidCallback onSessions;

  /// Called before the menu opens, while the keyboard is still in its current state.
  final VoidCallback onBeforeMenu;

  const TerminalMenuButton({
    super.key,
    required this.tabCount,
    required this.addingTab,
    required this.onTabs,
    required this.onAdd,
    required this.onSessions,
    required this.onBeforeMenu,
  });

  static const double size = 40;
  static const double margin = 8;
  static const String prefKey = 'terminal_menu_button_position';

  // Shared by every terminal screen, so a new screen starts where the last one left it.
  static TerminalMenuButtonPosition? _remembered;

  @override
  State<TerminalMenuButton> createState() => _TerminalMenuButtonState();
}

enum _MenuAction { tabs, add, sessions }

class _TerminalMenuButtonState extends State<TerminalMenuButton> {
  late TerminalMenuButtonPosition _position = TerminalMenuButton._remembered ?? TerminalMenuButtonPosition.initial;
  Offset? _dragOffset;

  @override
  void initState() {
    super.initState();
    if (TerminalMenuButton._remembered == null) unawaited(_load());
  }

  Future<void> _load() async {
    final saved = TerminalMenuButtonPosition.decode(
      (await SharedPreferences.getInstance()).getString(TerminalMenuButton.prefKey),
    );
    if (saved == null || !mounted || TerminalMenuButton._remembered != null) return;
    TerminalMenuButton._remembered = saved;
    setState(() => _position = saved);
  }

  void _save(TerminalMenuButtonPosition position) {
    TerminalMenuButton._remembered = position;
    unawaited(SharedPreferences.getInstance().then((p) => p.setString(TerminalMenuButton.prefKey, position.encode())));
  }

  Offset _restingOffset(Size area) {
    const s = TerminalMenuButton.size, m = TerminalMenuButton.margin;
    final travel = (area.height - s - 2 * m).clamp(0.0, double.infinity);
    return Offset(_position.right ? area.width - s - m : m, m + travel * _position.y);
  }

  void _endDrag(Size area) {
    final offset = _dragOffset;
    if (offset == null) return;
    const s = TerminalMenuButton.size, m = TerminalMenuButton.margin;
    final travel = area.height - s - 2 * m;
    final position = TerminalMenuButtonPosition(
      right: offset.dx + s / 2 > area.width / 2,
      y: travel <= 0 ? 0 : ((offset.dy - m) / travel).clamp(0.0, 1.0),
    );
    setState(() {
      _position = position;
      _dragOffset = null;
    });
    _save(position);
  }

  Future<void> _openMenu() async {
    widget.onBeforeMenu();
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    final buttonBox = _buttonKey.currentContext?.findRenderObject() as RenderBox?;
    if (overlay == null || buttonBox == null) return;
    final topLeft = buttonBox.localToGlobal(Offset.zero, ancestor: overlay);
    final rect = topLeft & buttonBox.size;
    final action = await showMenu<_MenuAction>(
      context: context,
      color: DeskconnTerminal.bar,
      position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
      items: [
        PopupMenuItem(
          value: _MenuAction.tabs,
          child: _MenuRow(icon: Icons.grid_view_rounded, label: 'Tabs (${widget.tabCount})'),
        ),
        PopupMenuItem(
          value: _MenuAction.add,
          enabled: !widget.addingTab,
          child: const _MenuRow(icon: Icons.add_rounded, label: 'New tab'),
        ),
        const PopupMenuItem(
          value: _MenuAction.sessions,
          child: _MenuRow(icon: Icons.history_rounded, label: 'Sessions'),
        ),
      ],
    );
    switch (action) {
      case _MenuAction.tabs:
        widget.onTabs();
      case _MenuAction.add:
        widget.onAdd();
      case _MenuAction.sessions:
        widget.onSessions();
      case null:
        break;
    }
  }

  final _buttonKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final area = constraints.biggest;
        final offset = _dragOffset ?? _restingOffset(area);
        return Stack(
          children: [
            AnimatedPositioned(
              duration: _dragOffset == null ? const Duration(milliseconds: 180) : Duration.zero,
              curve: Curves.easeOut,
              left: offset.dx,
              top: offset.dy,
              child: GestureDetector(
                key: _buttonKey,
                onTap: _openMenu,
                onPanStart: (_) => setState(() => _dragOffset = offset),
                onPanUpdate: (details) {
                  final current = _dragOffset ?? offset;
                  const s = TerminalMenuButton.size;
                  setState(
                    () => _dragOffset = Offset(
                      (current.dx + details.delta.dx).clamp(0.0, (area.width - s).clamp(0.0, double.infinity)),
                      (current.dy + details.delta.dy).clamp(0.0, (area.height - s).clamp(0.0, double.infinity)),
                    ),
                  );
                },
                onPanEnd: (_) => _endDrag(area),
                onPanCancel: () => _endDrag(area),
                child: Semantics(
                  button: true,
                  label: 'Terminal menu, ${widget.tabCount} ${widget.tabCount == 1 ? 'tab' : 'tabs'}',
                  excludeSemantics: true,
                  child: Tooltip(message: 'Terminal menu', child: _face()),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _face() {
    return Container(
      width: TerminalMenuButton.size,
      height: TerminalMenuButton.size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: DeskconnTerminal.bar.withValues(alpha: 0.9),
        shape: BoxShape.circle,
        border: Border.all(color: DeskconnTerminal.border),
        boxShadow: const [BoxShadow(color: DeskconnTerminal.shadow, blurRadius: 6, offset: Offset(0, 2))],
      ),
      child: widget.addingTab
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: kTerminalAccent),
            )
          : Container(
              width: 20,
              height: 20,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: DeskconnTerminal.text, width: 1.6),
              ),
              child: Text(
                '${widget.tabCount}',
                style: const TextStyle(
                  color: DeskconnTerminal.text,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  height: 1,
                ),
              ),
            ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  final IconData icon;
  final String label;

  const _MenuRow({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 20, color: DeskconnTerminal.text),
        const SizedBox(width: 12),
        Text(label, style: const TextStyle(color: DeskconnTerminal.text, fontSize: 14)),
      ],
    );
  }
}
