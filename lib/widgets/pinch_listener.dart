import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// Reports a two-finger or trackpad pinch as a scale relative to where the pinch started.
///
/// It watches raw pointers instead of joining the gesture arena, so one-finger
/// scrolling, taps and text selection in [child] keep working as before.
class PinchListener extends StatefulWidget {
  final VoidCallback onStart;
  final ValueChanged<double> onUpdate;
  final VoidCallback? onEnd;

  /// Whether a second finger takes both fingers from [child], so that a pinch doesn't also scroll it.
  final bool claimGesture;
  final Widget child;

  const PinchListener({
    super.key,
    required this.onStart,
    required this.onUpdate,
    this.onEnd,
    this.claimGesture = false,
    required this.child,
  });

  @override
  State<PinchListener> createState() => _PinchListenerState();
}

class _PinchListenerState extends State<PinchListener> {
  final Map<int, Offset> _pointers = {};
  double? _startDistance;

  bool _claimed = false;

  double get _distance {
    final points = _pointers.values.take(2).toList();
    return (points[0] - points[1]).distance;
  }

  /// Ends a drag or press that [PinchListener.child] won before the second finger came down.
  void _claim() {
    if (!_claimed) setState(() => _claimed = true);
    final pointers = _pointers.keys.toList();
    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final router = GestureBinding.instance.pointerRouter;
      for (final pointer in pointers) {
        router.route(PointerCancelEvent(pointer: pointer, position: _pointers[pointer] ?? Offset.zero));
      }
    });
  }

  void _start() {
    _startDistance = _distance;
    widget.onStart();
  }

  void _down(PointerDownEvent event) {
    _pointers[event.pointer] = event.position;
    if (_pointers.length < 2) return;
    if (_pointers.length == 2) _start();
    if (widget.claimGesture) _claim();
  }

  void _move(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.position;
    final start = _startDistance;
    if (start == null || start == 0 || _pointers.length < 2) return;
    widget.onUpdate(_distance / start);
  }

  void _up(PointerEvent event) {
    final measured = _pointers.keys.take(2).contains(event.pointer);
    _pointers.remove(event.pointer);
    if (_pointers.isEmpty && _claimed) setState(() => _claimed = false);
    if (_startDistance == null) return;
    if (_pointers.length < 2) {
      _startDistance = null;
      widget.onEnd?.call();
    } else if (measured) {
      // Another finger takes over: measure from where this pair is now.
      _start();
    }
  }

  @override
  Widget build(BuildContext context) {
    final listener = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: _up,
      onPointerCancel: _up,
      onPointerPanZoomStart: (_) => widget.onStart(),
      onPointerPanZoomUpdate: (event) => widget.onUpdate(event.scale),
      onPointerPanZoomEnd: (_) => widget.onEnd?.call(),
      child: widget.child,
    );
    if (!widget.claimGesture) return listener;
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: {
        _TwoFingerRecognizer: GestureRecognizerFactoryWithHandlers<_TwoFingerRecognizer>(
          _TwoFingerRecognizer.new,
          (_) {},
        ),
      },
      child: ScrollConfiguration(
        behavior: _claimed
            ? ScrollConfiguration.of(context).copyWith(physics: const _NoFlingPhysics())
            : ScrollConfiguration.of(context),
        child: listener,
      ),
    );
  }
}

class _NoFlingPhysics extends ScrollPhysics {
  const _NoFlingPhysics({super.parent});

  @override
  _NoFlingPhysics applyTo(ScrollPhysics? ancestor) => _NoFlingPhysics(parent: buildParent(ancestor));

  @override
  double get minFlingVelocity => double.infinity;

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) => null;
}

/// Wins the gesture arena as soon as a second finger is down, and never for one finger.
class _TwoFingerRecognizer extends OneSequenceGestureRecognizer {
  _TwoFingerRecognizer() : super(supportedDevices: const {PointerDeviceKind.touch});

  final Set<int> _pointers = {};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _pointers.add(event.pointer);
    if (_pointers.length >= 2) resolve(GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is! PointerUpEvent && event is! PointerCancelEvent) return;
    _pointers.remove(event.pointer);
    stopTrackingPointer(event.pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) => resolve(GestureDisposition.rejected);

  @override
  String get debugDescription => 'two fingers';
}
