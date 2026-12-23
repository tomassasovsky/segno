import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart';
import 'package:segno/theme/stage_palette.dart';

/// A [FocusableTapTarget] with the console's touch feedback (brief rule
/// 10): no ripple. On touch-down a control dims its content to 40 % at
/// once, as CupertinoButton does, and a [row] lays a grey highlight over
/// itself instead; either eases back over 150 ms when the finger lifts.
class StageTap extends StatefulWidget {
  /// Creates a [StageTap].
  const new({
    required this.onTap,
    required this.child,
    this.semanticLabel,
    this.selected,
    this.borderRadius = 6,
    this.row = false,
    super.key,
  });

  /// What a tap does; null makes it inert.
  final VoidCallback? onTap;

  /// The control.
  final Widget child;

  /// What a screen reader calls it.
  final String? semanticLabel;

  /// Whether it is the chosen one of a set.
  final bool? selected;

  /// Its corner radius, for the focus ring and the highlight.
  final double borderRadius;

  /// Whether it is a list row, which highlights grey rather than dimming.
  final bool row;

  @override
  State<StageTap> createState() => _StageTapState();
}

class _StageTapState extends State<StageTap> {
  bool _down = false;

  void _press(bool down) {
    if (!mounted || widget.onTap == null || down == _down) return;
    setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) {
    // Pressing shows at once; letting go eases back.
    final back = _down ? Duration.zero : const Duration(milliseconds: 150);
    return Listener(
      onPointerDown: (_) => _press(true),
      onPointerUp: (_) => _press(false),
      onPointerCancel: (_) => _press(false),
      child: FocusableTapTarget(
        onTap: widget.onTap,
        semanticLabel: widget.semanticLabel,
        selected: widget.selected,
        borderRadius: widget.borderRadius,
        child: widget.row
            ? Stack(
                children: [
                  widget.child,
                  Positioned.fill(
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: _down ? 1 : 0,
                        duration: back,
                        curve: Curves.easeOut,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: context.stagePalette.rowPressed,
                            borderRadius: BorderRadius.circular(
                              widget.borderRadius,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              )
            : AnimatedOpacity(
                opacity: _down ? 0.4 : 1,
                duration: back,
                curve: Curves.easeOut,
                child: widget.child,
              ),
      ),
    );
  }
}
