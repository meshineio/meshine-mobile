import 'package:deskconn_mobile_app/theme/terminal_colors.dart';
import 'package:deskconn_mobile_app/theme/type_scale.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class Toolbar extends StatefulWidget {
  final dynamic controller;

  /// Opens or closes the speech box. The mic key takes the place of Page Up, which is rarely
  /// needed on a phone, where swiping scrolls; Page Down stays.
  final VoidCallback? onSpeak;

  /// Whether the speech box is open, which lights the mic key.
  final bool speaking;

  /// Whether the phone is listening, which also makes the mic key pulse.
  final bool listening;

  const Toolbar({super.key, required this.controller, this.onSpeak, this.speaking = false, this.listening = false});

  @override
  State<Toolbar> createState() => _ToolbarState();
}

class _ToolbarState extends State<Toolbar> {
  @override
  void initState() {
    super.initState();
    widget.controller.onModifierChanged = () => setState(() {});
  }

  void send(String key) {
    widget.controller.sendSpecialKey(key);
    setState(() {});
  }

  Widget key(String label, VoidCallback onTap, {bool active = false, IconData? icon, bool pulse = false}) {
    return Expanded(
      child: _KeyButton(label: label, onTap: onTap, active: active, icon: icon, pulse: pulse),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: DeskconnTerminal.background,
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    key("ESC", () => send("\x1b")),
                    key("/", () => send("/")),
                    key("DEL", () => widget.controller.sendDel()),
                    key("HOME", () => widget.controller.sendHome()),
                    key("↑", () => widget.controller.sendArrowUp(), icon: Icons.arrow_upward),
                    key("END", () => widget.controller.sendEnd()),
                    widget.onSpeak == null
                        ? key("PGUP", () => send("\x1b[5~"))
                        : key(
                            "Speak",
                            widget.onSpeak!,
                            icon: widget.listening ? Icons.mic_rounded : Icons.mic_none_rounded,
                            active: widget.speaking,
                            pulse: widget.listening,
                          ),
                  ],
                ),
                Row(
                  children: [
                    key("TAB", () => widget.controller.sendTab()),
                    key(
                      "CTRL",
                      () => setState(() => widget.controller.ctrl = !widget.controller.ctrl),
                      active: widget.controller.ctrl,
                    ),
                    key(
                      "ALT",
                      () => setState(() => widget.controller.alt = !widget.controller.alt),
                      active: widget.controller.alt,
                    ),
                    key("←", () => widget.controller.sendArrowLeft(), icon: Icons.arrow_back),
                    key("↓", () => widget.controller.sendArrowDown(), icon: Icons.arrow_downward),
                    key("→", () => widget.controller.sendArrowRight(), icon: Icons.arrow_forward),
                    key("PGDN", () => send("\x1b[6~")),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _KeyButton extends StatefulWidget {
  final String label;
  final VoidCallback onTap;
  final bool active;
  final IconData? icon;

  /// Pulses the icon, for the mic key while the phone is listening.
  final bool pulse;

  const _KeyButton({required this.label, required this.onTap, this.active = false, this.icon, this.pulse = false});

  @override
  State<_KeyButton> createState() => _KeyButtonState();
}

class _KeyButtonState extends State<_KeyButton> with SingleTickerProviderStateMixin {
  bool _pressed = false;
  AnimationController? _pulse;

  @override
  void initState() {
    super.initState();
    _syncPulse();
  }

  @override
  void didUpdateWidget(_KeyButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pulse != widget.pulse) _syncPulse();
  }

  void _syncPulse() {
    if (widget.pulse) {
      (_pulse ??= AnimationController(vsync: this, duration: const Duration(milliseconds: 700))).repeat(reverse: true);
    } else {
      _pulse?.stop();
      _pulse?.value = 0;
    }
  }

  @override
  void dispose() {
    _pulse?.dispose();
    super.dispose();
  }

  Color get _bgColor {
    if (widget.active) return _pressed ? DeskconnTerminal.keyActivePressed : DeskconnTerminal.keyActive;
    return _pressed ? DeskconnTerminal.keyIdlePressed : DeskconnTerminal.keyIdle;
  }

  Color get _textColor => widget.active ? DeskconnTerminal.keyTextActive : DeskconnTerminal.keyTextIdle;

  static const double _iconSize = 16;

  Widget _pulsing(Widget icon) {
    final pulse = _pulse;
    if (pulse == null || !widget.pulse) return icon;
    return ScaleTransition(
      scale: Tween(begin: 1.0, end: 1.3).animate(CurvedAnimation(parent: pulse, curve: Curves.easeInOut)),
      child: FadeTransition(opacity: Tween(begin: 1.0, end: 0.55).animate(pulse), child: icon),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (_) {
        HapticFeedback.selectionClick();
        setState(() => _pressed = true);
      },
      onTapUp: (_) {
        setState(() => _pressed = false);
        widget.onTap();
      },
      onTapCancel: () => setState(() => _pressed = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 60),
        margin: const EdgeInsets.all(2),
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(color: _bgColor, borderRadius: BorderRadius.circular(6)),
        child: Center(
          child: widget.icon == null
              ? Text(widget.label, style: DeskconnText.label.copyWith(color: _textColor))
              : Stack(
                  alignment: Alignment.center,
                  children: [
                    ExcludeSemantics(
                      child: Opacity(opacity: 0, child: Text(widget.label, style: DeskconnText.label)),
                    ),
                    _pulsing(
                      Icon(
                        widget.icon,
                        size: MediaQuery.textScalerOf(context).scale(_iconSize),
                        color: _textColor,
                        semanticLabel: widget.label,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
