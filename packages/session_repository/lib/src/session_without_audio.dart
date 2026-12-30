import 'package:audio_values/audio_values.dart';
import 'package:session_repository/src/engine_contract.dart';
import 'package:session_repository/src/models/session.dart';

/// What a track still plays when some of its files are lost (SEG-58): a state
/// the track really had, never a mix of two.
///
/// An image is the whole take as it stood after a pass, so losing one loses
/// that state and no other. The images kept are a run of the track's own,
/// with one live image and the Undo and Redo steps around it.
class TrackWithoutAudio {
  const new _({
    required this.track,
    required this.first,
    required this.live,
    required this.history,
    required this.silent,
  });

  /// What [track] plays without the files in [lost], or null when no lane has
  /// an image it can play: the track is then empty.
  ///
  /// The live image goes back over the overdubs whose image is lost, as Undo
  /// does, to where the most lanes have theirs, the newest of those. It never
  /// goes back over a length edit, which would move the take against the
  /// others, nor over a Peel, which would bring back a layer the player took
  /// out. A lane with no image there is silent.
  static TrackWithoutAudio? of(SessionTrack track, Set<String> lost) {
    if (track.lanes.isEmpty) return null;
    final history = track.lanes.first.history;
    bool has(SessionLane lane, int image) =>
        !lost.contains(lane.layers[image].file);
    int playable(int image) =>
        track.lanes.where((lane) => has(lane, image)).length;

    var live = history.undoCount;
    for (
      var image = live - 1;
      image >= 0 && history.entries[image].kind == HistoryKind.layer;
      image--
    ) {
      if (playable(image) > playable(live)) live = image;
    }
    if (playable(live) == 0) return null;
    final kept = [
      for (final lane in track.lanes)
        if (has(lane, live)) lane,
    ];
    bool whole(int image) => kept.every((lane) => has(lane, image));

    var first = live;
    while (first > 0 && whole(first - 1)) {
      first--;
    }
    // Redo starts at the live image the session was saved with.
    final redo = <HistoryEntry>[];
    if (live == history.undoCount) {
      var image = live;
      for (final entry in history.entries.skip(live)) {
        if (entry.kind != HistoryKind.peel && !whole(++image)) break;
        redo.add(entry);
      }
    }
    final undo = history.entries.sublist(first, live);
    var steps = TrackHistory([...undo, ...redo], undoCount: undo.length);
    // A Redo step can need an Undo step that is gone.
    if (steps.malformation != null) {
      steps = TrackHistory(undo, undoCount: undo.length);
    }
    return TrackWithoutAudio._(
      track: track,
      first: first,
      live: live,
      history: steps,
      silent: {
        for (final lane in track.lanes)
          if (!has(lane, live)) lane.lane,
      },
    );
  }

  /// The track as it was saved.
  final SessionTrack track;

  /// The first image kept, by its place in a lane's layers.
  final int first;

  /// The image that plays, by its place in a lane's layers.
  final int live;

  /// The Undo and Redo steps kept.
  final TrackHistory history;

  /// The lanes with nothing to play. They stay, silent: a track's lanes are
  /// loaded together, and a silent one keeps its mix and its routing.
  final Set<int> silent;

  /// Whether the track plays less than it did: without a lane, or without its
  /// last overdubs.
  bool get playsLess =>
      silent.isNotEmpty || live != track.lanes.first.history.undoCount;
}
