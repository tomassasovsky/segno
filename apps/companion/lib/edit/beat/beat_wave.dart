import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/grid/edit_playhead.dart';
import 'package:companion/edit/grid/edit_wave.dart';
import 'package:companion/edit/grid/track_rows.dart';
import 'package:companion/edit/grid/wave_painter.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:material_ui/material_ui.dart';

/// The square to read the beat of a take with loops from: a whole time round
/// of its first loop.
EditSquare beatSquareOf(EditReady ready) {
  final edit = ready.edit;
  final rounds = [
    for (final (index, column) in edit.columns.indexed)
      if (column.roundLength != null) index,
  ];
  for (final (track, EditTrack(:isLive)) in edit.tracks.indexed) {
    if (isLive || !isHeard(edit, track)) continue;
    for (final column in rounds) {
      final EditColumn(:cells, :length, :roundLength) = edit.columns[column];
      final square = (column: column, track: track);
      if (cells[track].on && length >= roundLength! && !ready.isBlank(square)) {
        return square;
      }
    }
  }
  return (column: rounds.first, track: 0);
}

/// [square] with a line on each beat, and a white one with its number where a
/// bar begins.
class const BeatWave({
  required final EditReady ready,
  required final EditSquare square,
  super.key,
}) extends StatelessWidget {
  /// Closer than this the beats would hide the wave.
  static const double _closest = 5;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final edit = ready.edit;
    final (column: index, :track) = square;
    final column = edit.columns[index];
    final picture = ready.pictureOf(square);
    final bars = column.barsOf(edit.bars);
    final beat = column.roundLength! / edit.bars / edit.beats;
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(context.scale(12)),
        child: ColoredBox(
          color: colors.well,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final scale = constraints.maxWidth / column.length;
              return Stack(
                children: [
                  if (beat * scale >= _closest)
                    for (final (:from, :to) in bars)
                      for (var at = 1; at < edit.beats; at++)
                        if (from + at * beat < to)
                          Positioned(
                            left: (from + at * beat) * scale,
                            top: context.scale(20),
                            bottom: 0,
                            width: 1.4,
                            child: ColoredBox(color: colors.muted),
                          ),
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: WavePainter(
                          wave: picture == null
                              ? null
                              : EditWave.of(edit, square, picture),
                          color: trackColor(context, edit, track),
                          step: 4,
                          thickness: 2.6,
                          padding: const EdgeInsets.fromLTRB(0, 20, 0, 0),
                        ),
                      ),
                    ),
                  ),
                  for (final (bar, (:from, to: _)) in bars.indexed) ...[
                    Positioned(
                      left: from * scale,
                      top: 0,
                      bottom: 0,
                      width: 2.4,
                      child: ColoredBox(color: colors.ink),
                    ),
                    Positioned(
                      left: from * scale + context.scale(6),
                      top: 1,
                      child: Text(
                        '${bar + 1}',
                        textScaler: TextScaler.noScaling,
                        style: context.type.caption.copyWith(
                          fontWeight: FontWeight.w700,
                          color: colors.ink,
                        ),
                      ),
                    ),
                  ],
                  if (ready.clicked == index)
                    Positioned.fill(
                      child: EditPlayhead(
                        at: (column) => column >= index && column < index + 1
                            ? column - index
                            : null,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
