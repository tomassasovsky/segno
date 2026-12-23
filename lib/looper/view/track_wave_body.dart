import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/track_waveform_cubit.dart';
import 'package:segno/looper/model/capture_count.dart';
import 'package:segno/looper/view/live_playhead.dart';
import 'package:segno/looper/view/track_column.dart' show TrackEmptyHint;
import 'package:segno/theme/theme.dart';

/// The Waves view's body (`LOOK AND FEEL / TrackCol`): the loop's waveform as
/// eighty bars in the state's colour, the bar lines behind it, and the white
/// playhead over it.
///
/// A leaf on the live playheads: a playhead tick repaints the well, not the
/// column. The peaks come from [TrackWaveformCubit]; the repository re-reads
/// the engine only while the shape can still change, so a tick costs a
/// lookup.
class TrackWaveBody extends StatelessWidget {
  /// Creates a [TrackWaveBody].
  const new({
    required this.track,
    required this.state,
    required this.colour,
    required this.bars,
    super.key,
  });

  /// The track.
  final Track track;

  /// The track's state.
  final LooperMeterState state;

  /// The state's colour, the wave's.
  final Color colour;

  /// The loop's bars, or null.
  final int? bars;

  @override
  Widget build(BuildContext context) {
    final channel = track.channel;
    final hasContent = track.hasContent;
    final recording = track.state == TrackState.recording;
    final framesPerBar = recording
        ? context.select<LooperBloc, double?>(
            (bloc) =>
                bloc.state.transport.framesPerBar(bloc.state.status.sampleRate),
          )
        : null;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: ColoredBox(
        color: context.stagePalette.well,
        child: state == LooperMeterState.empty
            ? const TrackEmptyHint()
            : BlocProvider(
                create: (context) => TrackWaveformCubit(
                  repository: context.read<LooperRepository>(),
                ),
                child: LivePlayhead<(double, TakeCapture)>(
                  key: ValueKey((channel, framesPerBar)),
                  // The take's capture is part of the value: a recording
                  // take's shape grows on every poll.
                  select: (playhead) =>
                      (playhead.track(channel), playhead.capture(channel)),
                  builder: (context, value) {
                    final (progress, capture) = value;
                    final waveforms = context.read<TrackWaveformCubit>()
                      ..read(channel, hasContent: hasContent || recording);
                    // A take toward a target fills the well as far as it has
                    // come; an open take fills it as it grows.
                    final upto = recording && capture.targetFrames > 0
                        ? capture.progress
                        : 1.0;
                    final barLines = !recording
                        ? (bars ?? 0).toDouble()
                        : framesPerBar != null && framesPerBar > 0
                        ? targetBarsOf(capture, framesPerBar)
                        : 0.0;
                    final double? head;
                    if (recording) {
                      head = capture.targetFrames > 0 ? capture.progress : null;
                    } else {
                      head = state == LooperMeterState.stopped
                          ? null
                          : progress;
                    }
                    return CustomPaint(
                      key: Key('wave_waveform_$channel'),
                      size: Size.infinite,
                      painter: TrackWavePainter(
                        samples: waveforms.samples,
                        colour: colour,
                        opacity: switch (state) {
                          LooperMeterState.muted => 0.55,
                          LooperMeterState.stopped => 0.75,
                          _ => 1,
                        },
                        upto: upto,
                        bars: barLines,
                        head: head,
                        stagePalette: context.stagePalette,
                      ),
                    );
                  },
                ),
              ),
      ),
    );
  }
}

/// Paints the Waves board's well: bar lines, the waveform as [columns]
/// bars, and the playhead.
class TrackWavePainter extends CustomPainter {
  /// Creates a [TrackWavePainter].
  const new({
    required this.samples,
    required this.colour,
    required this.opacity,
    required this.upto,
    required this.bars,
    required this.head,
    required this.stagePalette,
  });

  final StagePalette stagePalette;

  /// Peaks (`0..1`) across the loop.
  final Float32List samples;

  /// The wave's colour.
  final Color colour;

  /// The wave's opacity: dimmer while stopped, dimmer still while muted.
  final double opacity;

  /// How far across the well the wave reaches (`0..1`).
  final double upto;

  /// The loop's bars, not whole for a take whose target ends inside a bar; a
  /// line at each bar's end.
  final double bars;

  /// Where the playhead is (`0..1`), or null when none is drawn.
  final double? head;

  /// The wave's bars across the well.
  static const int columns = 80;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    // The board's 100-unit box, stretched: a bar line is 0.5 units wide, a
    // wave bar 0.9, and a peak's half-height 44 of the 50.
    final line = Paint()
      ..color = stagePalette.waveLine
      ..strokeWidth = 0.5 * w / 100;
    for (var i = 1; i < bars; i++) {
      final x = i / bars * w;
      canvas.drawLine(Offset(x, 0), Offset(x, h), line);
    }
    if (samples.isNotEmpty) {
      final wave = Paint()
        ..color = colour.withValues(alpha: colour.a * opacity)
        ..strokeWidth = 0.9 * w / 100;
      final span = math.max<double>(upto, 0);
      for (var i = 0; i < columns; i++) {
        final x = (i + 0.5) / columns;
        if (x > span) break;
        // The loudest peak in this bar's share of what has been recorded.
        final from = (i / columns / span * samples.length).floor();
        final to = math.min(
          samples.length,
          math.max(
            from + 1,
            ((i + 1) / columns / span * samples.length).ceil(),
          ),
        );
        var peak = 0.0;
        for (var j = from; j < to; j++) {
          peak = math.max(peak, samples[j].clamp(0.0, 1.0));
        }
        final half = peak * 0.44 * h;
        canvas.drawLine(
          Offset(x * w, h / 2 - half),
          Offset(x * w, h / 2 + half),
          wave,
        );
      }
    }
    if (head case final at?) {
      canvas.drawRect(
        Rect.fromLTWH(at.clamp(0.0, 1.0) * w, 0, 3, h),
        Paint()..color = stagePalette.playhead,
      );
    }
  }

  @override
  bool shouldRepaint(TrackWavePainter oldDelegate) =>
      !identical(oldDelegate.samples, samples) ||
      oldDelegate.colour != colour ||
      oldDelegate.opacity != opacity ||
      oldDelegate.upto != upto ||
      oldDelegate.bars != bars ||
      oldDelegate.head != head ||
      oldDelegate.stagePalette != stagePalette;
}
