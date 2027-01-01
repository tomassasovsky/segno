import 'dart:math' as math;

import 'package:audio_values/audio_values.dart'
    show HistoryEntry, LooperMode, TrackHistory;
import 'package:segno_engine/segno_engine.dart' show kMaxLoopSeconds;
import 'package:session_repository/src/models/session.dart';

/// How a layer was recorded: its frames, and the rate they were taken at.
typedef RecordedLength = ({int frames, int rate});

/// [session], which counts its lengths in frames of the rate it was saved at,
/// with them counted at [rate] (SEG-288).
///
/// The tracks still fit their loop, frame for frame: what was so many loops
/// stays so many, and equal lengths stay equal. A loop gets its length from how
/// its layers were recorded, so a session that comes back to its first rate has
/// its first lengths, whatever rates it was saved at meanwhile. [recordedOf]
/// tells how a layer was recorded.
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

  SessionLayer layerAt(SessionLayer layer, _Clock clock) {
    final length = clock.lengthAt(lengthOf(layer));
    return SessionLayer(
      file: layer.file,
      identity: layer.identity,
      heard: layer.heard,
      heardIdentity: layer.heardIdentity,
      // None for a layer the device could have recorded as it is.
      lengthFrames: recordedOf(layer) == (frames: length, rate: rate)
          ? null
          : length,
    );
  }

  SessionLane laneAt(SessionLane lane, _Clock clock) => lane.withLayers(
    [for (final layer in lane.layers) layerAt(layer, clock)],
    history: TrackHistory([
      for (final entry in lane.history.entries)
        HistoryEntry(
          entry.kind,
          skipped: entry.skipped,
          start: entry.start.sign * clock.lengthAt(entry.start.abs()),
        ),
    ], undoCount: lane.history.undoCount),
  );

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
            for (final lane in track.lanes)
              laneAt(lane, clockOf(track)).toJson(),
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
    [
      for (final (:length, :recorded) in images)
        if (_unitsIn(length) case (:final units, :final short)?)
          (units: units, short: short, recorded: recorded),
    ],
    // The clock itself is two of its halves, also with no image that long.
    most: frames ~/ _unit,
  );

  /// What [length] is at the new rate.
  int lengthAt(int length) {
    if (length == 0) return 0;
    if (_unitsIn(length) case (:final units, :final short)?) {
      return units * _unitAt - short;
    }
    // A step that was halved from here on stays the half, rounded up.
    var half = _unit;
    var at = _unitAt;
    while (half > length) {
      half = (half + 1) ~/ 2;
      at = (at + 1) ~/ 2;
    }
    if (half == length) return at;
    return _at(length, [
      for (final image in images)
        if (image.length == length)
          (units: 1, short: 0, recorded: image.recorded),
    ]);
  }

  /// How many units [length] is, or null where it is no number of them. Half
  /// of a loop is rounded up, so a length from before one or more halves can
  /// be a few frames short. The engine undoes them only when as many are
  /// missing as were then.
  ({int units, int short})? _unitsIn(int length) {
    final units = (length + _unit - 1) ~/ _unit;
    final short = units * _unit - length;
    final halved = units & (units - 1) == 0 && short < units;
    return short == 0 || halved ? (units: units, short: short) : null;
  }

  /// What [unit] is at the new rate. It is worked out from how a layer of
  /// [whole] was recorded, one at that rate if there is any: a length that was
  /// rounded at each rate it passed would be off by a few frames. Each of
  /// [whole] is a number of units long, and the longest, or [most] units,
  /// still fits in the engine.
  int _at(
    int unit,
    List<({int units, int short, RecordedLength recorded})> whole, {
    int most = 1,
  }) {
    var exact = unit * ratio;
    for (final (:units, :short, :recorded) in [
      ...whole.where((image) => image.recorded.rate == rate),
      ...whole.where((image) => image.recorded.rate != rate),
    ]) {
      final made = (recorded.frames + short) / units * rate / recorded.rate;
      // More than a millisecond off, it is not what the session says it is.
      if ((made - exact).abs() * 1000 > rate) continue;
      exact = made;
      break;
    }
    final longest = whole.fold(most, (n, image) => math.max(n, image.units));
    return exact.round().clamp(1, rate * kMaxLoopSeconds ~/ longest);
  }
}
