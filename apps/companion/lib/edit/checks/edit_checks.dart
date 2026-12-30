import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/grid/edit_wave.dart';
import 'package:edit_repository/edit_repository.dart';

/// Something in a take that the player may want to look at.
enum EditCheck {
  /// The bars and beats are a guess from the first loop.
  beat,

  /// It is still loud where it ends.
  end,
}

/// What is to check in the take, for one that is laid out by its loops.
List<EditCheck> checksOf(EditReady ready) => [
  if (ready.hasLoops) ...[
    if (!ready.edit.beatChecked) EditCheck.beat,
    if (_stopsAtOnce(ready)) EditCheck.end,
  ],
];

/// Whether a track that is heard sounds up to the last moment.
bool _stopsAtOnce(EditReady ready) {
  final edit = ready.edit;
  final last = edit.columns.length - 1;
  final EditColumn(:cells, :length) = edit.columns[last];
  // A tenth of a second.
  final from = 1 - edit.sampleRate / 10 / length;
  return Iterable<int>.generate(edit.tracks.length).any((track) {
    final cell = cells[track];
    if (!cell.on || cell.fadeTo == 0) return false;
    if (!isHeard(edit, track) || edit.tracks[track].level == 0) return false;
    final square = (column: last, track: track);
    final picture = ready.pictureOf(square);
    // Nobody knows until its picture is there.
    if (picture == null || ready.isBlank(square)) return false;
    return EditWave.of(
          edit,
          square,
          picture,
        ).loudnessIn(from < 0 ? 0 : from, 1) >
        .02;
  });
}

/// [edit] with its last part fading out, or its last time round when it is all
/// one part.
TakeEdit fadeEnd(TakeEdit edit) {
  final last = edit.columns.length - 1;
  if (edit.parts.length > 1) return edit.fadePart(last, EditFade.fadeOut);
  final column = edit.columns[last];
  return edit.copyWith(
    columns: [
      ...edit.columns.take(last),
      column.copyWith(
        cells: [
          for (final cell in column.cells)
            cell.copyWith(fadeFrom: 1, fadeTo: 0),
        ],
      ),
    ],
  );
}
