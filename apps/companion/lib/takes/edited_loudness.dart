import 'dart:math' as math;
import 'dart:typed_data';

import 'package:companion/edit/edit_places.dart';
import 'package:companion/edit/grid/edit_wave.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:equatable/equatable.dart';

/// How loud each track of an edited take is over its length, before the level
/// of the track. It is another one only when the edit sounds different.
class EditedLoudness extends Equatable {
  /// The one of an edit. The pictures are those of its tracks over the take as
  /// it was played, and the dry ones those of the tracks without their pedals.
  new({required this._edit, required this._pictures, required this._dry});

  final TakeEdit _edit;
  final List<Uint8List> _pictures;
  final Map<int, EditPicture> _dry;

  late final List<_Drawn> _wetDrawn = [
    for (final peaks in _pictures)
      _Drawn(
        EditPicture(
          framesPerPeak: math.max(1, _edit.frames ~/ peaks.length),
          peaks: peaks,
        ),
      ),
  ];
  late final Map<int, _Drawn> _dryDrawn = _dry.map(
    (track, picture) => MapEntry(track, _Drawn(picture)),
  );

  /// How loud the track at [track] is from the place [at] on, 0 to 1, for
  /// [step] of the whole edit.
  double of(int track, double at, {required double step}) {
    final place = _edit.columnAt((at * _edit.length).floor());
    final column = math.min(place.floor(), _edit.columns.length - 1);
    final EditColumn(:cells, :length) = _edit.columns[column];
    final drawn = cells[track].dry ? _dryDrawn[track] : _wetDrawn[track];
    if (drawn == null) return 0;
    final from = place - column;
    final square = (column: column, track: track);
    return EditWave.of(
          _edit,
          square,
          drawn.picture,
        ).loudnessIn(from, from + step * _edit.length / length) *
        drawn.loudest;
  }

  /// The loudest points of the track at [track], 0 to 255, evenly over the
  /// edit and as many as its picture has.
  Uint8List peaksOf(int track) {
    final count = _pictures[track].length;
    return Uint8List.fromList([
      for (var i = 0; i < count; i++)
        (of(track, i / count, step: 1 / count) * 255).round().clamp(0, 255),
    ]);
  }

  @override
  List<Object?> get props => [
    _edit.columns,
    [for (final track in _edit.tracks) track.late],
    _pictures,
    _dry,
  ];
}

/// A picture, and how loud its loudest place is, 0 to 1: beside each other the
/// quiet tracks stay quiet.
class _Drawn {
  new(EditPicture picture)
    : picture = TrackPicture(picture),
      loudest = picture.peaks.fold(1, math.max) / 255;

  final TrackPicture picture;
  final double loudest;
}
