import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Makes a stepper button repeat while it is held: one step on a tap, and
/// while held one more every [repeatEvery] after [repeatDelay]. The encoder's
/// press steps once.
class HoldToRepeat extends StatefulWidget {
  /// Creates a [HoldToRepeat].
  const new({
    required this.onStep,
    required this.builder,
    this.refusal,
    super.key,
  });

  /// How long a hold waits before it repeats.
  static const Duration repeatDelay = Duration(milliseconds: 400);

  /// How often a hold repeats.
  static const Duration repeatEvery = Duration(milliseconds: 100);

  /// One step; null while the value cannot move that way.
  final VoidCallback? onStep;

  /// Identifies the last step's refusal, or null when it was not refused. A
  /// new one ends the hold in progress.
  final Object? refusal;

  /// Builds the button, which calls `onTap` when it is tapped or activated;
  /// null while [onStep] is.
  final Widget Function(BuildContext context, VoidCallback? onTap) builder;

  @override
  State<HoldToRepeat> createState() => _HoldToRepeatState();
}

class _HoldToRepeatState extends State<HoldToRepeat> {
  Timer? _hold;

  /// The finger holding the button. Any other that touches it is ignored.
  int? _pointer;

  /// Whether the hold in progress has stepped, so its release adds no step.
  bool _repeated = false;

  void _down(PointerDownEvent event) {
    if (_pointer != null) return;
    _pointer = event.pointer;
    _repeated = false;
    _hold?.cancel();
    if (widget.onStep == null) return;
    _hold = Timer(HoldToRepeat.repeatDelay, () {
      _repeat();
      _hold = Timer.periodic(HoldToRepeat.repeatEvery, (_) => _repeat());
    });
  }

  void _repeat() {
    final step = widget.onStep;
    if (!mounted || step == null || _scrolling) return _stop();
    _repeated = true;
    step();
  }

  /// Whether the finger is scrolling the page the button sits on, which has
  /// taken its tap.
  bool get _scrolling =>
      Scrollable.maybeOf(context)?.position.isScrollingNotifier.value ?? false;

  void _stop() {
    _hold?.cancel();
    _hold = null;
  }

  /// The release. The tap it makes, if it makes one, runs later in this
  /// same pointer event, and reads [_repeated]; after it the hold is over,
  /// so the encoder's next press steps.
  void _up(PointerUpEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    _stop();
    if (_repeated) scheduleMicrotask(() => _repeated = false);
  }

  /// A cancelled touch makes no tap.
  void _cancel(PointerCancelEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    _stop();
    _repeated = false;
  }

  /// A finger that slides off the button ends the hold.
  void _move(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    final box = context.findRenderObject();
    if (box is RenderBox &&
        !(Offset.zero & box.size).contains(event.localPosition)) {
      _stop();
    }
  }

  /// The tap that ends a touch, or the encoder's press.
  void _tap() {
    if (_repeated) {
      _repeated = false;
      return;
    }
    widget.onStep?.call();
  }

  @override
  void didUpdateWidget(HoldToRepeat oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A lock, the range's end or a refusal that lands mid-hold ends it.
    final refused =
        widget.refusal != null && widget.refusal != oldWidget.refusal;
    if (widget.onStep == null || refused) _stop();
  }

  @override
  void dispose() {
    _hold?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _down,
    onPointerMove: _move,
    onPointerUp: _up,
    onPointerCancel: _cancel,
    child: widget.builder(context, widget.onStep == null ? null : _tap),
  );
}
