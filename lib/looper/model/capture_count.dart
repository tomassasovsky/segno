import 'dart:math' as math;

import 'package:looper_repository/looper_repository.dart';

/// What a recording take's count shows (#1936), quantised to what changes on
/// screen: the bar being recorded and the bars the take will have, or the
/// whole seconds a take with no bar grid has run, with the whole bars the
/// beat analysis estimates so far (`approxBars`, 0 with no estimate).
typedef CaptureCount = ({int bar, int ofBars, int seconds, int approxBars});

/// No take in flight.
const CaptureCount kNoCaptureCount = (
  bar: 0,
  ofBars: 0,
  seconds: 0,
  approxBars: 0,
);

/// [capture]'s count. With a bar length ([framesPerBar]) it counts bars: the
/// bar being recorded, from 1, and the bars of the target when the take has
/// one (a part of a bar at its end counts as a bar). Without, it counts the
/// seconds captured at [sampleRate], and the whole bars captured at the beat
/// analysis's estimate ([estimateFramesPerBar], null with none).
CaptureCount captureCountOf(
  TakeCapture capture, {
  required double? framesPerBar,
  required int sampleRate,
  double? estimateFramesPerBar,
}) {
  if (framesPerBar != null && framesPerBar > 0) {
    final ofBars = targetBarsOf(capture, framesPerBar).ceil();
    final bar = capture.frames ~/ framesPerBar + 1;
    // The seam's crossfade captures a few frames past the target.
    return (
      bar: ofBars > 0 && bar > ofBars ? ofBars : bar,
      ofBars: ofBars,
      seconds: 0,
      approxBars: 0,
    );
  }
  final estimate = estimateFramesPerBar;
  return (
    bar: 0,
    ofBars: 0,
    seconds: sampleRate > 0 ? capture.frames ~/ sampleRate : 0,
    approxBars: estimate != null && estimate > 0
        ? capture.frames ~/ estimate
        : 0,
  );
}

/// [capture]'s target in bars of [framesPerBar] frames, `0` without a target.
/// A length within a hundredth of a bar of a whole count is that count: the
/// tempo's rounding is not a part of a bar.
double targetBarsOf(TakeCapture capture, double framesPerBar) =>
    _wholeOr(capture.targetFrames / framesPerBar);

double _wholeOr(double bars) {
  final whole = bars.roundToDouble();
  return whole > 0 && (bars - whole).abs() < 0.01 ? whole : bars;
}

/// A take as blocks: how many bars it draws, where in them its audio begins,
/// and how many bars it fills from there (`2.5` from `0` is two full blocks
/// and half the third). A take pressed inside a loop begins there and wraps
/// round to its first block.
typedef TakeBlocks = ({int bars, double from, double filled});

/// [capture]'s blocks, one for each bar [captureCountOf] counts with the same
/// arguments: the bars so far with the last one filling, the target's bars
/// filling to its end, or the estimated bars, all full. A take whose bars
/// nothing counts is one block: full, or filling toward its target.
///
/// A take over a running loop draws the bars of the loops it has reached and
/// fills them where it plays, so its blocks line up with the blocks of the
/// loops beside it, and with its own once it is recorded (SEG-247).
TakeBlocks takeBlocksOf(
  TakeCapture capture, {
  required double? framesPerBar,
  required int sampleRate,
  double? estimateFramesPerBar,
}) {
  final span = capture.spanFrames;
  if (span > 0) {
    final bars = framesPerBar != null && framesPerBar > 0
        ? math.max(_wholeOr(span / framesPerBar).ceil(), 1)
        : 1;
    return (
      bars: bars,
      from: (capture.placeFrames - capture.frames) % span / span * bars,
      filled: math.min<double>(capture.frames / span, 1) * bars,
    );
  }
  final count = captureCountOf(
    capture,
    framesPerBar: framesPerBar,
    sampleRate: sampleRate,
    estimateFramesPerBar: estimateFramesPerBar,
  );
  if (count.bar > 0) {
    final soFar = capture.frames / framesPerBar!;
    if (count.ofBars == 0) return (bars: count.bar, from: 0, filled: soFar);
    // The last block fills to the target's end, also when the target ends
    // inside a bar.
    final target = targetBarsOf(capture, framesPerBar);
    final before = count.ofBars - 1;
    final filled = soFar <= before
        ? soFar
        : before + math.min<double>(1, (soFar - before) / (target - before));
    return (bars: count.ofBars, from: 0, filled: filled);
  }
  if (count.approxBars > 0) {
    return (
      bars: count.approxBars,
      from: 0,
      filled: count.approxBars.toDouble(),
    );
  }
  return (
    bars: 1,
    from: 0,
    filled: capture.targetFrames > 0 ? capture.progress : 1,
  );
}

/// One bar in frames at the beat analysis's estimate [bpm] (#1936), in
/// [tsNum] beats at [sampleRate]; null with no estimate.
double? estimateFramesPerBar(double bpm, int tsNum, int sampleRate) =>
    bpm > 0 && tsNum > 0 && sampleRate > 0
    ? sampleRate * 60 / bpm * tsNum
    : null;

/// [seconds] as the stage's elapsed time: `0:07`, `1:32`.
String elapsedFigure(int seconds) =>
    '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
