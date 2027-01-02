import 'package:companion/l10n/l10n.dart';
import 'package:companion/loop/cubit/loop_cubit.dart';
import 'package:companion/loop/view/loop_card.dart';
import 'package:companion/loop/view/loop_choice.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// How tracks start again and how they stop.
class const StartingCard({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final playback = context.select<LoopCubit, PlaybackInfo?>(
      (cubit) => cubit.state.playback,
    );
    if (playback == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final cubit = context.read<LoopCubit>();
    return LoopCard(
      title: l10n.loopStarting,
      children: [
        LoopField(
          title: l10n.loopTrackStart,
          children: [
            LoopChoice<TrackStart>(
              choices: {
                TrackStart.immediate: l10n.loopTrackStartNow,
                TrackStart.aligned: l10n.loopTrackStartAligned,
              },
              chosen: playback.start,
              onChosen: cubit.setTrackStart,
            ),
          ],
        ),
        LoopField(
          title: l10n.loopTrackStop,
          children: [
            LoopChoice<TrackStop>(
              choices: {
                TrackStop.now: l10n.loopTrackStopNow,
                TrackStop.end: l10n.loopTrackStopEnd,
                TrackStop.fade: l10n.loopTrackStopFade,
              },
              chosen: playback.stop,
              onChosen: cubit.setTrackStop,
            ),
          ],
        ),
        LoopField(
          title: l10n.loopStopInTracks,
          children: [
            LoopChoice<StopInTracks>(
              choices: {
                StopInTracks.mute: l10n.loopStopInTracksMutes,
                StopInTracks.stop: l10n.loopStopInTracksStops,
              },
              chosen: playback.stopInTracks,
              onChosen: cubit.setStopInTracks,
            ),
          ],
        ),
      ],
    );
  }
}
