import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/app_text.dart';

/// A label that changes in place, for a control whose wording changes
/// (`Mute` to `Unmute`): one control, never two swapped. Its width eases to
/// the new label's over [duration], anchored at [alignment]'s side; the old
/// label fades out over the first half and the new one fades in over the
/// second, so the two never show at once. With reduced motion the width
/// jumps and the labels still hand over by fading.
class MorphingLabel extends StatefulWidget {
  /// Creates a [MorphingLabel].
  const new({
    required this.text,
    required this.style,
    this.alignment = AlignmentDirectional.centerEnd,
    super.key,
  });

  /// The label.
  final String text;

  /// Its style.
  final TextStyle style;

  /// The side the label is anchored to while its width changes.
  final AlignmentDirectional alignment;

  /// How long a change takes.
  static const Duration duration = Duration(milliseconds: 160);

  @override
  State<MorphingLabel> createState() => _MorphingLabelState();
}

class _MorphingLabelState extends State<MorphingLabel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _change = AnimationController(
    vsync: this,
    duration: MorphingLabel.duration,
    value: 1,
  );
  String? _previous;

  @override
  void didUpdateWidget(MorphingLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _previous = oldWidget.text;
      _change.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _change.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final label = AnimatedBuilder(
      animation: _change,
      builder: (context, _) {
        final t = _change.value;
        final previous = _previous;
        final fadingOut = t < 0.5 && previous != null;
        return Stack(
          clipBehavior: Clip.none,
          alignment: widget.alignment,
          children: [
            // The new label sets the size; it waits out the first half.
            Opacity(
              opacity: fadingOut
                  ? 0
                  : _secondHalf(t, settled: previous == null),
              child: AppText(widget.text, maxLines: 1, style: widget.style),
            ),
            if (fadingOut)
              PositionedDirectional(
                end: widget.alignment == AlignmentDirectional.centerEnd
                    ? 0
                    : null,
                start: widget.alignment == AlignmentDirectional.centerEnd
                    ? null
                    : 0,
                child: Opacity(
                  opacity: 1 - Curves.easeOut.transform(t * 2),
                  child: AppText(
                    previous,
                    maxLines: 1,
                    softWrap: false,
                    style: widget.style,
                  ),
                ),
              ),
          ],
        );
      },
    );
    if (still) return label;
    return AnimatedSize(
      duration: MorphingLabel.duration,
      curve: Curves.easeOut,
      alignment: widget.alignment,
      // Words wider than the easing width run into the control's padding
      // rather than being cut at the label's edge; the control clips at
      // its own border.
      clipBehavior: Clip.none,
      child: label,
    );
  }

  /// The new label's opacity over the second half of a change.
  static double _secondHalf(double t, {required bool settled}) =>
      settled ? 1 : Curves.easeOut.transform(((t - 0.5) * 2).clamp(0, 1));
}
