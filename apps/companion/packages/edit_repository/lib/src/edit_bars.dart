import 'package:daw_export/daw_export.dart';
import 'package:edit_repository/src/take_edit.dart';

/// The bars of a column.
extension EditBars on EditColumn {
  /// The frame of the column at which [bar] begins, when one time round is read
  /// as [count] bars.
  int barStart(int bar, {required int count}) => bar * roundLength! ~/ count;

  /// Where each bar is in the column, when one time round is read as [count]
  /// bars. A loop that a stop cut has fewer, the last one shorter. A stretch
  /// outside of the loops has one.
  List<FrameRange> barsOf(int count) {
    if (roundLength == null) return [(from: 0, to: length)];
    return [
      for (var bar = 0; bar < count; bar++)
        if (barStart(bar, count: count) case final from when from < length)
          (
            from: from,
            // A column can be some frames longer than a time round.
            to: switch (barStart(bar + 1, count: count)) {
              final to when bar < count - 1 && to < length => to,
              _ => length,
            },
          ),
    ];
  }
}
