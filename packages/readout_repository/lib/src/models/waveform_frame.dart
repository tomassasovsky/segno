import 'dart:typed_data';

/// A loop waveform frame pushed from the main window: the loop peaks plus the
/// playhead position.
typedef WaveformFrame = ({
  Float32List samples,
  double progress,
  String selectedTrack,
});

/// Merges an incoming `waveform` [payload] onto the [previous] frame.
///
/// A payload with no `samples` key is a **progress-only push**: the main
/// window sends the peaks only when they change (see the screen link's
/// `waveformFramePayload`), because through steady playback the loop-indexed
/// buffer stands still and only the playhead moves. Carrying [previous]'s
/// samples forward is what makes that safe — reading an absent key as an
/// empty buffer would blank the waveform on every frame the peaks did not
/// change, which is most of them.
///
/// Pure so the hold can be proven without a second engine.
WaveformFrame waveformFrameFrom(
  Map<Object?, Object?> payload,
  WaveformFrame previous,
) {
  final progress = payload['progress'];
  final selectedTrack = payload['selectedTrack'];
  final samples = payload['samples'];
  return (
    // `is Float32List` covers the absent key and the garbled value in one
    // test: a frame with no `samples` is the ordinary progress-only push, and
    // one carrying something that is not a buffer is a frame that arrived
    // damaged. Both hold what is on screen.
    samples: samples is Float32List ? samples : previous.samples,
    // Every field degrades to what is already on screen rather than throwing
    // OR resetting: this crosses an engine boundary as a loose map, and a
    // malformed frame must neither take the second screen down mid-set nor
    // snap the playhead back to the loop start. Hence `is num` / `is String`
    // rather than casts — a present-but-wrong value is the shape a garbled
    // frame actually takes; an absent key is the easy case.
    progress: progress is num ? progress.toDouble() : previous.progress,
    selectedTrack: selectedTrack is String
        ? selectedTrack
        : previous.selectedTrack,
  );
}

/// A frame with nothing in it: what the readout holds before the first push
/// and after the main screen hides it.
final WaveformFrame emptyWaveformFrame = (
  samples: Float32List(0),
  progress: 0,
  selectedTrack: '',
);

/// How far in from each side of the readout's panel its visible area starts,
/// in whole panel pixels: what the console's metal covers.
typedef ReadoutVisibleArea = ({int left, int top, int right, int bottom});

/// A touch calibration step on the readout: the `target` to tap, in the
/// readout's normalized coordinates, and the `label` saying which step it is.
typedef ReadoutCalibration = ({({double x, double y}) target, String label});
