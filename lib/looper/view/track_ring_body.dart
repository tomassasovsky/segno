import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/capture_count.dart';
import 'package:segno/looper/view/live_playhead.dart';
import 'package:segno/looper/view/loop_count_words.dart';
import 'package:segno/looper/view/track_capture_count.dart';
import 'package:segno/looper/view/track_column.dart'
    show TrackBarSegments, TrackEmptyHint;
import 'package:segno/theme/theme.dart';

/// The Rings view's body (`LOOK AND FEEL / TrackRing`): a 400 px ring that
/// fills clockwise from the top as the loop goes, a tick at each bar, a
/// white dot at the playhead, and the bars and layers inside it.
class TrackRingBody extends StatelessWidget {
  /// Creates a [TrackRingBody].
  const new({
    required this.track,
    required this.state,
    required this.colour,
    required this.bars,
    required this.beats,
    super.key,
  });

  /// The track.
  final Track track;

  /// The track's state.
  final LooperMeterState state;

  /// The state's colour, the arc's.
  final Color colour;

  /// The loop's bars, or null.
  final int? bars;

  /// The loop's beats when its bars are not whole, or null.
  final int? beats;

  /// The ring's side.
  static const double size = 400;

  @override
  Widget build(BuildContext context) {
    final channel = track.channel;
    final empty = state == LooperMeterState.empty;
    final recording = state == LooperMeterState.recording;
    final framesPerBar = recording
        ? context.select<LooperBloc, double?>(
            (bloc) =>
                bloc.state.transport.framesPerBar(bloc.state.status.sampleRate),
          )
        : null;
    final ticks = empty || recording ? 0 : math.max(bars ?? 0, 0);
    final Widget live;
    if (empty || state == LooperMeterState.stopped) {
      live = _RingFace(colour: colour, state: state, progress: 0, ticks: ticks);
    } else if (recording) {
      live = LivePlayhead<double>(
        key: ValueKey(('take', channel, framesPerBar)),
        select: (playhead) {
          if (framesPerBar == null || framesPerBar <= 0) return 0;
          final barsSoFar = playhead.capture(channel).frames / framesPerBar;
          const cycle = TrackBarSegments.takeSegments;
          return (barsSoFar % cycle) / cycle;
        },
        builder: (context, progress) => _RingFace(
          colour: colour,
          state: state,
          progress: progress,
          ticks: ticks,
        ),
      );
    } else {
      live = LivePlayhead<double>(
        key: ValueKey(channel),
        select: (playhead) => playhead.track(channel),
        builder: (context, progress) => _RingFace(
          colour: colour,
          state: state,
          progress: progress,
          ticks: ticks,
        ),
      );
    }
    // A column narrower than the ring scales it down whole, so it stays round.
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox.square(
            key: Key('tracks_ring_$channel'),
            dimension: size,
            child: live,
          ),
          SizedBox.square(
            dimension: size,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 90),
              child: Center(
                child: empty
                    ? const TrackEmptyHint()
                    : RingCount(
                        channel: channel,
                        recording: recording,
                        muted: state == LooperMeterState.muted,
                        bars: bars,
                        beats: beats,
                        layers: track.layers,
                        framesPerBar: framesPerBar,
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The figure inside the ring: the loop's bars (or the take's bars so far)
/// over `bars · 3 layers`.
class RingCount extends StatelessWidget {
  /// Creates a [RingCount].
  const new({
    required this.channel,
    required this.recording,
    required this.muted,
    required this.bars,
    required this.beats,
    required this.layers,
    required this.framesPerBar,
    super.key,
  });

  /// The track's channel.
  final int channel;

  /// Whether the track records a take: the figure counts it as it goes.
  final bool recording;

  /// Whether the track is muted: the figure dims.
  final bool muted;

  /// The loop's bars, or null.
  final int? bars;

  /// The loop's beats when its bars are not whole, or null.
  final int? beats;

  /// The track's layers.
  final int layers;

  /// Frames per bar, to count a take; null when nothing counts it.
  final double? framesPerBar;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (recording) {
      // The same count as the Meters view's take: bars so far, a target, or
      // the time on a take with no bar grid (a first take with no tempo).
      final tsNum = context.select<LooperBloc, int>(
        (bloc) => bloc.state.transport.tsNum,
      );
      final sampleRate = context.select<LooperBloc, int>(
        (bloc) => bloc.state.status.sampleRate,
      );
      return LivePlayhead<CaptureCount>(
        key: ValueKey(('ring_take', channel, framesPerBar, sampleRate, tsNum)),
        select: (playhead) => captureCountOf(
          playhead.capture(channel),
          framesPerBar: framesPerBar,
          sampleRate: sampleRate,
          estimateFramesPerBar: estimateFramesPerBar(
            playhead.tempoEstimateOf(channel),
            tsNum,
            sampleRate,
          ),
        ),
        builder: (context, count) {
          final (figure, unit) = takeCountWords(l10n, count);
          return _RingFigure(
            channel: channel,
            figure: figure,
            unit: unit,
            layers: layers,
            muted: muted,
          );
        },
      );
    }
    final words = loopCountWords(l10n, bars: bars, beats: beats);
    return _RingFigure(
      channel: channel,
      figure: words.figure,
      unit: words.unit,
      layers: layers,
      muted: muted,
    );
  }
}

/// The ring itself at [progress]: an empty ring sits at the start and a
/// stopped one is drawn full.
class _RingFace extends StatelessWidget {
  const new({
    required this.colour,
    required this.state,
    required this.progress,
    required this.ticks,
  });

  final Color colour;
  final LooperMeterState state;
  final double progress;
  final int ticks;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(TrackRingBody.size),
    painter: TrackRingPainter(
      colour: colour,
      progress: switch (state) {
        LooperMeterState.empty => 0,
        LooperMeterState.stopped => 1,
        _ => progress,
      },
      ticks: ticks,
      empty: state == LooperMeterState.empty,
      stopped: state == LooperMeterState.stopped,
    ),
  );
}

/// The figure in the ring and its unit line with the layers.
class _RingFigure extends StatelessWidget {
  const new({
    required this.channel,
    required this.figure,
    required this.unit,
    required this.layers,
    required this.muted,
  });

