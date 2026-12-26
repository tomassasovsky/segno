import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/cubit/timing_track_cubit.dart';
import 'package:segno/looper/view/loop_settings/loop_block_layout.dart';
import 'package:segno/looper/view/loop_settings/loop_track_names.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Whether the rig follows a timing track that can be chosen: in Sync and
/// Band, while the audio runs. The next start begins with no takes.
bool offersTimingSource(TransportState transport) =>
    transport.deviceRunning &&
    (transport.looperMode == LooperMode.sync ||
        transport.looperMode == LooperMode.band);

/// Rhythm tracks (Band, no place on the board): the tracks ticked play
/// together under every section, and each other track is a section, one at a
/// time. A tap marks or unmarks one; it starts and stops nothing.
class LoopRhythmTracksBlock extends StatelessWidget {
  /// Creates a [LoopRhythmTracksBlock].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final rhythm = context.select<LooperBloc, Set<int>>(
      (bloc) => bloc.state.transport.rhythmTracks,
    );
    final count = context.select<LooperBloc, int>(
      (bloc) => bloc.state.tracks.length,
    );
    final names = trackDisplayNames(context, count);
    return SetupBlock(
      title: l10n.loopRhythmTracksTitle,
      help: l10n.loopRhythmTracksHelp,
      children: [
        LoopBlockFoot(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < count; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(
                  child: SetupOption(
                    key: Key('loop_rhythm_track_$i'),
                    label: names[i],
                    selected: rhythm.contains(i),
                    sub: rhythm.contains(i)
                        ? l10n.loopRhythmTrack
                        : l10n.loopSectionTrack,
                    onTap: () => unawaited(
                      context.read<RecordOptionsCubit>().setRhythmTrack(
                        i,
                        rhythm: !rhythm.contains(i),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Timing source (Sync and Band, no place on the board): one option per
/// track with its length in beats, the one the others follow ticked. An
/// empty track, and one the other recordings do not fit, cannot be chosen.
/// While loops play a choice asks first ([TimingSourceSheet]).
class LoopTimingSourceBlock extends StatelessWidget {
  /// Creates a [LoopTimingSourceBlock].
  const new({super.key});

  Future<void> _choose(
    BuildContext context, {
    required int channel,
    required String name,
    required bool playing,
  }) async {
    final cubit = context.read<TimingTrackCubit>();
    final looper = context.read<LooperBloc>();
    if (playing) {
      final stop = await showSetupSheet<bool>(
        context,
        builder: (_) => TimingSourceSheet(name: name),
      );
      if (stop != true) return;
      // The pedal can clear the take or change the mode while the sheet asks.
      final rig = looper.state;
      if (!offersTimingSource(rig.transport) ||
          !rig.tracks[channel].hasContent) {
        return;
      }
    }
    cubit.use(channel);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final gates = context.select<TimingTrackCubit, Map<int, LooperModeGate>>(
      (cubit) => cubit.state.gates,
    );
    final current = context.select<LooperBloc, int>(
      (bloc) => bloc.state.transport.primaryDesignation,
    );
    final count = context.select<LooperBloc, int>(
      (bloc) => bloc.state.tracks.length,
    );
    final names = trackDisplayNames(context, count);
    final help = gates.containsValue(LooperModeGate.capturing)
        ? l10n.loopModeReasonCapturing
        : gates.containsValue(LooperModeGate.queued)
        ? l10n.loopModeReasonQueued
        : [
            l10n.loopTimingSourceHelp,
            if (gates.containsValue(LooperModeGate.spans))
              l10n.loopTimingSourceUnfitWhy,
            if (gates.length < count) l10n.loopTimingSourceRecordFirst,
          ].join(' ');
    return SetupBlock(
      title: l10n.loopTimingSourceTitle,
      explain: l10n.explainTimingSource,
      help: help,
      children: [
        LoopBlockFoot(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < count; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(
                  child: _TimingOption(
                    key: Key('loop_timing_track_$i'),
                    channel: i,
                    name: names[i],
                    selected: i == current && gates.containsKey(i),
                    gate: gates[i],
                    onChoose: (playing) => unawaited(
                      _choose(
                        context,
                        channel: i,
                        name: names[i],
                        playing: playing,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _TimingOption extends StatelessWidget {
  const new({
    required this.channel,
    required this.name,
    required this.selected,
    required this.gate,
    required this.onChoose,
    super.key,
  });

  final int channel;
  final String name;
  final bool selected;

  /// The engine's answer, or null for an empty track.
  final LooperModeGate? gate;

  /// Chooses it, told whether loops play.
  final ValueChanged<bool> onChoose;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (beats, seconds) = context.select<LooperBloc, (int?, double)>((bloc) {
      final state = bloc.state;
      final track = state.tracks[channel];
      final rate = state.status.sampleRate;
      return (
        track.wholeBeats(transport: state.transport, sampleRate: rate),
        rate > 0 ? track.lengthFrames / rate : 0,
      );
    });
    final gate = this.gate;
    final length = beats != null
        ? l10n.stageBeatsFigure(beats)
        : l10n.loopModeLengthSeconds(seconds.toStringAsFixed(1));
    return SetupOption(
      label: name,
      selected: selected,
      sub: gate == null ? l10n.stageTrackEmpty : length,
      onTap: switch (gate) {
        _ when selected => null,
        LooperModeGate.open => () => onChoose(false),
        LooperModeGate.playing => () => onChoose(true),
        _ => null,
      },
    );
  }
}

/// The question before the timing moves while loops play. Pops true for
/// Stop and switch, and false or null to leave everything as it is.
class TimingSourceSheet extends StatelessWidget {
  /// Creates a [TimingSourceSheet] about the track called [name].
  const new({required this.name, super.key});

  /// The chosen track's name.
  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupSheet(
      key: const Key('loop_timing_sheet'),
      title: l10n.loopTimingSwitchTitle(name),
      actions: [
        SetupButton(
          key: const Key('loop_timing_cancel'),
          label: l10n.cancel,
          onTap: () => Navigator.of(context).pop(false),
        ),
        SetupButton(
          key: const Key('loop_timing_switch'),
          primary: true,
          label: l10n.loopTimingSwitchConfirm,
          onTap: () => Navigator.of(context).pop(true),
        ),
      ],
      children: [
        Text(
          l10n.loopTimingSwitchBody,
          style: TextStyle(
            fontSize: 23,
            color: context.setupPalette.muted,
            height: 1.45,
          ),
        ),
      ],
    );
  }
}
