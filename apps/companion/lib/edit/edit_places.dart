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
}
