import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart'
    show FxAddress, FxStage;
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';

void main() {
  const track = FxDestination.recordedTrack(1);

  group('StageEditCubit', () {
    test('starts closed', () {
      final cubit = StageEditCubit();
      addTearDown(cubit.close);
      expect(cubit.state.open, isFalse);
    });

    test('shows the effects of its own chain, on that tab with nothing over '
        'them', () {
      const address = FxAddress(stage: FxStage.track, index: 1);
      const other = FxAddress(stage: FxStage.track, index: 2);
      const open = StageEditState(destination: track);
      expect(open.showsEffects(address), isTrue);
      expect(open.showsEffects(other), isFalse);
      for (final state in const [
        StageEditState(),
        StageEditState(destination: track, tab: StageEditTab.mix),
        StageEditState(destination: track, adding: true),
      ]) {
        expect(state.showsEffects(address), isFalse);
      }
    });

    blocTest<StageEditCubit, StageEditState>(
      'opens on a destination, at a tab, with the add sheet when asked',
      build: StageEditCubit.new,
      act: (cubit) => cubit.open(track, add: true),
      expect: () => [const StageEditState(destination: track, adding: true)],
    );

    blocTest<StageEditCubit, StageEditState>(
      'shows a tab and closes the add sheet with it',
      build: StageEditCubit.new,
      seed: () => const StageEditState(destination: track, adding: true),
      act: (cubit) => cubit.showTab(StageEditTab.mix),
      expect: () => [
        const StageEditState(destination: track, tab: StageEditTab.mix),
      ],
    );

    blocTest<StageEditCubit, StageEditState>(
      'opens the add sheet only while the panel is open',
      build: StageEditCubit.new,
      act: (cubit) => cubit
        ..startAdding()
        ..open(track)
        ..startAdding()
        ..stopAdding(),
      expect: () => [
        const StageEditState(destination: track),
        const StageEditState(destination: track, adding: true),
        const StageEditState(destination: track),
      ],
    );

    blocTest<StageEditCubit, StageEditState>(
      'opens the add sheet into a rack (FxAddToRack)',
      build: StageEditCubit.new,
      seed: () => const StageEditState(destination: track),
      act: (cubit) => cubit.startAdding(rack: 'r1'),
      expect: () => [
        const StageEditState(destination: track, adding: true, rack: 'r1'),
      ],
    );

    blocTest<StageEditCubit, StageEditState>(
      'shows a part of a recorded track, keeping the tab (FxParts)',
      build: StageEditCubit.new,
      seed: () => const StageEditState(destination: track),
      act: (cubit) => cubit
        ..showPart(FxTrackPart.part(1))
        ..showPart(FxTrackPart.whole),
      expect: () => [
        StageEditState(destination: track.copyWith(part: FxTrackPart.part(1))),
        const StageEditState(destination: track),
      ],
    );

    blocTest<StageEditCubit, StageEditState>(
      'has no parts for All tracks or a live input',
      build: StageEditCubit.new,
      act: (cubit) => cubit
        ..open(const FxDestination.allTracks())
        ..showPart(FxTrackPart.part(1))
        ..open(const FxDestination.liveInput(0))
        ..showPart(FxTrackPart.part(1)),
      expect: () => [
        const StageEditState(destination: FxDestination.allTracks()),
        const StageEditState(destination: FxDestination.liveInput(0)),
      ],
    );

    blocTest<StageEditCubit, StageEditState>(
      'dismisses',
      build: StageEditCubit.new,
      seed: () => const StageEditState(destination: track),
      act: (cubit) => cubit.dismiss(),
      expect: () => [const StageEditState()],
    );
  });
}
