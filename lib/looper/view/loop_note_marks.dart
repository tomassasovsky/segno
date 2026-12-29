import 'dart:ui' show PointMode;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/cubit/loop_notes_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/loop_quantize_grid.dart';
import 'package:segno/looper/view/live_playhead.dart';
import 'package:segno/theme/theme.dart';

/// A loop's notes against Quantize's lines (SEG-306): the upper marks are the
/// notes as played, the lower ones as heard, white once they are corrected.
class LoopNoteMarks extends StatelessWidget {
  /// Creates a [LoopNoteMarks].
  const new({
    required this.channel,
    required this.note,
    required this.lines,
    required this.corrected,
    super.key,
  });

  /// The loop's channel.
  final int channel;

  /// The note value whose lines are drawn.
  final LoopQuantizeNote note;

  /// Whether the loop has a beat to draw lines for.
  final bool lines;

  /// Whether the corrected loop sounds.
  final bool corrected;

  @override
  Widget build(BuildContext context) {
    final (:beats, :tsNum, :tsDen, :running) = context
        .select<LooperBloc, ({int beats, int tsNum, int tsDen, bool running})>((
          bloc,
        ) {
          final looper = bloc.state;
          final track = looper.tracks
              .where((track) => track.channel == channel)
              .firstOrNull;
          final transport = looper.transport;
          return (
            beats:
                track?.wholeBeats(
                  transport: transport,
                  sampleRate: looper.status.sampleRate,
                ) ??
                0,
            tsNum: transport.tsNum,
            tsDen: transport.tsDen,
            running: track?.isRunning ?? false,
          );
        });
    final palette = context.stagePalette;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: ColoredBox(
        color: palette.well,
        child: BlocProvider(
          create: (context) => LoopNotesCubit(
            repository: context.read<LooperRepository>(),
            channel: channel,
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              BlocBuilder<LoopNotesCubit, LoopNotes>(
                builder: (context, state) => CustomPaint(
                  key: Key('loop_note_marks_$channel'),
                  painter: LoopNoteMarksPainter(
                    lines: lines
                        ? loopQuantizeLines(
                            note: note,
                            beats: beats,
                            tsNum: tsNum,
                            tsDen: tsDen,
                          )
                        : const [],
                    lineColour: note == LoopQuantizeNote.off
                        ? palette.meterTrack
                        : palette.waveLine,
                    notes: state.notes,
                    playedColour: palette.faint,
                    // The version before still sounds while a new one is
                    // prepared, and its moved notes stay white.
                    heardColour:
                        corrected || state.notes.any((n) => n.heard != n.played)
                        ? palette.ink
                        : palette.dim,
                  ),
                ),
              ),
              if (running)
                LivePlayhead<double>(
                  select: (playhead) => playhead.track(channel),
                  builder: (context, at) => CustomPaint(
                    painter: _PlayheadPainter(at: at, colour: palette.accent),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The room at each end of the well, so a mark on the first line is whole.
const double _inset = 14;

double _across(Size size, double at) => _inset + at * (size.width - 2 * _inset);

/// Draws the lines and the two rows of marks.
@visibleForTesting
class LoopNoteMarksPainter extends CustomPainter {
  /// Creates a [LoopNoteMarksPainter].
  const new({
    required this.lines,
    required this.lineColour,
    required this.notes,
    required this.playedColour,
    required this.heardColour,
  });

  /// Where the lines are, `0..1` of the loop.
  final List<double> lines;

  /// Their colour.
  final Color lineColour;

  /// The loop's notes.
  final List<LoopNote> notes;

  /// The upper marks' colour.
  final Color playedColour;

  /// The lower marks' colour.
  final Color heardColour;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPoints(
      PointMode.lines,
      [
        for (final line in lines) ...[
          Offset(_across(size, line), 0),
          Offset(_across(size, line), size.height),
        ],
      ],
      Paint()
        ..color = lineColour
        ..strokeWidth = 2,
    );
    // Many notes in a long loop: narrower marks, so they stay apart.
    final most = notes.isEmpty ? 10.0 : size.width / notes.length * 0.6;
    final heard = most.clamp(3.0, 10.0);
    final played = most.clamp(3.0, 8.0);
    void mark(double at, double top, double height, double wide, Color colour) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            _across(size, at) - wide / 2,
            size.height * top,
            wide,
            size.height * height,
          ),
          Radius.circular(wide / 2),
        ),
        Paint()..color = colour,
      );
    }

    for (final note in notes) {
      mark(note.played, 0.08, 0.30, played, playedColour);
      mark(note.heard, 0.56, 0.36, heard, heardColour);
    }
  }

  @override
  bool shouldRepaint(LoopNoteMarksPainter old) =>
      !listEquals(lines, old.lines) ||
      !listEquals(notes, old.notes) ||
      lineColour != old.lineColour ||
      playedColour != old.playedColour ||
      heardColour != old.heardColour;
}

class _PlayheadPainter extends CustomPainter {
  const new({required this.at, required this.colour});

  final double at;
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(
    Rect.fromLTWH(_across(size, at), 0, 3, size.height),
    Paint()..color = colour,
  );

  @override
  bool shouldRepaint(_PlayheadPainter old) =>
      at != old.at || colour != old.colour;
}
