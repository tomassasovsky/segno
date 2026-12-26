import 'package:looper_repository/looper_repository.dart';

/// Starts every track of [state] that holds audio, on the loop's next top
/// and from its own beginning when [aligned]. Song and Band play one section
/// at a time (#1077, #1323): a Play for each would start the first and leave
/// the last waiting to replace it, so every other track (Band's rhythm)
/// starts and one section, the last that sounded.
///
/// [unmute] runs first on each track it starts; one it refuses is left as it
/// was. Returns whether every track was accepted, and false with none.
bool playAllTracks(
  LooperRepository looper,
  LooperState state, {
  required bool aligned,
  bool Function(int channel)? unmute,
}) {
  final content = state.tracks.where((track) => track.hasContent);
  final section = state.sectionToStart(
    content.where((track) => state.isSection(track.channel)),
  );
  final playing = [
    for (final track in content)
      if (!state.isSection(track.channel) || track.channel == section) track,
  ];
  var accepted = playing.isNotEmpty;
  for (final track in playing) {
    final channel = track.channel;
    if (unmute != null && !unmute(channel)) {
      accepted = false;
      continue;
    }
    // A Play on a track that already waits to start calls that off, and one
    // on a section that sounds, or waits to follow another, calls off the
    // request behind it.
    if (track.wait == TrackWait.start) continue;
    if (channel == section &&
        track.wait == null &&
        (track.isRunning ||
            track.isCapturing ||
            channel == state.songWaitingSection)) {
      continue;
    }
    if (!looper.play(channel: channel, aligned: aligned).isOk) {
      accepted = false;
    }
  }
  return accepted;
}
