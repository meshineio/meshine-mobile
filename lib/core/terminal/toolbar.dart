import 'dart:async';

import 'package:deskconn_mobile_app/theme/terminal_colors.dart';
import 'package:deskconn_mobile_app/theme/type_scale.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import 'toolbar_layout.dart';

class Toolbar extends StatefulWidget {
  final dynamic controller;

  /// Opens or closes the speech box.
  final VoidCallback? onSpeak;

  /// Whether the speech box is open, which lights the mic key.
  final bool speaking;

  /// Whether the phone is listening, which also makes the mic key pulse.
  final bool listening;

  /// Opens the sheet to attach a file.
  final VoidCallback? onAttach;

  final bool shown;

  /// Whether there is room for the third row, such as not in a split screen with the keyboard open.
  final bool roomy;

  const Toolbar({
    super.key,
    required this.controller,
    this.onAttach,
    this.onSpeak,
    this.speaking = false,
    this.listening = false,
    this.shown = true,
    this.roomy = true,
  });

  @override
  State<Toolbar> createState() => _ToolbarState();
}

class _ToolbarState extends State<Toolbar> {
  static const _layoutNames = {
    ToolbarLayout.compact: 'Compact',
    ToolbarLayout.standard: 'Standard',
    ToolbarLayout.extended: 'Extended',
  };

  static final _menuHeight = _layoutNames.length * kMinInteractiveDimension + 16;

  final _setting = ToolbarLayoutSetting.instance;
  final _layoutKey = GlobalKey();

  /// Where the fingers that may still swipe came down. One whose key repeats no longer does.
  final Map<int, Offset> _swipes = {};

  @override
  void initState() {
    super.initState();
    widget.controller.onModifierChanged = () => setState(() {});
    _setting.addListener(_onLayoutChanged);
    _clearHiddenAlt();
    unawaited(_setting.load());
  }

