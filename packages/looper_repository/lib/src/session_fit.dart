import 'dart:math' as math;

import 'package:audio_values/audio_values.dart';
import 'package:looper_repository/src/engine_contract.dart';
import 'package:looper_repository/src/models/session_rig.dart';

/// The bytes an image of `frames` takes on one lane, with `heard` those of its
/// heard image.
typedef ImageBytes = int Function(int frames, {bool heard});

/// The bytes the loops of [tracks] take, without their Undo and Redo steps.
int loopBytes(List<SessionRigTrack> tracks, ImageBytes bytesOf) => [
  for (final track in tracks)
    _stepBytes(track, track.lanes.first.liveIndex, bytesOf),
].fold(0, (sum, bytes) => sum + bytes);

/// [tracks] with as many of their Undo and Redo steps as fit in [room] bytes
/// beside the loops (SEG-300).
///
/// Steps go as the engine gives them up while it records: the oldest Undo step
/// of the track that has the most, since a session does not keep the order of
/// the steps across tracks, and once those are gone the farthest Redo step.
List<SessionRigTrack> fitSteps(
  List<SessionRigTrack> tracks, {
  required int room,
  required ImageBytes bytesOf,
}) {
  final fitted = [...tracks];
  int most(int Function(TrackHistory history) steps) {
    var best = -1;
    var count = 0;
    for (final (i, track) in fitted.indexed) {
      final has = steps(track.lanes.first.history);
      if (has <= count) continue;
      best = i;
      count = has;
    }
    return best;
  }

  var bytes = 0;
  for (final track in tracks) {
    bytes += _trackBytes(track, bytesOf);
  }
  while (bytes > room) {
    final undo = most((history) => history.undoCount);
    final at = undo < 0 ? most((history) => history.redoCount) : undo;
    if (at < 0) break;
    bytes -= _trackBytes(fitted[at], bytesOf);
    fitted[at] = _withoutStep(fitted[at], undo: undo >= 0);
    bytes += _trackBytes(fitted[at], bytesOf);
  }
  return fitted;
}

int _trackBytes(SessionRigTrack track, ImageBytes bytesOf) {
  var bytes = 0;
  for (var i = 0; i < track.lanes.first.layers.length; i++) {
    bytes += _stepBytes(track, i, bytesOf);
  }
  return bytes;
}

int _stepBytes(SessionRigTrack track, int ordinal, ImageBytes bytesOf) {
  var bytes = 0;
  for (final lane in track.lanes) {
    bytes += bytesOf(lane.layers[ordinal].frames);
    if (lane.heardAt(ordinal) case final heard?) {
      bytes += bytesOf(heard.frames, heard: true);
    }
  }
  return bytes;
}

/// [track] without its oldest Undo step, or else without its farthest Redo
/// step.
SessionRigTrack _withoutStep(SessionRigTrack track, {required bool undo}) {
  final history = track.lanes.first.history;
  final first = undo ? 1 : 0;
  final kept = undo
      ? _withoutOldest(history)
      : TrackHistory(
          history.entries.sublist(0, history.entries.length - 1),
          undoCount: history.undoCount,
        );
  return track.withSteps(kept, first: first);
}

/// [history] without its oldest Undo step. A Peel no longer counts one that
/// went, and a Redo that needed the step goes with it.
TrackHistory _withoutOldest(TrackHistory history) {
  final undoCount = history.undoCount - 1;
  final entries = <HistoryEntry>[];
  var peels = 0;
  for (final (i, entry) in history.entries.skip(1).indexed) {
    if (i >= undoCount || entry.kind != HistoryKind.peel) {
      entries.add(entry);
      peels = 0;
      continue;
    }
    entries.add(
      HistoryEntry(entry.kind, skipped: math.min(entry.skipped, peels)),
    );
    peels++;
  }
  var kept = TrackHistory(entries, undoCount: undoCount);
  while (kept.redoCount > 0 && kept.toEngine.malformation != null) {
    entries.removeLast();
    kept = TrackHistory([...entries], undoCount: undoCount);
  }
  return kept;
}
