import 'dart:math' as math;

import 'package:audio_values/audio_values.dart'
    show HistoryEntry, LooperMode, TrackHistory;
import 'package:session_repository/src/models/session.dart';

/// How a layer was recorded: its frames, and the rate they were taken at.
typedef RecordedLength = ({int frames, int rate});

/// [session], which counts its lengths in frames of the rate it was saved at,
/// with them counted at [rate] (SEG-288).
///
/// The tracks still fit their loop, frame for frame: what was so many loops
/// stays so many, and equal lengths stay equal. A loop gets its length from how
/// its layers were recorded, so a session that comes back to its first rate has
/// its first lengths, whatever rates it was saved at meanwhile; the steps of a
/// length edit can be a few frames off when one of them was undone there.
///
/// A device limits its loops to a number of whole minutes. What kept to one
/// keeps to it at the new rate. Where a loop was halved from such a length, it
/// can give way for that by up to a thousandth, and then comes back to its
/// first rate that much shorter. [recordedOf] tells how a layer was recorded.
Session sessionAtRate(
  Session session,
  int rate, {
  required RecordedLength Function(SessionLayer layer) recordedOf,
}) {
  if (session.sampleRate == rate) return session;
  final ratio = rate / session.sampleRate;
  int lengthOf(SessionLayer layer) =>
      layer.lengthFrames ?? recordedOf(layer).frames;

  // The most [length] can be at the new rate: the minutes it is within.
  final minute = session.sampleRate * 60;
  int mostOf(int length) => math.max(1, (length / minute).ceil()) * rate * 60;

  final clocks = <int, _Clock>{};
  _Clock clock(int frames) => clocks[frames] ??= _Clock(
    frames,
    ratio: ratio,
    rate: rate,
    mostOf: mostOf,
  );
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

  // What plays first: it says how long the loop is before any step does.
  for (final plays in [true, false]) {
    for (final track in session.tracks) {
      final lane = track.lanes.first;
      for (final (i, layer) in lane.layers.indexed) {
        if ((i == lane.undoCount) != plays) continue;
        clockOf(track).images.add((
          length: lengthOf(layer),
          recorded: recordedOf(layer),
          // A step of the only track takes the loop along to its own length.
          fits: plays || session.tracks.length > 1,
        ));
      }
    }
  }

  // Each image from the one beside it, from the one that plays outwards: a
  // length edit is undone and redone only between lengths that are still twice
  // and half of each other.
  List<int> lengthsAt(SessionTrack track) {
    final clock = clockOf(track);
    final lane = track.lanes.first;
    final lengths = [for (final layer in lane.layers) lengthOf(layer)];
    final live = lane.undoCount;
    final at = [for (final length in lengths) clock.lengthAt(length)];
    for (var i = live - 1; i >= 0; i--) {
      at[i] = _edited(lengths[i + 1], at[i + 1], lengths[i]) ?? at[i];
    }
    for (var i = live + 1; i < lengths.length; i++) {
      at[i] = _edited(lengths[i - 1], at[i - 1], lengths[i]) ?? at[i];
    }
    return at;
  }

  // Half of a loop is rounded up, so what it is the half of can come out
  // longer than it was: the longest loop a device takes would be too long for
  // this one. The clock gives way by a frame until every step fits. A frame
  // often changes nothing yet, since the half of it is rounded up too. Where a
  // thousandth of it does not do, the step does not hang on the clock.
  for (final track in session.tracks) {
    final steps = track.lanes.first.layers;
    bool fits() {
      final at = lengthsAt(track);
      return steps.indexed.every(
        (step) => at[step.$1] <= mostOf(lengthOf(step.$2)),
      );
    }

    final clock = clockOf(track);
    if (fits()) continue;
    // The longest that fits. No step gets longer as the clock gets shorter.
    final whole = clock.unitAt;
    var fitting = math.max(1, whole - whole ~/ 1000 - 1);
    clock.unitAt = fitting;
    if (!fits()) {
      clock.unitAt = whole;
      continue;
    }
    var tooLong = whole;
    while (tooLong - fitting > 1) {
      clock.unitAt = (fitting + tooLong) ~/ 2;
      if (fits()) {
        fitting = clock.unitAt;
      } else {
        tooLong = clock.unitAt;
      }
    }
    clock.unitAt = fitting;
  }

  SessionLayer layerAt(SessionLayer layer, int length) => SessionLayer(
    file: layer.file,
    identity: layer.identity,
    heard: layer.heard,
    heardIdentity: layer.heardIdentity,
    // None for a layer the device could have recorded as it is.
    lengthFrames: recordedOf(layer) == (frames: length, rate: rate)
        ? null
        : length,
  );

  SessionLane laneAt(
    SessionLane lane,
    List<int> lengths,
    _Clock clock,
  ) => lane.withLayers(
    [for (final (i, layer) in lane.layers.indexed) layerAt(layer, lengths[i])],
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
      for (final (track, lengths) in [
        for (final track in session.tracks) (track, lengthsAt(track)),
      ])
        {
          ...track.toJson(),
          'lengthFrames': clockOf(track).lengthAt(track.lengthFrames),
          'spanFrames': clockOf(track).lengthAt(track.spanFrames),
          'lanes': [
            for (final lane in track.lanes)
              laneAt(lane, lengths, clockOf(track)).toJson(),
          ],
        },
    ],
  });
}

/// What a step of [length] frames is at the new rate, beside one of [beside]
/// frames that is [besideAt] there: as long, half of it, rounded up, or what
/// that is the half of. Null where no length edit leads from one to the other.
int? _edited(int beside, int besideAt, int length) {
  if (length == beside) return besideAt;
  if (length == (beside + 1) ~/ 2) return (besideAt + 1) ~/ 2;
  final short = beside * 2 - length;
  return short == 0 || short == 1 ? besideAt * 2 - short : null;
}

/// A length the takes on it are laid against: the loop, the span of a take
/// from another tempo, or the take itself where there is no shared loop.
class _Clock {
  new(
    this.frames, {
    required this.ratio,
    required this.rate,
    required this.mostOf,
  });

  final int frames;

  /// The frames of the new rate to one of the old.
  final double ratio;

  /// The new rate.
  final int rate;

  /// The most that a length of the old rate can be at the new one.
  final int Function(int length) mostOf;

  /// The layers on it, each with its length at the old rate, and whether that
  /// has to fit the clock.
  final List<({int length, RecordedLength recorded, bool fits})> images = [];

  /// What divides every length that fits the clock: itself, or its half where
  /// a layer is an odd number of halves.
  late final int _unit =
      images.any(
        (i) => i.fits && i.length * 2 % frames == 0 && i.length % frames != 0,
      )
      ? frames ~/ 2
      : frames;

  /// What [_unit] is at the new rate.
  late int unitAt = _at(
    _unit,
    [
      for (final (:length, :recorded, fits: _) in images)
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
      return units * unitAt - short;
    }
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
  /// [whole] is a number of units long, and each, or [most] units, still
  /// fits in its minutes.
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
    final cap = [
      mostOf(unit * most) ~/ most,
      for (final (:units, :short, recorded: _) in whole)
        (mostOf(unit * units - short) + short) ~/ units,
    ].reduce(math.min);
    return exact.round().clamp(1, math.max(1, cap));
  }
}
