import 'package:audio_values/audio_values.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/grid/track_rows.dart';
import 'package:companion/edit/track/track_sound.dart';
import 'package:companion/edit/view/edit_dock.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// A whole track: how loud it is, where it is and when it comes.
class const TrackDock({
  required final TakeEdit edit,
  required final int track,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final cubit = context.read<EditCubit>();
    final wide = context.isWide;
    final EditTrack(:name, :muted, :alone) = edit.tracks[track];
    return EditDock(
      title: name,
      subtitle: wide ? l10n.editWholeSong : '',
      isBesideSmall: true,
      beside: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: scale(wide ? 12 : 0),
        children: [
          Flexible(
            child: CompanionButton(
              label: l10n.editMute,
              on: muted,
              onPressed: () =>
                  cubit.change((edit) => edit.mixTrack(track, muted: !muted)),
            ),
          ),
          Flexible(
            child: CompanionButton(
              label: l10n.editAlone,
              on: alone,
              onPressed: () =>
                  cubit.change((edit) => edit.mixTrack(track, alone: !alone)),
            ),
          ),
        ],
      ),
      child: TrackSound(
        track: track,
        builder: (context, sound) =>
            _Sliders(edit: edit, track: track, sound: sound),
      ),
    );
  }
}

class const _Sliders({
  required final TakeEdit edit,
  required final int track,
  required final LoopSound? sound,
}) extends StatelessWidget {
  /// The middle holds the finger a little. The keys step further than this, or
  /// they could not leave it.
  static double _heldInMiddle(double value) =>
      (value - .5).abs() < .015 ? .5 : value;

  /// How many frames later the track sounds at [value] of the slider.
  int _lateAt(double value) =>
      ((value * 2 - 1) *
              edit.sampleRate *
              TrackMoves.maxLate.inMilliseconds /
              1000)
          .round();

  String _timingText(AppLocalizations l10n, int late) =>
      switch ((late * 1000 / edit.sampleRate).round()) {
        0 => l10n.editNotMoved,
        final ms when ms > 0 => l10n.editLate(ms),
        final ms => l10n.editEarly(-ms),
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final cubit = context.read<EditCubit>();
    final EditTrack(:level, :pan, :late) = edit.tracks[track];
    final color = isHeard(edit, track)
        ? trackColor(context, edit, track)
        : context.colors.muted;
    final sliders = [
      LevelSlider(
        label: l10n.editVolume,
        text: levelText(l10n, level),
        textAt: (value) => levelText(l10n, mixerGainAt(value)),
        value: mixerTravelFor(level),
        color: color,
        loop: sound,
        isLevel: true,
        resetValue: mixerTravelFor(1),
        onChanged: (value) => cubit.turn(
          (edit) => edit.mixTrack(track, level: mixerGainAt(value)),
        ),
        onEnd: cubit.release,
      ),
      LevelSlider(
        label: l10n.editPan,
        text: panText(l10n, pan),
        textAt: (value) => panText(l10n, value * 2 - 1),
        value: (pan + 1) / 2,
        color: color,
        loop: sound,
        fromMiddle: true,
        resetValue: .5,
        onChanged: (value) => cubit.turn(
          (edit) => edit.mixTrack(track, pan: _heldInMiddle(value) * 2 - 1),
        ),
        onEnd: cubit.release,
      ),
      LevelSlider(
        label: l10n.editTiming,
        text: _timingText(l10n, late),
        textAt: (value) => _timingText(l10n, _lateAt(value)),
        value: (late / _lateAt(1) + 1) / 2,
        color: color,
        loop: sound,
        fromMiddle: true,
        resetValue: .5,
        onChanged: (value) => cubit.turn(
          (edit) => edit.mixTrack(track, late: _lateAt(_heldInMiddle(value))),
        ),
        onEnd: cubit.release,
      ),
    ];
    return context.isWide
        ? Row(
            spacing: scale(26),
            children: [for (final slider in sliders) Expanded(child: slider)],
          )
        : Column(spacing: scale(6), children: sliders);
  }
}
