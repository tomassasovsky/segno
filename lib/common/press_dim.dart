import 'package:material_ui/material_ui.dart';

/// Touch feedback for a control whose board draws no pressed fill, as
/// CupertinoButton gives it: the content dims to [pressedOpacity] the moment
/// a finger lands, and eases back over [release] when it lifts. No ripple.
///
/// It listens to the raw pointer, so it never takes part in the gesture
/// arena: the control's own tap and long press work as before.
class PressDim extends StatefulWidget {
  /// Creates a [PressDim].
  const new({required this.child, super.key});

  /// The control's content.
  final Widget child;

  /// The content's opacity while pressed.
  static const double pressedOpacity = 0.4;

  /// How long the content takes to come back after release.
  static const Duration release = Duration(milliseconds: 150);

  @override
  State<PressDim> createState() => _PressDimState();
}

class _PressDimState extends State<PressDim>
    with SingleTickerProviderStateMixin {
  late final AnimationController _opacity = AnimationController(
    vsync: this,
    duration: PressDim.release,
    lowerBound: PressDim.pressedOpacity,
    value: 1,
  );

  void _down(PointerDownEvent _) => _opacity.value = PressDim.pressedOpacity;

  void _up(PointerEvent _) => _opacity.animateTo(1, curve: Curves.easeOut);

  @override
  void dispose() {
    _opacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _down,
    onPointerUp: _up,
    onPointerCancel: _up,
    child: FadeTransition(opacity: _opacity, child: widget.child),
  );
}