  final int channel;
  final String figure;
  final String unit;
  final int layers;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppText(
          figure,
          key: Key('tracks_bars_$channel'),
          maxLines: 1,
          style: TextStyle(
            fontFamily: SurfaceTheme.displayFont,
            color: muted ? StagePalette.inkDim : StagePalette.ink,
            fontSize: 88,
            fontWeight: FontWeight.w800,
            fontFeatures: const [FontFeature.tabularFigures()],
            height: 1,
          ),
        ),
        const SizedBox(height: 6),
        AppText(
          '$unit · $layers ${l10n.stageLayersUnit(layers)}',
          key: Key('tracks_layers_$channel'),
          textAlign: TextAlign.center,
          maxLines: 2,
          style: const TextStyle(
            fontFamily: SurfaceTheme.displayFont,
            color: StagePalette.muted,
            fontSize: 22,
            height: 1.2,
          ),
        ),
      ],
    );
  }
}

/// Paints the ring: its track (dashed on an empty column), a dark tick at
/// each bar, the arc in the state's colour (dimmed while stopped), and the
/// white playhead dot.
class TrackRingPainter extends CustomPainter {
  /// Creates a [TrackRingPainter].
  const new({
    required this.colour,
    required this.progress,
    required this.ticks,
    required this.empty,
    required this.stopped,
  });

  /// The arc's colour.
  final Color colour;

  /// How far round the arc goes (`0..1`).
  final double progress;

  /// The bars to tick.
  final int ticks;

  /// Whether the column is empty: a dashed track, no arc, no dot.
  final bool empty;

  /// Whether the track is stopped: a full, dimmed arc and no dot.
  final bool stopped;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 400, size.height / 400);
    const centre = Offset(200, 200);
    const radius = 176.0;
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 28
      ..color = empty ? StagePalette.ringTrackEmpty : StagePalette.ringTrack;
    if (empty) {
      // The board's 18-on, 14-off dash along the circle.
      const circumference = 2 * math.pi * radius;
      var at = 0.0;
      while (at < circumference) {
        final sweep = math.min<double>(18, circumference - at) / radius;
        canvas.drawArc(
          Rect.fromCircle(center: centre, radius: radius),
          at / radius,
          sweep,
          false,
          track,
        );
        at += 32;
      }
      return;
    }
    canvas.drawCircle(centre, radius, track);
    final tick = Paint()
      ..color = StagePalette.ground
      ..strokeWidth = 4;
    for (var i = 0; i < ticks; i++) {
      final a = i / ticks * 2 * math.pi - math.pi / 2;
      canvas.drawLine(
        centre + Offset(160 * math.cos(a), 160 * math.sin(a)),
        centre + Offset(192 * math.cos(a), 192 * math.sin(a)),
        tick,
      );
    }
    final p = progress.clamp(0.0, 1.0);
    canvas.drawArc(
      Rect.fromCircle(center: centre, radius: radius),
      -math.pi / 2,
      p * 2 * math.pi,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 28
        ..color = colour.withValues(alpha: colour.a * (stopped ? 0.35 : 1)),
    );
    if (!stopped) {
      final a = p * 2 * math.pi - math.pi / 2;
      final dot = centre + Offset(radius * math.cos(a), radius * math.sin(a));
      canvas
        ..drawCircle(dot, 20, Paint()..color = StagePalette.playhead)
        ..drawCircle(
          dot,
          20,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 4
            ..color = StagePalette.ground,
        );
    }
  }

  @override
  bool shouldRepaint(TrackRingPainter oldDelegate) =>
      oldDelegate.colour != colour ||
      oldDelegate.progress != progress ||
      oldDelegate.ticks != ticks ||
      oldDelegate.empty != empty ||
      oldDelegate.stopped != stopped;
}
