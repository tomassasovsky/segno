import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_backing_view.dart';
import 'package:segno/looper/view/foot_bounce_view.dart';
import 'package:segno/looper/view/foot_custom_view.dart';
import 'package:segno/looper/view/foot_fade_view.dart';
import 'package:segno/looper/view/foot_fx_view.dart';
import 'package:segno/looper/view/foot_length_view.dart';
import 'package:segno/looper/view/foot_mixer_view.dart';
import 'package:segno/looper/view/foot_peel_view.dart';
import 'package:segno/looper/view/foot_quantize_view.dart';
import 'package:segno/looper/view/foot_reverse_view.dart';
import 'package:segno/looper/view/foot_sessions_view.dart';
import 'package:segno/looper/view/foot_speed_view.dart';
import 'package:segno/looper/view/foot_tempo_view.dart';
import 'package:segno/looper/view/foot_transpose_view.dart';
import 'package:segno/tuner/view/foot_tuner_view.dart';

/// The stage under the band, filling the rest of its column: the [tracks]
/// run in Record and Mute, or the foot mode's view inside the columns. A mode
/// change cross-fades the two in 120 ms (`Motion`, pages swap with a short
/// fade); with reduced motion it cuts.
class FootModeSwitch extends StatelessWidget {
  /// Creates a [FootModeSwitch].
  const new(this.tracks, {super.key});

  /// The Tracks run.
  final Widget tracks;

  @override
  Widget build(BuildContext context) {
    final mode = context.select<ControlCubit, InteractionMode>(
      (cubit) => cubit.state.mode,
    );
    final reduced = MediaQuery.disableAnimationsOf(context);
    final footMode = !mode.isPlateState;
    return Expanded(
      child: AnimatedSwitcher(
        duration: Duration(milliseconds: reduced ? 0 : 120),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeOut,
        child: KeyedSubtree(
          key: ValueKey(footMode ? mode : null),
          child: footMode ? FootModeView(mode: mode) : tracks,
        ),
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
    InteractionMode.speed => const FootSpeedView(),
    InteractionMode.transpose => const FootTransposeView(),
    InteractionMode.quantize => const FootQuantizeView(),
    InteractionMode.tempo => const FootTempoView(),
    InteractionMode.peel => const FootPeelView(),
    InteractionMode.multiply ||
    InteractionMode.divide => const FootLengthView(),
    InteractionMode.fx => const FootFxView(),
    InteractionMode.bounce => const FootBounceView(),
    InteractionMode.backing => const FootBackingView(),
    InteractionMode.custom => const FootCustomView(),
    InteractionMode.sessions => const FootSessionsView(),
    InteractionMode.tuner => const FootTunerView(),
    // The track columns themselves.
    InteractionMode.record || InteractionMode.mute => const SizedBox.shrink(),
  };
}
