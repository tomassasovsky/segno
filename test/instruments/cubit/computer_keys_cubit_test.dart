import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno/instruments/cubit/computer_keys_cubit.dart';

import '../helpers/instruments_rig.dart';

void main() {
  late InstrumentsRig rig;
  late ComputerKeysCubit cubit;
  late String first;
  late String second;

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
    // Two instruments of one name.
    await rig.settings.add(soundId: 'keys', name: 'Keys');
    await rig.settings.add(soundId: 'piano', name: 'Keys');
    first = rig.settings.confirmed.instruments.first.id;
    second = rig.settings.confirmed.instruments.last.id;
    cubit = ComputerKeysCubit(settings: rig.settings);
  });

  tearDown(() async {
    await cubit.close();
    await rig.dispose();
  });

  test('claims by instrument, told again when another of the same name '
      'takes the key, and forgotten once no instrument claims it', () async {
    expect(rig.settings.confirmed.instruments.map((i) => i.name).toSet(), {
      'Keys',
    });
    await rig.settings.setComputerKeys(
      first,
      const ComputerKeys(enabled: true),
    );
    await settle();
    expect(cubit.state.claims['A'], (id: first, name: 'Keys'));
    expect(cubit.state.untold('A'), isTrue);
    cubit.markTold('a');
    expect(cubit.state.untold('A'), isFalse);

    await rig.settings.setComputerKeys(first, const ComputerKeys());
    await rig.settings.setComputerKeys(
      second,
      const ComputerKeys(enabled: true),
    );
    await settle();
    expect(cubit.state.claims['A'], (id: second, name: 'Keys'));
    expect(cubit.state.untold('A'), isTrue);
    cubit.markTold('A');
    expect(cubit.state.told, {'A': second});

    await rig.settings.setComputerKeys(second, const ComputerKeys());
    await settle();
    expect(cubit.state.claims, isEmpty);
    expect(cubit.state.told, isEmpty);
    // A key no instrument claims is never marked.
    cubit.markTold('A');
    expect(cubit.state.told, isEmpty);
  });
}
