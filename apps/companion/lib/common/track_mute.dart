import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';

/// The mute of a track, which Stop uses too.
extension TrackMute on TrackInfo {
  /// Whether the player silenced it. Stop silences the tracks as well, and Play
  /// brings those back.
  bool get isMutedByPlayer => muted && !parked;

  /// Whether the player can mute it, or bring it in. A mute would end what it
  /// records.
  bool get canMute => switch (state) {
    TrackState.playing || TrackState.stopped => true,
    TrackState.empty || TrackState.recording || TrackState.overdubbing => false,
  };
}

/// Mutes tracks on the console.
extension TrackMuting on ConsoleRepository {
  /// Mutes the track at [channel], or brings it in.
  Future<void> switchTrackMute(int channel) async {
    final track = value<TrackInfo>(StateKeys.track(channel));
    if (track == null || !track.canMute) return;
    final muted = track.isMutedByPlayer;
    final to = SetTrackMute(channel: channel, muted: !muted);
    await (track.parked
        // Its mute was the one of Stop, which no command brings back, so it is
        // no step to undo.
        ? send(to)
        : edit(
            to,
            back: SetTrackMute(channel: channel, muted: muted),
          ));
  }
}

/// Which tracks play alone.
extension Soloed on ListenInfo {
  /// Whether the track at [channel] is silent because others play alone.
  bool silences(int channel) =>
      tracks.any((track) => track.solo) &&
      !(tracks.elementAtOrNull(channel)?.solo ?? false);
}
