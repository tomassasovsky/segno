import 'package:audio_values/audio_values.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/mix/cubit/mix_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// The level of a track, with its loop running through it.
class const TrackFader({
  required final int channel,
  required final MixTrack track,

  /// What is heard of the track.
  required final LoopSound? sound,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mix = context.read<MixCubit>();
    final MixTrack(:name, :gain, :travel, :status) = track;
    return LevelFader(
      axis: context.isWide ? Axis.vertical : Axis.horizontal,
      label: l10n.levelOf(name),
      text: levelText(l10n, gain),
      number: levelNumber(l10n, gain),
      textAt: (travel) => levelText(l10n, mixerGainAt(travel)),
      value: travel,
      color: context.colors.track(channel),
      muted: status == MixTrackStatus.muted,
      loop: sound,
      resetValue: mixerTravelFor(1),
      onStart: () => mix.holdLevel(channel),
      onChanged: (travel) => mix.turnLevel(channel, travel),
      onEnd: () => mix.releaseLevel(channel),
    );
  }
}
