import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/sound_families.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../sounds_console.dart';

void main() {
  group('familyIn', () {
    final families = SoundsConsole.shelfInfo.families;

    InputInfo input(InputSource source) => InputInfo(
      name: 'Input',
      source: source,
      pair: false,
      gain: 1,
      pan: 0,
      muted: false,
      heard: InputHeard.on,
      looks: const [],
    );

    SoundsState on(InputSource source, {String? sound}) => SoundsState(
      spot: const BoardPlace.input(0),
      inputs: {0: input(source)},
      board: BoardInfo(
        sound: BoardSound(id: sound, changed: false),
        runs: const [],
      ),
    );

    test('is the family of the sound that the board has', () {
      expect(
        on(InputSource.mic, sound: 'guitar-lead').familyIn(families),
        families.indexWhere((family) => family.name == 'Guitar'),
      );
    });

    test('is the one that suits the input when it has no known sound', () {
      for (final (source, name) in const [
        (InputSource.mic, 'Vocal'),
        (InputSource.guitar, 'Guitar'),
        (InputSource.keys, 'Studio'),
      ]) {
        for (final sound in [null, 'gone']) {
          expect(
            families[on(source, sound: sound).familyIn(families)].name,
            name,
          );
        }
      }
    });

    test('is the one that suits the first input of a track', () {
      final state = SoundsState(
        spot: const BoardPlace.track(0),
        inputs: {2: input(InputSource.guitar)},
        tracks: const {
          0: TrackInfo(
            name: 'Track',
            state: TrackState.playing,
            gain: 1,
            pan: 0,
            muted: false,
            parked: false,
            inputs: [2],
            locked: false,
            looks: [],
          ),
        },
      );
      expect(families[state.familyIn(families)].name, 'Guitar');
    });

    test('is the first one when none suits', () {
      expect(
        on(InputSource.mic).familyIn(const [
          SoundFamily(name: 'Dub', sounds: []),
          SoundFamily(name: 'Drums', sounds: []),
        ]),
        0,
      );
    });
  });
}
