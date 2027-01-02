import 'dart:math' as math;

import 'package:edit_repository/edit_repository.dart';
import 'package:equatable/equatable.dart';

/// The picture of a track's recording, beside its loudest place: a quiet track
/// is drawn as large as a loud one.
class TrackPicture {
  new(this._picture) : _loudest = _picture.peaks.fold(1, math.max);

  /// Up to here it is the noise of an input that nobody played on.
  static const int _silence = 1;

  final EditPicture _picture;
  final int _loudest;

  int _peakIn(int from, int to) {
    final EditPicture(:framesPerPeak, :peaks) = _picture;
    final last = math.min((to / framesPerPeak).ceil(), peaks.length);
    var loudest = 0;
    for (var at = math.max(0, from ~/ framesPerPeak); at < last; at++) {
      if (peaks[at] > loudest) loudest = peaks[at];
    }
    return loudest;
  }

  /// How loud it is from one frame to another, 0 to 1.
  double loudnessIn(int from, int to) => _peakIn(from, to) / _loudest;

  /// Whether nothing was played from one frame to another. Nobody knows of a
  /// recording that could not be read, and then it is false.
  bool isSilentIn(int from, int to) =>
      _picture.peaks.isNotEmpty && _peakIn(from, to) <= _silence;
}

/// What a square sounds like over its length: its bars, its volume and its
/// fade.
class const EditWave({
  /// Compared by identity.
  required final TrackPicture picture,
  required final EditCell cell,

  /// In frames.
  required final int length,

  /// How many frames later than it was played.
  final int late = 0,

  /// How long one time round is, for the bars of [cell].
  final int? roundLength,
}) extends Equatable {
  /// The one of [square] in [edit].
  factory of(TakeEdit edit, EditSquare square, TrackPicture picture) {
    final EditColumn(:cells, :length, :roundLength) =
        edit.columns[square.column];
    return EditWave(
      picture: picture,
      cell: cells[square.track],
      length: length,
      late: edit.tracks[square.track].late,
      roundLength: roundLength,
    );
  }

  /// The same as loud as it was played, whatever the square's volume is.
  EditWave get atFullLevel => EditWave(
    picture: picture,
    cell: cell.copyWith(gain: 1),
    length: length,
    late: late,
    roundLength: roundLength,
  );

  /// How loud it is from one place of it to another, both 0 to 1. It is 0
  /// where nothing sounds.
  double loudnessIn(double from, double to) {
    if (!cell.on) return 0;
    var start = (from * length).round();
    final span = ((to - from) * length).round();
    if ((cell.barMap, roundLength) case (final map?, final round?)) {
      final count = map.length;
      final bar = math.min(start * count ~/ round, count - 1);
      final source = map[bar];
      if (source == EditCell.silentBar) return 0;
      start += (source - bar) * round ~/ count;
    }
    start += cell.from - late;
    final fade = cell.fadeFrom + (cell.fadeTo - cell.fadeFrom) * from;
    return picture.loudnessIn(start, start + span) * cell.gain * fade;
  }

  @override
  List<Object?> get props => [picture, cell, length, late, roundLength];
}
