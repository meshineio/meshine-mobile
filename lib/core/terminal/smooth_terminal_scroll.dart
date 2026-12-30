import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:ghostty_dart_xterm/xterm.dart';

/// Scrolls a terminal's scrollback by pixels under a finger, where [TerminalView] moves by whole rows.
///
/// The terminal itself still scrolls by rows. While it moves, the view shows one more row above the
/// top edge and draws the grid lower by the part of a row left over. It always comes to rest on a
/// whole row, with its usual layout.
///
/// A program that takes the scroll (mouse tracking or the alternate screen) gets it from
/// [TerminalView] as before.
class SmoothTerminalScroll extends StatefulWidget {
  const SmoothTerminalScroll({
    super.key,
    required this.terminal,
    required this.viewKey,
    required this.scrollController,
    required this.fontSize,
    required this.onScroll,
    required this.builder,
  });

  final Terminal terminal;
  final GlobalKey<TerminalViewState> viewKey;

  /// The controller of the [TerminalView] that [builder] returns.
  final ScrollController scrollController;

  /// A change ends the scroll, because the grid needs a new size.
  final double fontSize;

  /// Called when the text moved, even by less than a row.
  final VoidCallback onScroll;

  /// Builds the [TerminalView] with the given padding and `autoResize`.
  final Widget Function(EdgeInsets padding, bool autoResize) builder;

  @override
  State<SmoothTerminalScroll> createState() => _SmoothTerminalScrollState();
}

class _SmoothTerminalScrollState extends State<SmoothTerminalScroll> with SingleTickerProviderStateMixin {
  static const _settleDuration = Duration(milliseconds: 120);

  /// The view's scrollbar keeps its own drags.
  static const _scrollbarWidth = 6.0;

  late final AnimationController _animation = AnimationController.unbounded(vsync: this)..addListener(_onTick);

  bool _moving = false;

  /// How far below its place the grid is drawn, from 0 to less than a row.
  double _shift = 0;

  /// [_shift] as last built, in whole device pixels. Several moves can come before the next frame.
  double _builtShift = 0;

  /// The size the view was last built for.
  Size? _size;

  double _lastValue = 0;

  /// Stretches a fling a little, so that it ends on a whole row.
  double _flingScale = 1;

  double get _rowHeight => widget.viewKey.currentState?.renderTerminal.cellSize.height ?? 0;

  /// Whether a scroll moves the scrollback, and not a program.
  bool get _scrollsLocally {
    final terminal = widget.terminal;
    return terminal.mouseMode == MouseMode.none &&
        !terminal.isUsingAltBuffer &&
        terminal.buffer.height > terminal.viewHeight;
  }

  /// The row at the top of the grid. The scroll controller only learns of new output after a frame.
  int get _topRow {
    final firstRow = widget.viewKey.currentState!.renderTerminal.getOffset(const CellOffset(0, 0)).dy;
    return ((MediaQuery.paddingOf(context).top + _builtShift - firstRow) / _rowHeight).round();
  }

  @override
  void initState() {
    super.initState();
    widget.terminal.addListener(_onTerminalChanged);
  }

