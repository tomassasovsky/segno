import 'dart:typed_data';

import 'package:segno_engine/src/audio_engine.dart';
import 'package:segno_engine/src/held_image.dart';

/// Holds for an engine without the native library: each copies what
/// [exportLayer] and [exportLayerHeard] give when it is taken.
mixin CopiedHolds implements SessionIo {
  final Map<int, Map<(int, bool), Float32List>> _held = {};
  int _nextHold = 0;

  /// The holds that were taken and not released yet.
  int get holdsLeft => _held.length;

  /// Holds that read as gone, as steps given up for memory do.
  final Set<int> goneHolds = {};

  @override
  int holdImage(int channel, int ordinal) {
    _held[++_nextHold] = {
      for (var lane = 0; lane < 8; lane++) ...{
        (lane, false): exportLayer(channel, lane, ordinal),
        (lane, true): exportLayerHeard(channel, lane, ordinal),
      },
    };
    return _nextHold;
  }

  @override
  HeldRead readHeldImage(
    int hold,
    int lane, {
    bool heard = false,
    bool recorded = false,
    int offset = 0,
    Float32List? into,
  }) {
    final held = _held[hold];
    if (held == null) throw StateError('hold $hold is not held');
    if (goneHolds.contains(hold)) return const HeldGone();
    final pcm = held[(lane, heard)] ?? Float32List(0);
    final channels = heard ? 2 : 1;
    if (into == null) return HeldFrames(pcm.length ~/ channels, stamp: 1);
    final from = offset * channels;
    final left = pcm.length - from;
    final count = left < into.length ? left : into.length;
    if (count <= 0) return const HeldFrames(0, stamp: 1);
    into.setRange(0, count, pcm, from);
    return HeldFrames(count ~/ channels, stamp: 1);
  }

  @override
  ({int frames, int hz})? heldRecording(int hold) => null;

  @override
  void releaseHold(int hold) {
    if (_held.remove(hold) == null) throw StateError('hold $hold is not held');
  }
}
