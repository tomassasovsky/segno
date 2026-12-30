import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';

/// The family for what is plugged in, by its name in lower case. The console
/// sends the names in the language of the app, so each is here in both.
const Set<String> _voice = {'vocal', 'voz'};
const Set<String> _guitar = {'guitar', 'guitarra'};
const Set<String> _other = {'studio', 'estudio'};

/// Where the choice of a sound starts.
extension SoundFamilies on SoundsState {
  /// The place in [families] of the sound that the board has. For a board
  /// without one it is what the console would open: the family that suits the
  /// input, or the first input of the track.
  int familyIn(List<SoundFamily> families) {
    if (board?.sound.id case final id?) {
      final has = families.indexWhere(
        (family) => family.sounds.any((sound) => sound.id == id),
      );
      if (has >= 0) return has;
    }
    final source = input ?? inputs[track?.inputs.firstOrNull];
    final names = switch (source?.source) {
      InputSource.mic => _voice,
      InputSource.guitar => _guitar,
      _ => _other,
    };
    final suits = families.indexWhere(
      (family) => names.contains(family.name.toLowerCase()),
    );
    return suits < 0 ? 0 : suits;
  }
}
