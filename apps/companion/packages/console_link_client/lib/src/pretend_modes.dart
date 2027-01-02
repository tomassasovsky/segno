import 'package:companion_protocol/companion_protocol.dart';

/// The loop mode of the try-out console. All its loops have the same length,
/// so each mode takes them as they are.
class PretendModes {
  /// The mode that is on.
  LooperMode mode = LooperMode.multi;

  /// The track that gives the timing, when it holds a loop.
  int source = 0;

  /// The tracks that always play in Band.
  final Set<int> rhythm = {0};

  /// Whether the mode takes its timing from one track.
  bool get hasSource => mode == LooperMode.sync || mode == LooperMode.band;

  /// Why the notes of loops have no beat to move to.
  MissingBeat? get missingBeat => switch (mode) {
    LooperMode.free => MissingBeat.free,
    LooperMode.song => MissingBeat.song,
    LooperMode.multi || LooperMode.sync || LooperMode.band => null,
  };

  /// What the app is told of loops of [length] on the tracks [recorded],
  /// while they are [playing] or not.
  LoopModesInfo infoOf(
    Set<int> recorded, {
    required LoopLength length,
    required bool playing,
  }) => LoopModesInfo(
    switches: {
      for (final other in LooperMode.values)
        if (other != mode) other: ModeSwitch(stops: playing),
    },
    lengths: {for (final channel in recorded) channel: length},
    source: recorded.contains(source) ? source : recorded.firstOrNull,
    sources: {
      if (hasSource)
        for (final channel in recorded) channel: playing,
    },
    rhythm: {...rhythm},
  );
}
