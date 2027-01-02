import 'package:edit_repository/src/take_edit.dart';
import 'package:edit_repository/src/track_pedals.dart';

/// How many sounds from before a track remembers: as many as steps can be taken
/// back.
const int _maxBefore = 60;

/// What can be changed in a whole track of an edit. Each gives a new edit.
extension TrackMoves on TakeEdit {
  /// The most that a track can be moved, either way.
  static const Duration maxLate = Duration(milliseconds: 100);

  /// Changes what is given of the track at [track]. [late] is in frames, and
  /// stops at [maxLate].
  TakeEdit mixTrack(
    int track, {
    double? level,
    double? pan,
    int? late,
    bool? muted,
    bool? alone,
  }) {
    final most = sampleRate * maxLate.inMilliseconds ~/ 1000;
    return _change(
      track,
      (it) => it.copyWith(
        level: level,
        pan: pan,
        late: late?.clamp(-most, most),
        muted: muted,
        alone: alone,
      ),
    );
  }

  /// Puts [chains] on the track at [track]: every chain of it, as it is to be.
  /// Until [nameSound] says what they sound like, the track goes on as it was.
  ///
  /// It does nothing to a track without a place at the console.
  TakeEdit setPedals(int track, PedalChains chains) => _change(track, (it) {
    if (it.place == null || (it.pedals?.areIn(chains) ?? false)) return it;
    return it.withPedals(
      TrackPedals(
        chains: chains,
        before: [...?it.pedals?.sounded.take(_maxBefore)],
      ),
    );
  });

  /// Takes the changed pedals off the track at [track]: it is as it was played.
  TakeEdit resetPedals(int track) =>
      _change(track, (it) => it.withPedals(null));

  /// Says that the track at [track] sounds as [sound] through [chains], or with
  /// null that this is how it was played. It does nothing to a track that has
  /// other pedals by now.
  ///
  /// This is no step of the player: see `EditHistory.nameSound`.
  TakeEdit nameSound(int track, PedalChains chains, RemadeSound? sound) =>
      _change(track, (it) {
        final pedals = it.pedals;
        if (pedals == null || !pedals.areIn(chains)) return it;
        if (sound == null) return it.withPedals(null);
        if (sound == pedals.sound) return it;
        return it.withPedals(
          TrackPedals(chains: chains, sound: sound, before: pedals.sounded),
        );
      });

  TakeEdit _change(int track, EditTrack Function(EditTrack track) change) =>
      copyWith(
        tracks: [
          for (final (index, it) in tracks.indexed)
            if (index == track) change(it) else it,
        ],
      );
}