  @override
  void didUpdateWidget(SmoothTerminalScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.terminal, widget.terminal)) {
      oldWidget.terminal.removeListener(_onTerminalChanged);
      widget.terminal.addListener(_onTerminalChanged);
      _reset();
    } else if (oldWidget.fontSize != widget.fontSize) {
      _reset();
    }
  }

  @override
  void dispose() {
    widget.terminal.removeListener(_onTerminalChanged);
    _animation.dispose();
    super.dispose();
  }

  void _onTerminalChanged() {
    if (_moving && !_scrollsLocally) _stop();
  }

  /// Puts the grid back in its place at once.
  void _reset() {
    _animation.stop();
    _moving = false;
    _shift = 0;
  }

  void _stop() {
    if (!_moving) return;
    setState(_reset);
    widget.onScroll();
  }

  /// Moves the text by [delta] pixels, positive towards newer output. Returns whether it could.
  bool _scrollBy(double delta) {
    final height = _rowHeight;
    if (height <= 0 || !_scrollsLocally || !widget.scrollController.hasClients) {
      _stop();
      return false;
    }
    final top = _topRow;
    final lastRow = widget.terminal.buffer.height - widget.terminal.viewHeight;
    final from = top * height - _shift;
    final to = (from + delta).clamp(0.0, lastRow * height);
    // The row above the grid fills the gap that the shift leaves.
    final row = (to / height - 1e-6).ceil();
    if (row != top) widget.scrollController.jumpTo(row * height);
    setState(() {
      _moving = true;
      _shift = (row * height - to).clamp(0.0, height);
    });
    widget.onScroll();
    return to != from;
  }

  void _onDragUpdate(DragUpdateDetails details) => _scrollBy(-details.delta.dy);

  void _onDragEnd(DragEndDetails details) {
    if (!_moving) return;
    final physics = ScrollConfiguration.of(context).getScrollPhysics(context);
    final simulation = physics.createBallisticSimulation(
      FixedScrollMetrics(
        minScrollExtent: double.negativeInfinity,
        maxScrollExtent: double.infinity,
        pixels: 0,
        viewportDimension: context.size!.height,
        axisDirection: AxisDirection.down,
        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      ),
      -(details.primaryVelocity ?? 0),
    );
    final distance = simulation?.x(double.infinity) ?? 0;
    final height = _rowHeight;
    if (simulation == null || !distance.isFinite || distance.abs() < height) return _settle();
    final end = ((distance - _shift) / height).round() * height + _shift;
    _flingScale = end / distance;
    _lastValue = 0;
    _animation.animateWith(simulation).whenComplete(_land);
  }

  /// The distance to the nearest whole row.
  double get _toNearestRow => _shift > _rowHeight / 2 ? _shift - _rowHeight : _shift;

  void _land() {
    if (!_moving) return;
    _scrollBy(_toNearestRow);
    _stop();
  }

  /// Glides to the nearest whole row.
  void _settle() {
    if (!_moving) return;
    final target = _toNearestRow;
    if (target.abs() < 0.01) return _land();
    _flingScale = 1;
    _lastValue = 0;
    _animation
      ..value = 0
      ..animateTo(target, duration: _settleDuration, curve: Curves.easeOut).whenComplete(_land);
  }

  void _onTick() {
    final delta = (_animation.value - _lastValue) * _flingScale;
    _lastValue = _animation.value;
    if (!_moving || delta == 0) return;
    final position = widget.scrollController.position;
    // Typing goes to the newest output, and ends the scroll.
    final jumpedToEnd =
        position.pixels < position.maxScrollExtent &&
        _topRow >= widget.terminal.buffer.height - widget.terminal.viewHeight;
    if (jumpedToEnd) return _stop();
    if (!_scrollBy(delta)) _stop();
  }

  void _onPointerDown(PointerDownEvent event) {
    if (!_animation.isAnimating) return;
    // The scrollbar takes over from here.
    if (event.localPosition.dx >= context.size!.width - _scrollbarWidth) return _stop();
    _animation.stop();
  }

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    final physics = behavior.getScrollPhysics(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        // The keyboard or a rotation needs a new grid: fit it now.
        if (_moving && _size != size) {
          _reset();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.onScroll();
          });
        }
        _size = size;
        return Listener(
          onPointerDown: _onPointerDown,
          child: Stack(
            children: [
              Positioned.fill(child: widget.builder(_padding(size), !_moving)),
              // Over the view, to win the drag from the view's own recognizer.
              Positioned.fill(
                right: _scrollbarWidth,
                child: RawGestureDetector(
                  // A touch that stops a fling does nothing else, as in a list.
                  behavior: _animation.isAnimating ? HitTestBehavior.opaque : HitTestBehavior.translucent,
                  gestures: {
                    _ScrollbackDragRecognizer: GestureRecognizerFactoryWithHandlers<_ScrollbackDragRecognizer>(
                      () => _ScrollbackDragRecognizer(() => _scrollsLocally),
                      (recognizer) => recognizer
                        ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context)
                        ..dragStartBehavior = DragStartBehavior.down
                        ..minFlingDistance = physics.minFlingDistance
                        ..minFlingVelocity = physics.minFlingVelocity
                        ..maxFlingVelocity = physics.maxFlingVelocity
                        ..velocityTrackerBuilder = behavior.velocityTrackerBuilder(context)
                        ..onUpdate = _onDragUpdate
                        ..onEnd = _onDragEnd
                        ..onCancel = _settle,
                    ),
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Room for exactly one row above the grid while it moves, most of it outside the view.
  EdgeInsets _padding(Size size) {
    final height = _rowHeight;
    if (!_moving || height <= 0) {
      _builtShift = 0;
      return EdgeInsets.zero;
    }
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final shift = _builtShift = (_shift * ratio).round() / ratio;
    final left = size.height - MediaQuery.paddingOf(context).vertical - widget.terminal.viewHeight * height;
    return EdgeInsets.only(top: shift - height, bottom: left - shift);
  }
}

class _ScrollbackDragRecognizer extends VerticalDragGestureRecognizer {
  _ScrollbackDragRecognizer(this.scrollsLocally)
    : super(
        supportedDevices: const {
          PointerDeviceKind.touch,
          PointerDeviceKind.stylus,
          PointerDeviceKind.invertedStylus,
          PointerDeviceKind.unknown,
        },
      );

  final bool Function() scrollsLocally;

  @override
  bool isPointerAllowed(PointerEvent event) => scrollsLocally() && super.isPointerAllowed(event);
}
