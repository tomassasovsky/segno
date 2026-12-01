import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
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
      expect(cubit.state, isNull);
      await cubit.close();
    });

    blocTest<FxCatalogueCubit, FxCatalogue?>(
      'emits the catalogue once, however often it is asked',
      build: () => FxCatalogueCubit(repository: repository, log: silentLog),
      act: (cubit) async {
        cubit
          ..load()
          ..load();
        await pumpEventQueue();
        cubit.load();
      },
      expect: () => [same(catalogue)],
    );

    late RecordingLog log;
    blocTest<FxCatalogueCubit, FxCatalogue?>(
      'a catalogue that fails to load stays unloaded and says why',
      setUp: () => log = RecordingLog(),
      build: () => FxCatalogueCubit(
        repository: TestFxCatalogue(failure: StateError('no assets')),
        log: log.sink,
      ),
      act: (cubit) async {
        cubit.load();
        await pumpEventQueue();
      },
      expect: () => <FxCatalogue?>[],
      verify: (cubit) {
        expect(cubit.state, isNull);
        expect(log.lines, ['E fx catalogue: load failed']);
        expect(log.errors.single, isA<StateError>());
      },
    );

    test('an answer after close is dropped', () async {
      final cubit = FxCatalogueCubit(repository: repository, log: silentLog)
        ..load();
      await cubit.close();
      await pumpEventQueue();
      expect(cubit.state, isNull);
    });
  });
}
