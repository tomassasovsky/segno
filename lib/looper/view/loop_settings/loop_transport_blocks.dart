import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart' show TrackStop;
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/track_transport_settings.dart';
import 'package:segno/looper/cubit/track_transport_cubit.dart';
import 'package:segno/looper/view/loop_settings/loop_block_layout.dart';
import 'package:segno/settings/view/setup_kit.dart';

/// Track start: how a stopped track plays again (SEG-201).
class LoopTrackStartBlock extends StatelessWidget {
  /// Creates a [LoopTrackStartBlock].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final start = context.select<TrackTransportCubit, TrackStart>(
      (cubit) => cubit.state.start,
    );
    return SetupBlock(
      title: l10n.setupTrackStartTitle,
      explain: l10n.explainTrackStart,
      children: [
        LoopBlockFoot(
          child: SetupChoice<TrackStart>(
            values: TrackStart.values,
            selected: start,
            label: (value) => switch (value) {
              TrackStart.immediate => l10n.trackStartImmediate,
              TrackStart.aligned => l10n.trackStartAligned,
            },
            keyOf: (value) => Key('loop_track_start_${value.name}'),
            onChanged: (value) =>
                unawaited(context.read<TrackTransportCubit>().setStart(value)),
          ),
        ),
      ],
    );
  }
}

/// Track stop: when a track that is stopped falls silent (SEG-201).
class LoopTrackStopBlock extends StatelessWidget {
  /// Creates a [LoopTrackStopBlock].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final stop = context.select<TrackTransportCubit, TrackStop>(
      (cubit) => cubit.state.stop,
    );
    return SetupBlock(
      title: l10n.setupTrackStopTitle,
      explain: l10n.explainTrackStop,
      children: [
        LoopBlockFoot(
          child: SetupChoice<TrackStop>(
            values: TrackStop.values,
            selected: stop,
            label: (value) => switch (value) {
              TrackStop.now => l10n.trackStopNow,
              TrackStop.end => l10n.trackStopEnd,
              TrackStop.fade => l10n.trackStopFade,
            },
            keyOf: (value) => Key('loop_track_stop_${value.name}'),
            onChanged: (value) =>
                unawaited(context.read<TrackTransportCubit>().setStop(value)),
          ),
        ),
      ],
    );
  }
}

/// STOP in Tracks mode: whether it mutes the selected track or stops it
/// (SEG-201).
class LoopStopInTracksBlock extends StatelessWidget {
  /// Creates a [LoopStopInTracksBlock].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final stopInTracks = context.select<TrackTransportCubit, StopInTracks>(
      (cubit) => cubit.state.stopInTracks,
    );
    return SetupBlock(
      title: l10n.setupStopInTracksTitle,
      explain: l10n.explainStopInTracks,
      children: [
        LoopBlockFoot(
          child: SetupChoice<StopInTracks>(
            values: StopInTracks.values,
            selected: stopInTracks,
            label: (value) => switch (value) {
              StopInTracks.mute => l10n.stopInTracksMute,
              StopInTracks.stop => l10n.stopInTracksStop,
            },
            keyOf: (value) => Key('loop_stop_in_tracks_${value.name}'),
            onChanged: (value) => unawaited(
              context.read<TrackTransportCubit>().setStopInTracks(value),
            ),
          ),
        ),
      ],
    );
  }
}
