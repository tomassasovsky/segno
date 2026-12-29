import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/hold_to_repeat.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/tempo_lock.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/model/tempo_step.dart';
import 'package:segno/looper/view/stage_panel.dart';

/// Minus or plus one BPM, on the band's tempo panel and in Setup > Loop. It
/// repeats while held, and is dimmed while the tempo is locked or at that end
/// of its range.
class TempoStepButton extends StatelessWidget {
  /// Creates a button that makes the tempo faster, or slower.
  const new({
    required this.faster,
    required this.onStep,
    required this.width,
    required this.height,
    required this.refusal,
    super.key,
  });

  /// Whether it adds.
  final bool faster;

  /// Told the BPM to add to the tempo.
  final ValueChanged<double> onStep;

  /// Its width.
  final double width;

  /// Its height.
  final double height;

  /// Changes when a step is refused, which ends the hold in progress.
  final Object refusal;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (min, max) = kTempoRange;
    final live = context.select<LooperBloc, bool>((bloc) {
      final bpm = liveTempoOf(bloc.state);
      return !tempoLocked(bloc.state) &&
          (faster ? bpm < max : bpm <= 0 || bpm > min);
    });
    return HoldToRepeat(
      onStep: live ? () => onStep(faster ? 1 : -1) : null,
      refusal: refusal,
      builder: (context, onTap) => StagePanelButton(
        label: faster ? '+' : '−',
        semanticLabel: faster ? l10n.stageTempoFaster : l10n.stageTempoSlower,
        width: width,
        height: height,
        fontSize: 44,
        onTap: onTap,
      ),
    );
  }
}
