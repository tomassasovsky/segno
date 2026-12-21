import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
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

    blocTest<StageEditCubit, StageEditState>(
      'opens on a destination, at a tab, with the add sheet when asked',
      build: StageEditCubit.new,
      act: (cubit) => cubit.open(track, add: true),
      expect: () => [
        const StageEditState(destination: track, adding: true),
      ],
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
      'dismisses',
      build: StageEditCubit.new,
      seed: () => const StageEditState(destination: track),
      act: (cubit) => cubit.dismiss(),
      expect: () => [const StageEditState()],
    );
  });
}
