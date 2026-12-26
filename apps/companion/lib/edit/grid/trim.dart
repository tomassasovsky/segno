import 'package:edit_repository/edit_repository.dart';

/// How much of a take without loops is in its edit.
extension Trim on TakeEdit {
  /// Where its only column begins and ends in the take.
  FrameRange get kept => (
    from: columns.single.start,
    to: columns.single.start + columns.single.length,
  );

  /// It begins at [frame] of the take, at least a second before its end.
  TakeEdit beginsAt(int frame) =>
      _keep(frame.clamp(0, kept.to - _leastBefore(kept.to)), kept.to);

  /// It ends at [frame] of the take, at least a second after its start.
  TakeEdit endsAt(int frame) => _keep(
    kept.from,
    frame.clamp(kept.from + _leastBefore(frames - kept.from), frames),
  );

  /// A second, or all of the [room] when that is less.
  int _leastBefore(int room) => room < sampleRate ? room : sampleRate;

  TakeEdit _keep(int from, int to) {
    final EditColumn(:part, :name, :cells) = columns.single;
    return copyWith(
      columns: [
        EditColumn(
          part: part,
          name: name,
          start: from,
          length: to - from,
          cells: [
            for (final cell in cells)
              EditCell(
                on: cell.on,
                from: from,
                gain: cell.gain,
                fadeFrom: cell.fadeFrom,
                fadeTo: cell.fadeTo,
              ),
          ],
        ),
      ],
    );
  }
}
