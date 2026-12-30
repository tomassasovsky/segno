import 'dart:math' as math;

import 'package:audio_values/audio_values.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/grid/track_rows.dart';
import 'package:companion/edit/track/track_sound.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// How one track of the edit is mixed: a column on a tablet, a row on a phone.
/// It is built again only when something of this track changes.
class const MixTrack({required final int track, super.key})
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
    final l10n = context.l10n;
    final scale = context.scale;
    final cubit = context.read<EditCubit>();
    final (mixed, heard, color) = context
        .select<EditCubit, (EditTrack, bool, Color)>((cubit) {
          final edit = (cubit.state as EditReady).edit;
          return (
            edit.tracks[track],
            isHeard(edit, track),
            trackColor(context, edit, track),
          );
        });
    final EditTrack(:name, :pan) = mixed;
    final title = _MuteButton(
      track: track,
      mixed: mixed,
      heard: heard,
      color: color,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.column,
        borderRadius: BorderRadius.circular(context.spacing.tileCorner),
      ),
      child: TrackSound(
        track: track,
        builder: (context, sound) {
          final fader = _Fader(
            track: track,
            mixed: mixed,
            heard: heard,
            color: color,
            sound: sound,
          );
          return context.isWide
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: Column(
                    spacing: 8,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: fader),
                      PanSlider(
                        label: l10n.panOf(name),
                        text: panText(l10n, pan),
                        textAt: (pan) => panText(l10n, pan),
                        pan: pan,
                        color: heard ? color : context.colors.muted,
                        loop: sound,
                        onChanged: (pan) => cubit.turn(
                          (edit) => edit.mixTrack(track, pan: pan),
                        ),
                        onEnd: cubit.release,
                      ),
                      _AloneButton(track: track, alone: mixed.alone),
                      title,
                    ],
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.all(_rowPadding),
                  child: Row(
                    spacing: 4,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(width: scale(80), child: title),
                      Expanded(child: fader),
                    ],
                  ),
                );
        },
      ),
    );
  }
}

/// The level of the track, with what it plays where the music is inside.
class const _Fader({
  required final int track,
  required final EditTrack mixed,
  required final bool heard,
  required final Color color,
  required final LoopSound? sound,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<EditCubit>();
    final EditTrack(:name, :level) = mixed;
    return LevelFader(
      axis: context.isWide ? Axis.vertical : Axis.horizontal,
      label: l10n.levelOf(name),
      text: levelText(l10n, level),
      number: levelNumber(l10n, level),
      textAt: (value) => levelText(l10n, mixerGainAt(value)),
      value: mixerTravelFor(level),
      color: color,
      muted: !heard,
      loop: sound,
      resetValue: mixerTravelFor(1),
      onChanged: (value) =>
          cubit.turn((edit) => edit.mixTrack(track, level: mixerGainAt(value))),
      onEnd: cubit.release,
    );
  }
}

/// Lets only this track be heard, with the others that are alone.
class const _AloneButton({required final int track, required final bool alone})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Center(
    child: CompanionTap(
      onTap: () => context.read<EditCubit>().change(
        (edit) => edit.mixTrack(track, alone: !alone),
      ),
      toggled: alone,
      radius: context.spacing.pill,
      ground: alone ? context.colors.raised : Colors.transparent,
      minSize: Size(44, context.scale(46)),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: context.scale(12)),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            context.l10n.editAlone,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.type.button.copyWith(
              fontSize: context.scale(14),
              color: alone ? context.colors.ink : context.colors.sub,
            ),
          ),
        ),
      ),
    ),
  );
}

/// The name of the track. It mutes the track, and brings it in.
class const _MuteButton({
  required final int track,
  required final EditTrack mixed,
  required final bool heard,
  required final Color color,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final wide = context.isWide;
    final EditTrack(:name, :muted) = mixed;
    final word = muted
        ? l10n.trackMuted
        : heard
        ? l10n.trackOn
        : l10n.editWaiting;
    return CompanionTap(
      onTap: () => context.read<EditCubit>().change(
        (edit) => edit.mixTrack(track, muted: !muted),
      ),
      label: [
        if (muted) l10n.unmuteTrack(name) else l10n.muteTrack(name),
        // It is not muted, and still nobody hears it.
        if (!muted && !heard) word,
      ].join(', '),
      toggled: !muted,
      radius: 10,
      minSize: Size(44, context.scale(wide ? 62 : 44)),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.name.copyWith(
                color: heard ? colors.ink : colors.dim,
                fontSize: wide ? null : context.scale(16),
              ),
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                word,
                style: context.type.caption.copyWith(
                  color: heard ? color : colors.dim,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
