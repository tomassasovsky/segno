import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart' show MissingBeat;
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/model/missing_beat.dart';
import 'package:segno/theme/theme.dart';

/// In the middle of the band while the Quantize foot mode has no beat to move
/// notes to (SEG-306): why, and what to do about it. A notice takes its place
/// while it shows.
class StageModeReason extends StatelessWidget {
  /// Creates a [StageModeReason] for [missing].
  const new(this.missing, {super.key});

  /// Why there is no beat.
  final MissingBeat missing;

  /// The reason to show now, or null.
  static MissingBeat? of(BuildContext context) {
    final quantize = context.select<ControlCubit, bool>(
      (cubit) => cubit.state.mode == InteractionMode.quantize,
    );
    final missing = context.select<LooperBloc, MissingBeat?>(
      (bloc) => missingBeatOf(bloc.state.transport),
    );
    return quantize ? missing : null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (reason, fix) = switch (missing) {
      MissingBeat.tempoSyncOff => (
        l10n.footQuantizeNoSync,
        l10n.footQuantizeNoSyncDetail,
      ),
      MissingBeat.free => (
        l10n.footQuantizeNoBeat(l10n.looperModeFreeLabel),
        l10n.footQuantizeNoBeatFix,
      ),
      MissingBeat.song => (
        l10n.footQuantizeNoBeat(l10n.looperModeSongLabel),
        l10n.footQuantizeNoBeatFix,
      ),
    };
    return Center(
      widthFactor: 1,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppText(
              reason,
              maxLines: 1,
              style: TextStyle(
                fontSize: 30,
                height: 1.3,
                fontWeight: FontWeight.w700,
                color: context.stagePalette.ink,
              ),
            ),
            AppText(
              fix,
              maxLines: 1,
              style: TextStyle(
                fontSize: 22,
                height: 1.3,
                color: context.stagePalette.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
