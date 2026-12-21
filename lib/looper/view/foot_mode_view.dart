import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_fade_view.dart';
import 'package:segno/looper/view/foot_mixer_view.dart';
import 'package:segno/looper/view/foot_peel_view.dart';
import 'package:segno/looper/view/foot_reverse_view.dart';

/// Whether [mode] draws its view inside the stage's columns, under the band.
bool footModeOnStage(InteractionMode mode) => switch (mode) {
  InteractionMode.mixer ||
  InteractionMode.fade ||
  InteractionMode.reverse ||
  InteractionMode.peel => true,
  _ => false,
};

/// The stage under the band: the [tracks] run in Tracks, or the foot mode's
/// view inside the columns. A mode change cross-fades the two in 120 ms
/// (`Motion`, pages swap with a short fade); with reduced motion it cuts.
class FootModeSwitch extends StatelessWidget {
  /// Creates a [FootModeSwitch].
  const new({required this.mode, required this.tracks, super.key});

  /// The foot mode.
  final InteractionMode mode;

  /// The Tracks run.
  final Widget tracks;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final onStage = footModeOnStage(mode);
    return AnimatedSwitcher(
      duration: Duration(milliseconds: reduced ? 0 : 120),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeOut,
      child: KeyedSubtree(
        key: ValueKey(onStage ? mode : null),
        child: onStage ? FootModeView(mode: mode) : tracks,
      ),
    );
  }
}

/// [mode]'s view inside the stage's columns.
class FootModeView extends StatelessWidget {
  /// Creates a [FootModeView].
  const new({required this.mode, super.key});

  /// The foot mode.
  final InteractionMode mode;

  @override
  Widget build(BuildContext context) => switch (mode) {
    InteractionMode.mixer => const FootMixerView(),
    InteractionMode.fade => const FootFadeView(),
    InteractionMode.reverse => const FootReverseView(),
    InteractionMode.peel => const FootPeelView(),
    _ => const SizedBox.shrink(),
  };
}
