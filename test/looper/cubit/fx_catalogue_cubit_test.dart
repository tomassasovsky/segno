import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';

import '../../helpers/helpers.dart';

void main() {
  group(FxCatalogueCubit, () {
    const catalogue = FxCatalogue(
      families: [FxFamily(name: "Ed's Rack", slug: 'eds', presets: [])],
    );
    late TestFxCatalogue repository;

    setUp(() => repository = TestFxCatalogue(loaded: catalogue));

    test('has no catalogue before it loads', () async {
      final cubit = FxCatalogueCubit(repository: repository);
      expect(cubit.state, isNull);
      await cubit.close();
    });

    blocTest<FxCatalogueCubit, FxCatalogue?>(
      'loads the catalogue once, however often it is asked',
      build: () => FxCatalogueCubit(repository: repository),
      act: (cubit) async {
        cubit
          ..load()
          ..load();
        await pumpEventQueue();
        cubit.load();
      },
      expect: () => [same(catalogue)],
      verify: (_) => expect(repository.reads, 1),
    );

    test('an answer after close is dropped', () async {
      final cubit = FxCatalogueCubit(repository: repository)..load();
      await cubit.close();
      await pumpEventQueue();
      expect(cubit.state, isNull);
    });
  });
}
