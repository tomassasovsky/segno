import 'package:companion/l10n/l10n.dart';
import 'package:companion/loop/cubit/loop_cubit.dart';
import 'package:companion/loop/view/loop_card.dart';
import 'package:companion/loop/view/loop_choice.dart';
import 'package:companion/loop/view/loop_outputs.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/sounds/cubit/spot_settings_cubit.dart';
import 'package:companion/sounds/dialogs/spot_direction.dart';
import 'package:companion/sounds/dialogs/spot_fade.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// How loops play, and for one track also where, how long it fades and which
/// way it plays.
class const PlayingCard({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final (channel, hasPlayback) = context.select<LoopCubit, (int?, bool)>(
      (cubit) => (cubit.state.channel, cubit.state.playback != null),
    );
    if (!hasPlayback) return const SizedBox.shrink();
    return LoopCard(
      title: context.l10n.loopPlaying,
      children: [
        ...const [_Once(), _Tempo(), _Pitch(), _Quantize()],
        if (channel != null) ...[
          _PlaysIn(channel: channel),
          BlocProvider(
            key: ValueKey(channel),
            create: (context) => SpotSettingsCubit(
              console: context.read<ConsoleRepository>(),
              spot: BoardPlace.track(channel),
            ),
            child: const _OfTrack(),
          ),
        ],
      ],
    );
  }
}

/// Whether loops stop at their end.
class const _Once() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LoopField(
      title: l10n.loopPlays,
      setting: LoopSetting.once,
      children: [
        LoopChoice<bool>(
          choices: {false: l10n.loopPlaysAgain, true: l10n.loopPlaysOnce},
          chosen: context.select<LoopCubit, bool>(
            (cubit) => cubit.state.once ?? false,
          ),
          onChosen: (once) => context.read<LoopCubit>().setOnce(once: once),
        ),
      ],
    );
  }
}

/// What loops do when the tempo changes.
class const _Tempo() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LoopField(
      title: l10n.loopTempoChanges,
      setting: LoopSetting.tempo,
      children: [
        LoopChoice<bool>(
          choices: {true: l10n.loopTempoFollows, false: l10n.loopTempoKeeps},
          chosen: context.select<LoopCubit, bool>(
            (cubit) => cubit.state.follows ?? true,
          ),
          onChosen: (follows) =>
              context.read<LoopCubit>().setFollows(follows: follows),
        ),
      ],
    );
  }
}

/// What the pitch does then. Loops that keep their speed keep their pitch.
class const _Pitch() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (follows, pitch) = context.select<LoopCubit, (bool, PitchMode?)>(
      (cubit) => (cubit.state.follows ?? true, cubit.state.pitch),
    );
    return LoopField(
      title: l10n.loopPitch,
      setting: follows ? LoopSetting.pitch : null,
      children: [
        LoopChoice<PitchMode>(
          choices: {
            PitchMode.unchanged: l10n.loopPitchUnchanged,
            PitchMode.followsSpeed: l10n.loopPitchFollows,
          },
          chosen: pitch ?? PitchMode.unchanged,
          onChosen: follows ? context.read<LoopCubit>().setPitch : null,
        ),
      ],
    );
  }
}

/// Where the notes of loops move to, and how far.
class const _Quantize() extends StatelessWidget {
  static const int _step = 5;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<LoopCubit>();
    final (channel, quantize, missing) = context
        .select<LoopCubit, (int?, LoopQuantize, MissingBeat?)>(
          (cubit) => (
            cubit.state.channel,
            cubit.state.quantize ?? LoopQuantize.off,
            cubit.state.playback?.missingBeat,
          ),
        );
    int percentAt(double value) => (value * 100 / _step).round() * _step;
    return LoopField(
      title: l10n.loopQuantize,
      setting: missing == null ? LoopSetting.quantize : null,
      help: switch (missing) {
        MissingBeat.tempoSyncOff => l10n.loopQuantizeNoSync,
        MissingBeat.free => l10n.loopQuantizeNoBeat(l10n.loopModeFree),
        MissingBeat.song => l10n.loopQuantizeNoBeat(l10n.loopModeSong),
        null => null,
      },
      children: [
        LoopChoice<LoopQuantizeNote>(
          choices: {
            LoopQuantizeNote.off: l10n.loopQuantizeOff,
            LoopQuantizeNote.quarter: '1/4',
            LoopQuantizeNote.eighth: '1/8',
            LoopQuantizeNote.eighthTriplet: '1/8T',
            LoopQuantizeNote.sixteenth: '1/16',
            LoopQuantizeNote.sixteenthTriplet: '1/16T',
          },
          chosen: quantize.note,
          onChosen: missing == null ? cubit.setQuantizeNote : null,
        ),
        if (quantize.note != LoopQuantizeNote.off && missing == null)
          LevelSlider(
            // A finger on the slider of one track does not turn the next
            // one's.
            key: ValueKey(channel),
            label: l10n.loopQuantizeAmount,
            text: l10n.loopLayersPercent(quantize.amount),
            textAt: (value) => l10n.loopLayersPercent(percentAt(value)),
            value: quantize.amount / 100,
            steps: 100 ~/ _step + 1,
            resetValue: 1,
            onChanged: (value) => cubit.turnQuantize(percentAt(value)),
            onEnd: cubit.released,
          ),
      ],
    );
  }
}

/// The outputs that the track at [channel] plays in.
class const _PlaysIn({required final int channel}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final hasOutputs = context.select<OutputsCubit, bool>(
      (cubit) => cubit.state.hasOutputs,
    );
    if (!hasOutputs) return const SizedBox.shrink();
    return LoopField(
      title: context.l10n.loopPlaysIn,
      children: [LoopOutputs(source: PlaySource.track(channel))],
    );
  }
}

/// How long the track fades, and which way it plays.
class const _OfTrack() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final SpotSettingsState(:fade, :direction) = context
        .watch<SpotSettingsCubit>()
        .state;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: context.scale(LoopCard.between),
      children: [
        if (fade != null)
          LoopField(
            title: l10n.moreFadeTime,
            children: [SpotFadeTime(fade: fade)],
          ),
        if (direction != null)
          LoopField(
            title: l10n.moreDirection,
            children: [SpotDirection(direction: direction)],
          ),
      ],
    );
  }
}
