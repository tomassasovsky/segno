import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/beat_clock.dart';

/// Blinks [child] on the beat (`LOOK AND FEEL / Tokens`: "Waiting actions
/// blink on the beat, on half, off half"): fully drawn for each beat's
/// first half, a quarter bright for its second, on the [BeatClock]. Reduced
/// motion holds it steady, so the card's outline alone says it waits.
class QueuedBlink extends StatelessWidget {
  /// Creates a [QueuedBlink].
  const new({required this.child, super.key});

  /// What blinks.
  final Widget child;

  /// The opacity of a beat's second half.
  static const double offOpacity = 0.25;

  @override
  Widget build(BuildContext context) => BeatClock(
    builder: (context, beat) => AnimatedBuilder(
      animation: beat,
      builder: (context, child) =>
          Opacity(opacity: beat.value < 0.5 ? 1 : offOpacity, child: child),
      child: child,
    ),
  );
}
