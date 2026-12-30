import 'package:material_ui/material_ui.dart';
import 'package:segno/common/focus_ring.dart';

/// Lets the console's knob land on [child], a control that handles its own
/// touches: a turn reaches it and marks it with a [FocusRing], and a press
/// runs [onPress].
///
/// It leaves the keyboard's Enter and Space to whatever is above it, so on a
/// page that types they keep their own meaning.
class KnobTarget extends StatelessWidget {
  /// Creates a [KnobTarget] around [child].
  const new({
    required this.onPress,
    required this.child,
    this.radius = 12,
    this.gap = const EdgeInsets.all(1),
    super.key,
  });

  /// What a press of the knob does: the same as a tap.
  final VoidCallback onPress;

  /// The control.
  final Widget child;

  /// The control's corner radius, which the ring follows.
  final double radius;

  /// The space between the control and the ring.
  final EdgeInsets gap;

  @override
  Widget build(BuildContext context) => Actions(
    actions: {
      ActivateIntent: CallbackAction<ActivateIntent>(
        onInvoke: (_) => onPress(),
      ),
    },
    child: Focus(
      child: FocusRing(radius: radius, gap: gap, child: child),
    ),
  );
}
