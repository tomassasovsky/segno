import 'package:edit_repository/edit_repository.dart';

/// Between the places in the columns that the player tells and frames.
extension EditPlaces on TakeEdit {
  /// The frame at [column], where 2.5 is the middle of the third one.
  int frameAt(double column) {
    final place = column.clamp(0, columns.length).toDouble();
    final index = place.floor();
    if (index == columns.length) return length;
    return startOf(index) + ((place - index) * columns[index].length).round();
  }

  /// The place in the columns of [frame].
  double columnAt(int frame) {
    var start = 0;
    for (final (index, EditColumn(:length)) in columns.indexed) {
      if (frame < start + length) return index + (frame - start) / length;
      start += length;
    }
    return columns.length.toDouble();
  }

  /// How long [frames] of it take.
  Duration timeOf(int frames) => Duration(
    microseconds: frames * Duration.microsecondsPerSecond ~/ sampleRate,
  );

  /// Where [position] is in all of it, 0 to 1.
  double placeOf(Duration position) =>
      (position.inMicroseconds / timeOf(length).inMicroseconds).clamp(0, 1);
}
