import 'package:edit_repository/edit_repository.dart';

const gridSource = EditSource(takeId: 'take-1', folder: '/takes/take-1');

/// The frames of a bar of [gridEdit].
const bar = 1000;

/// The frames of one of its columns: a time round of four bars.
const int round = bar * 4;

/// The frames of 5 ms at its rate.
const join = 10;

EditCell cellAt(
  int column, {
  bool on = true,
  List<int>? barMap,
  bool ringing = false,
}) => EditCell(on: on, from: column * round, barMap: barMap, ringing: ringing);

/// An edit of a take that begins with its first loop.
///
/// Each of [rows] is a looper track, with a letter for each column it sounds in
/// and a dot for each of the others. Each of [live] is an input, which the
/// console can make again when [areRemade]. The parts are
/// the letters in [parts], neighbours of one letter together.
TakeEdit gridEdit(
  List<String> rows, {
  List<String> live = const [],
  bool areRemade = false,
  String? parts,
}) {
  final all = [...rows, ...live];
  final names = parts ?? '-' * all.first.length;
  final columns = <EditColumn>[];
  for (var column = 0; column < names.length; column++) {
    final isNew = columns.isNotEmpty && columns.last.name != names[column];
    columns.add(
      EditColumn(
        part: columns.isEmpty ? 0 : columns.last.part + (isNew ? 1 : 0),
        name: names[column],
        start: column * round,
        length: round,
        roundLength: round,
        cells: [for (final row in all) cellAt(column, on: row[column] != '.')],
      ),
    );
  }
  return TakeEdit(
    source: gridSource,
    sampleRate: 2000,
    frames: names.length * round,
    bars: 4,
    tracks: [
      for (final (index, _) in all.indexed)
        EditTrack(
          name: 'Track ${index + 1}',
          channel: index < rows.length ? index : null,
          input: areRemade && index >= rows.length ? index - rows.length : null,
          lanes: [
            EditLane(
              files: ['stems/wet/track$index-lane0.wav'],
              dry: index < rows.length
                  ? 'stems/dry/track$index-lane0.wav'
                  : null,
            ),
          ],
        ),
    ],
    columns: columns,
  );
}

extension GridChange on TakeEdit {
  /// This edit with [cell] in place of the one at [column] of [track].
  TakeEdit withCell(int column, EditCell cell, {int track = 0}) => copyWith(
    columns: [
      for (final (index, it) in columns.indexed)
        if (index == column)
          it.copyWith(cells: [...it.cells]..[track] = cell)
        else
          it,
    ],
  );
}