  @override
  void dispose() {
    _setting.removeListener(_onLayoutChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(Toolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _clearHiddenAlt();
  }

  bool get _hasExtraRow => widget.roomy && _setting.layout == ToolbarLayout.extended;

  void _onLayoutChanged() => setState(_clearHiddenAlt);

  void _clearHiddenAlt() {
    if (!_hasExtraRow) widget.controller.alt = false;
  }

  void send(String key) {
    widget.controller.sendSpecialKey(key);
    setState(() {});
  }

  void _type(String character) => widget.controller.sendTyped(character);

  void _onPointerMove(PointerMoveEvent event) {
    final start = _swipes[event.pointer];
    if (start == null) return;
    final moved = event.position - start;
    if (moved.dy.abs() <= kTouchSlop || moved.dy.abs() < moved.dx.abs()) return;
    _swipes.remove(event.pointer);
    _setting.step(moved.dy < 0 ? 1 : -1);
  }

  Future<void> _chooseLayout() async {
    final button = _layoutKey.currentContext?.findRenderObject() as RenderBox?;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (button == null || overlay == null) return;
    unawaited(HapticFeedback.selectionClick());
    final area = button.localToGlobal(Offset.zero, ancestor: overlay) & button.size;
    final above = Rect.fromLTWH(area.left, area.top - _menuHeight, area.width, 0);
    final chosen = await showMenu<ToolbarLayout>(
      context: context,
      // Above the control, as the keyboard may cover the screen below it.
      position: RelativeRect.fromRect(above, Offset.zero & overlay.size),
      // The terminal keeps its focus, and the keyboard stays open.
      requestFocus: false,
      items: [
        for (final MapEntry(key: layout, value: name) in _layoutNames.entries)
          PopupMenuItem(
            value: layout,
            child: Semantics(
              selected: layout == _setting.layout,
              child: Row(
                children: [
                  Icon(layout == _setting.layout ? Icons.check : null, size: 20),
                  const SizedBox(width: 12),
                  Text(name),
                ],
              ),
            ),
          ),
      ],
    );
    if (chosen != null) _setting.choose(chosen);
  }

  Widget key(
    String label,
    VoidCallback onTap, {
    bool active = false,
    IconData? icon,
    bool pulse = false,
    bool repeats = false,
  }) {
    return Expanded(
      child: _KeyButton(
        label: label,
        onTap: onTap,
        active: active,
        icon: icon,
        pulse: pulse,
        startRepeat: repeats ? () => widget.controller.startRepeat() : null,
        shown: widget.shown,
        takeRepeat: repeats ? () => widget.controller.takeRepeat() : null,
        onHold: repeats ? _swipes.remove : null,
      ),
    );
  }

  Widget _esc() => key('ESC', () => send('\x1b'));
  Widget _slash() => key('/', () => _type('/'));
  Widget _tab() => key('TAB', () => widget.controller.sendTab());

  Widget _ctrl() => key(
    'CTRL',
    () => setState(() => widget.controller.ctrl = !widget.controller.ctrl),
    active: widget.controller.ctrl,
  );

  Widget _alt() =>
      key('ALT', () => setState(() => widget.controller.alt = !widget.controller.alt), active: widget.controller.alt);

  Widget _mic() => switch (widget.onSpeak) {
    null => const Expanded(child: SizedBox()),
    final onSpeak => key(
      'Speak',
      onSpeak,
      icon: widget.listening ? Icons.mic_rounded : Icons.mic_none_rounded,
      active: widget.speaking,
      pulse: widget.listening,
    ),
  };

  Widget _attach() => switch (widget.onAttach) {
    null => const Expanded(child: SizedBox()),
    final onAttach => key('Attach file', onAttach, icon: Icons.attach_file),
  };

  Widget _layoutControl() {
    final layout = _setting.layout;
    return Expanded(
      key: _layoutKey,
      child: MergeSemantics(
        child: Semantics(
          button: true,
          customSemanticsActions: {
            for (final MapEntry(key: other, value: name) in _layoutNames.entries)
              if (other != layout) CustomSemanticsAction(label: '$name keys'): () => _setting.choose(other),
          },
          child: _KeyButton(
            label: layout == ToolbarLayout.compact ? 'Show more keys' : 'Show one row of keys',
            onTap: _setting.toggle,
            onLongPress: _chooseLayout,
            icon: layout == ToolbarLayout.extended ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_up,
            shown: widget.shown,
          ),
        ),
      ),
    );
  }

  List<Widget> _rows() => [
    if (_setting.layout == ToolbarLayout.compact)
      Row(
        key: const ValueKey('compact'),
        children: [_esc(), _tab(), _ctrl(), _slash(), _mic(), _attach(), _layoutControl()],
      )
    else ...[
      if (_hasExtraRow)
        Row(
          key: const ValueKey('extra'),
          children: [
            _alt(),
            key('DEL', () => widget.controller.sendDel()),
            key('HOME', () => widget.controller.sendHome()),
            key('END', () => widget.controller.sendEnd()),
            key('PGUP', () => send('\x1b[5~'), repeats: true),
            key('PGDN', () => send('\x1b[6~'), repeats: true),
            key('INS', () => send('\x1b[2~')),
          ],
        ),
      Row(
        key: const ValueKey('upper'),
        children: [
          _esc(),
          _slash(),
          key('-', () => _type('-')),
          key('~', () => _type('~')),
          key('↑', () => widget.controller.sendArrowUp(), icon: Icons.arrow_upward, repeats: true),
          _mic(),
          _attach(),
        ],
      ),
      Row(
        key: const ValueKey('lower'),
        children: [
          _tab(),
          _ctrl(),
          key('|', () => _type('|')),
          key('←', () => widget.controller.sendArrowLeft(), icon: Icons.arrow_back, repeats: true),
          key('↓', () => widget.controller.sendArrowDown(), icon: Icons.arrow_downward, repeats: true),
          key('→', () => widget.controller.sendArrowRight(), icon: Icons.arrow_forward, repeats: true),
          _layoutControl(),
        ],
      ),
    ],
  ];

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) => _swipes[event.pointer] = event.position,
      onPointerMove: _onPointerMove,
      onPointerUp: (event) => _swipes.remove(event.pointer),
      onPointerCancel: (event) => _swipes.remove(event.pointer),
      child: Container(
        color: DeskconnTerminal.background,
        child: Column(mainAxisSize: MainAxisSize.min, children: _rows()),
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

  final VoidCallback? startRepeat;
  final bool Function()? takeRepeat;

  /// Told which finger a repeating key starts sending for.
  final void Function(int pointer)? onHold;
  final VoidCallback? onLongPress;
  final bool shown;

  const _KeyButton({
    required this.label,
    required this.onTap,
    this.active = false,
    this.icon,
    this.pulse = false,
    this.startRepeat,
    this.takeRepeat,
    this.onHold,
    this.onLongPress,
    this.shown = true,
  });

  @override
  State<_KeyButton> createState() => _KeyButtonState();
}

class _KeyButtonState extends State<_KeyButton> with SingleTickerProviderStateMixin {
  /// How long a finger rests on a repeating key before it sends, in case it is swiping.
  static const _sendDelay = Duration(milliseconds: 80);
  static const _stillness = 2.0;
  static const _repeatDelay = Duration(milliseconds: 400);
  static const _repeatInterval = Duration(milliseconds: 50);

  bool _pressed = false;
  Timer? _repeat;
  int? _pointer;
  AnimationController? _pulse;

  bool get _repeats => widget.takeRepeat != null;

  void _press() {
    HapticFeedback.selectionClick();
    setState(() => _pressed = true);
  }

  Offset _downAt = Offset.zero;
  Offset _at = Offset.zero;
  bool _sent = false;

  void _onPointerDown(PointerDownEvent event) {
    if (_pointer != null) return;
    _pointer = event.pointer;
    _downAt = _at = event.localPosition;
    _press();
    _waitToSend();
  }

  void _waitToSend() {
    final before = _at.dy;
    _repeat = Timer(_sendDelay, () {
      // Still moving up or down: it may be swiping slowly.
      if ((_at.dy - before).abs() > _stillness) return _waitToSend();
      _sendFirst();
      _repeat = Timer(_repeatDelay - _sendDelay, () {
        _repeatOnce();
        _repeat = Timer.periodic(_repeatInterval, (_) => _repeatOnce());
      });
    });
  }

  void _sendFirst() {
    _sent = true;
    if (_pointer case final pointer?) widget.onHold?.call(pointer);
    widget.startRepeat?.call();
    widget.onTap();
  }

  void _stopRepeat() {
    _pointer = null;
    _repeat?.cancel();
    _repeat = null;
    _sent = false;
  }

  void _repeatOnce() {
    if (widget.takeRepeat?.call() ?? false) widget.onTap();
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    _at = event.localPosition;
    final swiping = !_sent && (_at - _downAt).dy.abs() > kTouchSlop;
    if (swiping || !(context.size?.contains(event.localPosition) ?? true)) _onPointerCancel(event);
  }

  void _onPointerUp(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (!_sent) _sendFirst();
    _onPointerCancel(event);
  }

  void _onPointerCancel(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _stopRepeat();
    _release();
  }

  void _release() => setState(() => _pressed = false);

  @override
  void initState() {
    super.initState();
    _syncPulse();
  }

  @override
  void didUpdateWidget(_KeyButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pulse != widget.pulse) _syncPulse();
    if (!widget.shown && _pointer != null) {
      _stopRepeat();
      _pressed = false;
    }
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
    _stopRepeat();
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
    final face = _face(context);
    if (_repeats) {
      return Semantics(
        onTap: widget.onTap,
        child: Listener(
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerUp,
          onPointerCancel: _onPointerCancel,
          child: GestureDetector(excludeFromSemantics: true, onTap: () {}, child: face),
        ),
      );
    }
    return GestureDetector(
      onTapDown: (_) => _press(),
      onTapUp: (_) {
        _release();
        widget.onTap();
      },
      onTapCancel: _release,
      onLongPress: widget.onLongPress,
      child: face,
    );
  }

  Widget _face(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 60),
      margin: const EdgeInsets.all(2),
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(color: _bgColor, borderRadius: BorderRadius.circular(6)),
      child: Center(
        child: widget.icon == null
            ? Stack(
                alignment: Alignment.center,
                children: [
                  // A line high whatever the label, which shrinks to fit the key.
                  const SizedBox(
                    width: double.infinity,
                    child: Text('', style: DeskconnText.label),
                  ),
                  Positioned.fill(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(widget.label, style: DeskconnText.label.copyWith(color: _textColor)),
                    ),
                  ),
                ],
              )
            : Stack(
                alignment: Alignment.center,
                children: [
                  ExcludeSemantics(
                    // One line, so a long label such as "Attach file" doesn't make the row taller.
                    child: Opacity(
                      opacity: 0,
                      child: Text(widget.label, maxLines: 1, softWrap: false, style: DeskconnText.label),
                    ),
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
    );
  }
}
