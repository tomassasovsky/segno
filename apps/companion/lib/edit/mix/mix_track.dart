import 'dart:typed_data';

import 'package:audio_values/audio_values.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/cubit/playhead_cubit.dart';
import 'package:companion/edit/grid/edit_wave.dart';
import 'package:companion/edit/grid/track_rows.dart';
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

  /// How low a row may get: the two lines of its name have to fit.
  static double minRowHeight(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(context.scale(40)) +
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
    final fader = _Fader(
      track: track,
      mixed: mixed,
      heard: heard,
      color: color,
    );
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
      child: context.isWide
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
                    onChanged: (pan) =>
                        cubit.turn((edit) => edit.mixTrack(track, pan: pan)),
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
}) extends StatelessWidget {
  /// The column that is drawn: the one at [column], or the first one with
  /// something of the track when it does not sound there.
  int? _drawnIn(EditReady ready, int column) {
    final EditTrack(:isLive) = mixed;
    bool sounds(int column) =>
        ready.edit.columns[column].cells[track].on &&
        // What was played live is on everywhere.
        !(isLive && ready.isBlank((column: column, track: track)));
    if (sounds(column)) return column;
    return Iterable<int>.generate(ready.edit.columns.length)
        .where(sounds)
        .firstOrNull;
  }

  @override
  Widget build(BuildContext context) {
    final at = context.select<PlayheadCubit, int>(
      (playhead) => playhead.state.floor(),
    );
    final (wave, lit) = context.select<EditCubit, (EditWave?, int?)>((cubit) {
      final ready = cubit.state as EditReady;
      final edit = ready.edit;
      final column = at.clamp(0, edit.columns.length - 1);
      final drawn = _drawnIn(ready, column);
      if (drawn == null) return (null, null);
      final square = (column: drawn, track: track);
      final picture = ready.pictureOf(square);
      return (
        picture == null ? null : EditWave.of(edit, square, picture),
        ready.isPlaying && drawn == column ? column : null,
      );
    });
    return _WaveFader(
      track: track,
      mixed: mixed,
      heard: heard,
      color: color,
      wave: wave,
      litColumn: lit,
    );
  }
}

class const _WaveFader({
  required final int track,
  required final EditTrack mixed,
  required final bool heard,
  required final Color color,
  required final EditWave? wave,

  /// The column the music runs through in [wave], or null when it is not in
  /// there.
  required final int? litColumn,
}) extends StatefulWidget {
  @override
  State<_WaveFader> createState() => _WaveFaderState();
}

class _WaveFaderState extends State<_WaveFader> {
  /// More than any fader has bars.
  static const int _points = 200;

  final ValueNotifier<double?> _playhead = ValueNotifier(null);
  late Uint8List _peaks = _peaksOf(widget.wave);
  bool _still = false;

  static Uint8List _peaksOf(EditWave? wave) => Uint8List.fromList([
    if (wave != null)
      for (var i = 0; i < _points; i++)
        (wave.loudnessIn(i / _points, (i + 1) / _points) * 255).round().clamp(
          0,
          255,
        ),
  ]);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = context.isStill;
    _place(context.read<PlayheadCubit>().state);
  }

  @override
  void didUpdateWidget(_WaveFader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wave != widget.wave) _peaks = _peaksOf(widget.wave);
    _place(context.read<PlayheadCubit>().state);
  }

  void _place(double column) {
    final lit = widget.litColumn;
    // Without motion the line over the parts says where the music is.
    _playhead.value = lit == null || _still || column.floor() != lit
        ? null
        : column - lit;
  }

  @override
  void dispose() {
    _playhead.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<EditCubit>();
    final EditTrack(:name, :level) = widget.mixed;
    final track = widget.track;
    return BlocListener<PlayheadCubit, double>(
      listener: (_, column) => _place(column),
      child: LevelFader(
        axis: context.isWide ? Axis.vertical : Axis.horizontal,
        label: l10n.levelOf(name),
        text: levelText(l10n, level),
        textAt: (value) => levelText(l10n, mixerGainAt(value)),
        value: mixerTravelFor(level),
        color: widget.color,
        muted: !widget.heard,
        peaks: _peaks,
        playhead: _playhead,
        resetValue: mixerTravelFor(1),
        onChanged: (value) => cubit.turn(
          (edit) => edit.mixTrack(track, level: mixerGainAt(value)),
        ),
        onEnd: cubit.release,
      ),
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
