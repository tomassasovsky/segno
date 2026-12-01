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
/// one. Without, it counts the seconds captured at [sampleRate], and the
/// whole bars captured at the beat analysis's estimate
/// ([estimateFramesPerBar], null with none).
CaptureCount captureCountOf(
  TakeCapture capture, {
  required double? framesPerBar,
  required int sampleRate,
  double? estimateFramesPerBar,
}) {
  if (framesPerBar != null && framesPerBar > 0) {
    final ofBars = capture.targetFrames > 0
        ? (capture.targetFrames / framesPerBar).round()
        : 0;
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

/// One bar in frames at the beat analysis's estimate [bpm] (#1936), in
/// [tsNum] beats at [sampleRate]; null with no estimate.
double? estimateFramesPerBar(double bpm, int tsNum, int sampleRate) =>
    bpm > 0 && tsNum > 0 && sampleRate > 0
    ? sampleRate * 60 / bpm * tsNum
    : null;

/// [seconds] as the stage's elapsed time: `0:07`, `1:32`.
String elapsedFigure(int seconds) =>
    '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
