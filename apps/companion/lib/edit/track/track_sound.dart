import 'dart:typed_data';

import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/cubit/playhead_cubit.dart';
import 'package:companion/edit/grid/edit_wave.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Gives the sliders of a track what is heard of it where the music is.
class const TrackSound({
  required final int track,
  required final Widget Function(BuildContext context, LoopSound? sound)
  builder,
  super.key,
}) extends StatelessWidget {
  /// The column that is drawn: the one at [column], or the first one with
  /// something of the track when it does not sound there.
  int? _drawnIn(EditReady ready, int column) {
    final isLive = ready.edit.tracks[track].isLive;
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
    final (wave, column, isPlaying, repeats) = context
        .select<EditCubit, (EditWave?, int, bool, bool)>((cubit) {
          final ready = cubit.state as EditReady;
          final edit = ready.edit;
          final column = at.clamp(0, edit.columns.length - 1);
          final drawn = _drawnIn(ready, column);
          if (drawn == null) return (null, column, false, true);
          final square = (column: drawn, track: track);
          final picture = ready.pictureOf(square);
          return (
            // A whole take that does not play has no place to show.
            picture == null || !ready.hasLoops && !ready.isPlaying
                ? null
                : EditWave.of(edit, square, picture),
            drawn,
            ready.isPlaying && drawn == column && isHeard(edit, track),
            ready.hasLoops,
          );
        });
    return WaveSound(
      wave: wave,
      column: column,
      isPlaying: isPlaying,
      repeats: repeats,
      builder: builder,
    );
  }
}

/// Gives a slider what is heard of [wave], which is that of [column].
class const WaveSound({
  required final EditWave? wave,
  required final int column,

  /// Whether the music is in it.
  required final bool isPlaying,
  required final Widget Function(BuildContext context, LoopSound? sound)
  builder,

  /// Whether it is a loop, and no whole take.
  final bool repeats = true,
  super.key,
}) extends StatefulWidget {
  @override
  State<WaveSound> createState() => _WaveSoundState();
}

class _WaveSoundState extends State<WaveSound> {
  /// Enough for the light to follow each hit.
  static const int _points = 256;

  late final PlayheadCubit _playhead = context.read<PlayheadCubit>();
  late Uint8List? _peaks = _peaksOf(widget.wave);

  static Uint8List? _peaksOf(EditWave? wave) => wave == null
      ? null
      : Uint8List.fromList([
          for (var i = 0; i < _points; i++)
            (wave.loudnessIn(i / _points, (i + 1) / _points) * 255)
                .round()
                .clamp(0, 255),
        ]);

  @override
  void didUpdateWidget(WaveSound oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wave != widget.wave) _peaks = _peaksOf(widget.wave);
  }

  double _position() => (_playhead.state - widget.column).clamp(0, 1);

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, switch (_peaks) {
        final peaks? => LoopSound(
          peaks: peaks,
          position: _position,
          isPlaying: widget.isPlaying,
          repeats: widget.repeats,
        ),
        null => null,
      });
}
