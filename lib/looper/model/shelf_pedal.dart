import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/sound_board.dart';

/// A pedal of the shelf: what it adds and the entry it is.
typedef ShelfPedal = ({String name, FxLibraryChoice choice, TrackEffect entry});

/// The pedal called [name] in [PedalKind.pedals], or null for one this build
/// does not have.
ShelfPedal? shelfPedal(String name, {FxPreset? preset}) {
  final entry = fxLoneModule(name, placement: FxPlacement.post, preset: preset);
  if (entry != null) {
    return (
      name: name,
      choice: FxModuleChoice(name, preset: preset),
      entry: entry,
    );
  }
  for (final MapEntry(key: type, value: look) in kFxBuiltInLooks.entries) {
    if (look == name) {
      return (
        name: name,
        choice: FxSingleChoice(type),
        entry: BuiltInEffect(type: type),
      );
    }
  }
  return null;
}
