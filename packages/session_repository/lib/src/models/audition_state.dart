import 'package:meta/meta.dart';

/// The audition voice as of the last processed block.
@immutable
class AuditionState {
  /// Creates an [AuditionState].
  const new({
    this.epoch = 0,
    this.frames = 0,
    this.position = 0,
    this.outputs = 0,
  });

  /// Bumps at every configure and reopen, which end a preview.
  final int epoch;

  /// The playing preview's length in frames; 0 when none plays (it ended, was
  /// stopped, or a configure, reopen, performance arm or Cut sound ended it).
  final int frames;

  /// Frames of it played.
  final int position;

  /// The output channels it sounded on in the last block, one bit per
  /// channel: every channel the output gate leaves on; 0 when none plays.
  final int outputs;

  /// The output pairs it sounds on: each pair with a channel in [outputs].
  List<int> get pairs => [
    for (var pair = 0; 2 * pair < 32; pair++)
      if (outputs & (0x3 << (2 * pair)) != 0) pair,
  ];

  /// Whether a preview is playing.
  bool get playing => frames > 0;

  @override
  bool operator ==(Object other) =>
      other is AuditionState &&
      other.epoch == epoch &&
      other.frames == frames &&
      other.position == position &&
      other.outputs == outputs;

  @override
  int get hashCode => Object.hash(epoch, frames, position, outputs);
}
