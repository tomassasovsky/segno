import 'dart:typed_data';

/// Recorded audio a loop is loaded from, read a block at a time (SEG-288), so
/// that a session of any length is opened without its audio in the app's
/// memory.
abstract class RecordedAudio {
  /// Creates a [RecordedAudio].
  const new({
    required this.frames,
    this.channels = 1,
    this.sampleRate,
    int? lengthFrames,
  }) : lengthFrames = lengthFrames ?? frames;

  /// The frames it holds.
  final int frames;

  /// The rate it was recorded at; null for the device's.
  final int? sampleRate;

  /// How long it is in its loop, in frames of the device's rate.
  final int lengthFrames;

  /// Samples per frame, interleaved.
  final int channels;

  /// Its samples from the start, in blocks of whole frames. A block is only
  /// good until the next one is asked for. The stream fails when the recording
  /// cannot be read to its end.
  Stream<Float32List> blocks();
}

/// Recorded audio that is in memory already.
class RecordedSamples extends RecordedAudio {
  /// Creates a [RecordedSamples] of interleaved [samples].
  new(this.samples, {super.channels})
    : super(frames: samples.length ~/ channels);

  /// The samples.
  final Float32List samples;

  @override
  Stream<Float32List> blocks() => Stream.value(samples);
}
