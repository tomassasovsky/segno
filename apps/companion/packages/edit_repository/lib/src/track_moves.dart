import 'package:edit_repository/src/take_edit.dart';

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
    return copyWith(
      tracks: [
        for (final (index, it) in tracks.indexed)
          if (index == track)
            it.copyWith(
              level: level,
              pan: pan,
              late: late?.clamp(-most, most),
              muted: muted,
              alone: alone,
            )
          else
            it,
      ],
    );
  }
}
