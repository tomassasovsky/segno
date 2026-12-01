import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';

void main() {
  group(FxCatalogueCubit, () {
    const catalogue = FxCatalogue(
      families: [FxFamily(name: "Ed's Rack", slug: 'eds', presets: [])],
    );
    late TestFxCatalogue repository;

    setUp(() => repository = TestFxCatalogue(loaded: catalogue));

    test('has no catalogue before it loads', () async {
      final cubit = FxCatalogueCubit(repository: repository, log: silentLog);
      expect(cubit.state, const FxCatalogueState());
      await cubit.close();
    });

    blocTest<FxCatalogueCubit, FxCatalogueState>(
      'reads the catalogue once, however often it is asked',
      build: () => FxCatalogueCubit(repository: repository, log: silentLog),
      act: (cubit) async {
        cubit
          ..load()
          ..load();
        await pumpEventQueue();
        cubit.load();
      },
      expect: () => const [
        FxCatalogueState(status: FxCatalogueStatus.loading),
        FxCatalogueState(
          status: FxCatalogueStatus.loaded,
          catalogue: catalogue,
        ),
      ],
    );

    late RecordingLog log;
    blocTest<FxCatalogueCubit, FxCatalogueState>(
      'a catalogue that fails to load says so, and a later load tries again',
      setUp: () => log = RecordingLog(),
      build: () => FxCatalogueCubit(
        repository: TestFxCatalogue(failure: StateError('no assets')),
        log: log.sink,
      ),
      act: (cubit) async {
        cubit.load();
        await pumpEventQueue();
        cubit.load();
        await pumpEventQueue();
      },
      expect: () => const [
        FxCatalogueState(status: FxCatalogueStatus.loading),
        FxCatalogueState(status: FxCatalogueStatus.failed),
        FxCatalogueState(status: FxCatalogueStatus.loading),
        FxCatalogueState(status: FxCatalogueStatus.failed),
      ],
      verify: (_) {
        expect(log.lines, [
          'E fx catalogue: load failed',
          'E fx catalogue: load failed',
        ]);
        expect(log.errors, everyElement(isA<StateError>()));
      },
    );

    test('an answer after close is dropped', () async {
      final cubit = FxCatalogueCubit(repository: repository, log: silentLog)
        ..load();
      await cubit.close();
      await pumpEventQueue();
      expect(cubit.state.status, FxCatalogueStatus.loading);
    });
  });
}
