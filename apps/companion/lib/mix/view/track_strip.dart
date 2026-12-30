import 'dart:math' as math;

import 'package:companion/app/router/routes.dart';
import 'package:companion/common/device_time.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/common/loop_sound.dart';
import 'package:companion/common/small_pedals.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/mix/cubit/mix_cubit.dart';
import 'package:companion/mix/view/track_fader.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

/// One track: a column on a tablet, a row on a phone. It is built again only
/// when something of this track changes.
class const TrackStrip({required final int channel, super.key})
    extends StatelessWidget {
  static const double _rowPadding = 5;

  /// How low a row may get: the two lines of its name have to fit, and a level
  /// that a finger can grab.
  static double minRowHeight(BuildContext context) =>
      math.max(
        MediaQuery.textScalerOf(context).scale(context.scale(40)),
        LevelFader.leastLyingHeightOf(context),
      ) +
      2 * _rowPadding;

  @override
  Widget build(BuildContext context) {
    final track = context.select<MixCubit, MixTrack?>(
      (cubit) => cubit.state.tracks.elementAtOrNull(channel),
    );
    // The last ones go away a moment before the page does without them.
    if (track == null) return const SizedBox.shrink();
    final sound = soundOfLoop(
      track.loop,
      track.picture,
      isSilent: track.isSilent,
      now: DeviceTime.of(context),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.column,
        borderRadius: BorderRadius.circular(context.spacing.tileCorner),
      ),
      child: context.isWide
          ? _TrackColumn(channel: channel, track: track, sound: sound)
          : Padding(
              padding: const EdgeInsets.all(_rowPadding),
              child: _TrackRow(channel: channel, track: track, sound: sound),
            ),
    );
  }
}

class const _TrackColumn({
  required final int channel,
  required final MixTrack track,
  required final LoopSound? sound,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mix = context.read<MixCubit>();
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Column(
        spacing: 8,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: context.scale(50),
            child: _PedalsButton(channel: channel, track: track),
          ),
          Expanded(
            child: _Level(channel: channel, track: track, sound: sound),
          ),
          PanSlider(
            label: l10n.panOf(track.name),
            text: panText(l10n, track.pan),
            color: track.status == MixTrackStatus.muted
                ? context.colors.muted
                : context.colors.track(channel),
            loop: sound,
            textAt: (pan) => panText(l10n, pan),
            pan: track.pan,
            onStart: () => mix.holdPan(channel),
            onChanged: (pan) => mix.turnPan(channel, pan),
            onEnd: () => mix.releasePan(channel),
          ),
          _MuteButton(channel: channel, track: track),
        ],
      ),
    );
  }
}

class const _TrackRow({
  required final int channel,
  required final MixTrack track,
  required final LoopSound? sound,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Row(
    spacing: 4,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        width: context.scale(80),
        child: _MuteButton(channel: channel, track: track),
      ),
      Expanded(
        child: _Level(channel: channel, track: track, sound: sound),
      ),
      SizedBox(
        width: context.scale(52),
        child: _PedalsButton(channel: channel, track: track),
      ),
    ],
  );
}

/// The small pictures of the pedals. They lead to the pedals themselves.
class const _PedalsButton({
  required final int channel,
  required final MixTrack track,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => CompanionTap(
    label: context.l10n.soundOf(track.name),
    radius: 8,
    onTap: () => context.go(
      Uri(
        path: const SoundsRoute().location,
        queryParameters: {'board': BoardPlace.track(channel).text},
      ).toString(),
    ),
    child: Center(
      child: track.looks.isEmpty
          ? CompanionIcon(
              CompanionIcons.add,
              size: context.scale(20),
              color: context.colors.dim,
              stroke: 2.4,
            )
          : SmallPedals(
              looks: track.looks,
              most: context.isWide ? 3 : 2,
              height: context.scale(context.isWide ? 42 : 30),
              gap: context.scale(context.isWide ? 4 : 2),
            ),
    ),
  );
}

/// The fader, or what an empty track would record.
class const _Level({
  required final int channel,
  required final MixTrack track,
  required final LoopSound? sound,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => track.status == MixTrackStatus.empty
      ? DashedBox(
          radius: context.sliderLook.corner,
          child: Center(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: context.isWide ? 6 : 12,
                vertical: 4,
              ),
              child: _RecordsHere(inputs: track.inputs),
            ),
          ),
        )
      : TrackFader(channel: channel, track: track, sound: sound);
}

class const _RecordsHere({required final List<String> inputs})
    extends StatelessWidget {
  /// Stands for the inputs in the sentence, to find where they go.
  static const String _mark = '\u0000';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final wide = context.isWide;
    final colors = context.colors;
    final type = context.type;
    if (inputs.isEmpty) {
      return Text(l10n.mixEmpty, style: type.small.copyWith(color: colors.dim));
    }
    final parts = l10n.mixRecordsHere(inputs.length, _mark).split(_mark);
    // The inputs have a line of their own in a column.
    final gap = wide ? '\n' : ' ';
    return Text.rich(
      TextSpan(
        style: type.small.copyWith(color: colors.dim),
        children: [
          if (parts.first.trim() case final before when before.isNotEmpty)
            TextSpan(text: '$before$gap'),
          TextSpan(
            text: inputs.join(' + '),
            style: TextStyle(
              color: colors.label,
              fontWeight: FontWeight.w600,
              fontSize: wide ? context.scale(15) : null,
            ),
          ),
          if (parts.last.trim() case final after when after.isNotEmpty)
            TextSpan(text: '$gap$after'),
        ],
      ),
      textAlign: TextAlign.center,
      maxLines: wide ? 6 : 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// The name of the track. It mutes the track, and brings it in.
class const _MuteButton({
  required final int channel,
  required final MixTrack track,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final wide = context.isWide;
    final status = track.status;
    final (word, color) = switch (status) {
      MixTrackStatus.empty => (l10n.mixEmpty, colors.dim),
      MixTrackStatus.recording => (l10n.mixRecording, colors.error),
      MixTrackStatus.on => (l10n.trackOn, colors.track(channel)),
      MixTrackStatus.muted => (l10n.trackMuted, colors.dim),
    };
    final isOff =
        status == MixTrackStatus.empty || status == MixTrackStatus.muted;
    return CompanionTap(
      onTap: track.canToggle
          ? () => context.read<MixCubit>().toggleMute(channel)
          : null,
      label: switch (status) {
        MixTrackStatus.on => l10n.muteTrack(track.name),
        MixTrackStatus.muted => l10n.unmuteTrack(track.name),
        // It switches nothing: the name and the word are read.
        MixTrackStatus.empty || MixTrackStatus.recording => null,
      },
      toggled: track.canToggle ? !isOff : null,
      // The word under the name says why it does nothing.
      disabledOpacity: 1,
      radius: 10,
      minSize: Size(44, context.scale(wide ? 62 : 44)),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              track.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.name.copyWith(
                color: isOff ? colors.dim : colors.ink,
                fontSize: wide ? null : context.scale(16),
              ),
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                word,
                style: context.type.caption.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
