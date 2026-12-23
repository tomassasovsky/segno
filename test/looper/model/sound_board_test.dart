import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/sound_rig.dart';

import '../../helpers/sound_harness.dart';

void main() {
  const whole = FxDestination.recordedTrack(0);
  final guitar = FxDestination.recordedTrack(0, part: FxTrackPart.part(0));
  final mic = FxDestination.recordedTrack(0, part: FxTrackPart.part(1));

  test('the bottom row lists what comes in, the tracks and what they play '
      'through', () {
    final [inputs, tracks, outputs] = soundSpots(
      SoundRig.of(soundBoardRig(instruments: 2)),
    );
    // Four jacks, two of them one stereo pair, and two instruments.
    expect(inputs, hasLength(5));
    expect(tracks, hasLength(8));
    expect(outputs, [
      const ChainSpot(FxDestination.allTracks()),
      const PlayerSpot(SoundPlayer.backing),
      const PlayerSpot(SoundPlayer.click),
      const ChainSpot(FxDestination.output(0)),
      const ChainSpot(FxDestination.output(1)),
    ]);
  });

  group('the runs of a board', () {
    test('are one through the only input and then the track', () {
      expect(
        boardRuns(const ChainSpot(whole), [(input: 0, destination: guitar)]),
        [
          BoardRun([guitar, whole]),
        ],
      );
    });

    test('are one for each of several inputs and then the shared one', () {
      expect(
        boardRuns(const ChainSpot(whole), [
          (input: 0, destination: guitar),
          (input: 1, destination: mic),
        ]),
        [
          BoardRun([guitar], input: 0),
          BoardRun([mic], input: 1),
          const BoardRun([whole]),
        ],
      );
    });

    test('are none for what has no effects', () {
      expect(boardRuns(const PlayerSpot(SoundPlayer.click), const []), isEmpty);
    });
  });

  group('a place in a run', () {
    final run = BoardRun([guitar, whole]);
    final owners = [guitar, guitar, whole];

    test('is in the chain of the pedal after it', () {
      expect(boardSlot(run, owners, 1), (destination: guitar, at: 1));
      expect(boardSlot(run, owners, 2), (destination: whole, at: 0));
    });

    test('at the end is in the last chain', () {
      expect(boardSlot(run, owners, 3), (destination: whole, at: 1));
      expect(boardSlot(run, const [], 0), (destination: whole, at: 0));
    });

    test('beside its own chain keeps a pedal in it', () {
      expect(boardSlot(run, owners, 2, from: guitar), (
        destination: guitar,
        at: 2,
      ));
      expect(boardSlot(run, owners, 3, from: guitar), (
        destination: whole,
        at: 1,
      ));
    });
  });

  group('the name of a sound', () {
    BuiltInEffect pedal(double drive) => BuiltInEffect(
      type: TrackEffectType.drive,
      slotId: 'a',
      params: [
        drive,
        ...BuiltInEffect(type: TrackEffectType.drive).params.skip(1),
      ],
      rack: const FxRack(id: 'r', name: 'Warm room'),
    );
    final mine = [
      FxUserPreset(
        id: 'mine',
        name: 'Warm room',
        entries: [pedal(0.5)],
        isRack: true,
      ),
    ];
    SoundName of(List<TrackEffect> chain) =>
        SoundName.of(chain, FxCatalogue.empty, mine);

    test('is the saved one, until a knob is turned', () {
      expect(of([pedal(0.5)]).name, 'Warm room');
      expect(of([pedal(0.5)]).changed, isFalse);
      expect(of([pedal(0.6)]).changed, isTrue);
    });

    test("is the player's own when it is not one rack", () {
      expect(of([BuiltInEffect(type: TrackEffectType.drive)]).name, isNull);
      expect(of(const []).name, isNull);
    });
  });

  test('a ready-made sound keeps its name with a pedal of none before it', () {
    const preset = FxPreset(
      family: 'studio',
      name: 'Blue Sky',
      id: 'p1',
      type: 0,
      params: {},
    );
    const catalogue = FxCatalogue(
      families: [
        FxFamily(slug: 'studio', name: 'Studio', presets: [preset]),
      ],
    );
    TrackEffect of(String id) => BuiltInEffect(
      type: TrackEffectType.drive,
      rack: const FxRack(id: 'rack', name: 'Blue Sky', art: 'studio'),
      presetId: id,
    );
    final name = SoundName.of([of(''), of('p1')], catalogue, const []);
    expect(name.preset, preset);
    expect(name.changed, isTrue);
  });

  test('the right of a stereo pair is shown as its left', () {
    final state = soundBoardRig();
    expect(soundInputShown(state, 3), 2);
    expect(soundInputShown(state, 1), 1);
  });
}
