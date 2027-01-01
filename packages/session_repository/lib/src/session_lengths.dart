import 'dart:math' as math;

import 'package:audio_values/audio_values.dart' show LooperMode;
import 'package:segno_engine/segno_engine.dart' show kMaxLoopSeconds;
import 'package:session_repository/src/models/session.dart';

/// How a layer was recorded: its frames, and the rate they were taken at.
typedef RecordedLength = ({int frames, int rate});

/// [session], which counts its lengths in frames of the rate it was saved at,
/// with them counted at [rate] (SEG-288).
///
/// The tracks still fit their loop, frame for frame: what was so many loops
/// stays so many, and equal lengths stay equal. A loop that has a layer
/// recorded at [rate] gets the length it had then, so a session that comes
/// back to its first rate has its first lengths. [recordedOf] tells how a
/// layer was recorded.
Session sessionAtRate(
  Session session,
  int rate, {
  required RecordedLength Function(SessionLayer layer) recordedOf,
}) {
  if (session.sampleRate == rate) return session;
  final ratio = rate / session.sampleRate;
  int lengthOf(SessionLayer layer) =>
      layer.lengthFrames ?? recordedOf(layer).frames;

  final clocks = <int, _Clock>{};
  _Clock clock(int frames) =>
      clocks[frames] ??= _Clock(frames, ratio: ratio, rate: rate);
  _Clock clockOf(SessionTrack track) {
    if (track.spanFrames > 0) return clock(track.spanFrames);
    final shared = session.recordedLengthFrames > 0
        ? session.recordedLengthFrames
        : session.baseLengthFrames;
    final alone =
        session.looperMode == LooperMode.free ||
        session.looperMode == LooperMode.song;
    if (shared > 0 && !alone) return clock(shared);
    final lane = track.lanes.first;
    return clock(lengthOf(lane.layers[lane.history.undoCount]));
  }

  for (final track in session.tracks) {
    final own = clockOf(track);
    for (final layer in track.lanes.first.layers) {
      own.images.add((length: lengthOf(layer), recorded: recordedOf(layer)));
    }
  }

  // None for a layer the device could have recorded as it is.
  int? layerAt(SessionLayer layer, _Clock clock) {
    final length = clock.lengthAt(lengthOf(layer));
    return recordedOf(layer) == (frames: length, rate: rate) ? null : length;
  }

  Map<String, dynamic> laneAt(SessionLane lane, _Clock clock) {
    final json = lane.toJson();
    return {
      ...json,
      'layers': [
        for (final layer in lane.layers)
          {...layer.toJson(), 'lengthFrames': layerAt(layer, clock)},
      ],
      'history': [
        for (final entry
            in (json['history'] as List).cast<Map<String, dynamic>>())
          {
            ...entry,
            if (entry['start'] case final int start)
              'start': start.sign * clock.lengthAt(start.abs()),
          },
      ],
    };
  }

  return Session.fromJson({
    ...session.toJson(),
    'sampleRate': rate,
    'baseLengthFrames': clock(session.baseLengthFrames)
        .lengthAt(session.baseLengthFrames),
    'recordedLengthFrames': clock(session.recordedLengthFrames)
        .lengthAt(session.recordedLengthFrames),
    'tracks': [
      for (final track in session.tracks)
        {
          ...track.toJson(),
          'lengthFrames': clockOf(track).lengthAt(track.lengthFrames),
          'spanFrames': clockOf(track).lengthAt(track.spanFrames),
          'lanes': [
            for (final lane in track.lanes) laneAt(lane, clockOf(track)),
          ],
        },
    ],
  });
}

/// A length the takes on it are laid against: the loop, the span of a take
/// from another tempo, or the take itself where there is no shared loop.
class _Clock {
  new(this.frames, {required this.ratio, required this.rate});

  final int frames;

  /// The frames of the new rate to one of the old.
  final double ratio;

  /// The new rate.
  final int rate;

  /// The layers on it, each with its length at the old rate.
  final List<({int length, RecordedLength recorded})> images = [];

  /// What divides every length that fits the clock: itself, or its half where
  /// a layer is an odd number of halves.
  late final int _unit =
      images.any((i) => i.length * 2 % frames == 0 && i.length % frames != 0)
      ? frames ~/ 2
      : frames;

  late final int _unitAt = _at(
    _unit,
    images.where((image) => image.length % _unit == 0),
    // The clock itself is two of its halves, also with no image that long.
    most: frames ~/ _unit,
  );

  /// What [length] is at the new rate.
  int lengthAt(int length) {
    if (length == 0) return 0;
    if (length % _unit == 0) return length ~/ _unit * _unitAt;
    return _at(length, images.where((image) => image.length == length));
  }

  /// What [unit] is at the new rate, as the first of [whole] that was recorded
  /// at that rate has it, or else by the ratio of the rates. Each of [whole]
  /// is a number of units long, and the longest, or [most] units, still fits in
  /// the engine.
  int _at(
    int unit,
    Iterable<({int length, RecordedLength recorded})> whole, {
    int most = 1,
  }) {
    final exact = unit * ratio;
    var at = exact.round();
    var longest = most;
    for (final image in whole) {
      longest = math.max(longest, image.length ~/ unit);
    }
    for (final (:length, :recorded) in whole) {
      final units = length ~/ unit;
      // The session's length was rounded to a frame of the other rate.
      if (recorded.rate == rate &&
          recorded.frames % units == 0 &&
          (recorded.frames ~/ units - exact).abs() <= math.max(1, ratio)) {
        at = recorded.frames ~/ units;
        break;
      }
    }
    return at.clamp(1, rate * kMaxLoopSeconds ~/ longest);
  }
}
