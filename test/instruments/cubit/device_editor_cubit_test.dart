import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';

import '../helpers/ableton_presets.dart';
import '../helpers/instruments_rig.dart';

void main() {
  late InstrumentsRig rig;
  late List<AbletonParameter> drift;
  late AbletonSound glassSub;
  late String id;

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
    drift = rig.instruments.parametersOfDevice('Drift');
    glassSub = driftSoundOf(drift, bassPresets[2]);
    await rig.settings.addAbletonPreset(sound: glassSub, name: 'Glass Sub');
    await settle();
    id = rig.stored.instruments.single.id;
  });

  tearDown(() => rig.dispose());

  DeviceEditorCubit build() =>
      DeviceEditorCubit(settings: rig.settings, instrumentId: id);

  test('starts on the instrument, its parameters and its values', () async {
    final cubit = build();
    expect(cubit.state.sound, glassSub);
    expect(cubit.state.parameters, drift);
    expect(cubit.state.values, glassSub.values);
    expect(cubit.state.parameter('Filter_Frequency'), isNotNull);
    expect(cubit.state.parameter('Nope'), isNull);
    expect(cubit.state.edited, isFalse);
    await cubit.close();
  });

  blocTest<DeviceEditorCubit, DeviceEditorState>(
    'a move is heard and named, not saved; letting go saves it',
    build: build,
    act: (cubit) async {
      cubit.move('Filter_Resonance', 0.6);
      await settle();
      expect(rig.stored.byId(id)!.sound, glassSub);
      expect(rig.instruments.state.deviceDrafts[id], isNotNull);
      await cubit.commit('Filter_Resonance', 0.7);
      await settle();
    },
    verify: (cubit) {
      expect(cubit.state.moving, isNull);
      expect(cubit.state.saveFailed, isFalse);
      expect(cubit.state.values['Filter_Resonance'], 0.7);
      expect(
        (rig.stored.byId(id)!.sound as AbletonSound).values['Filter_Resonance'],
        0.7,
      );
      expect(rig.instruments.state.deviceDrafts, isEmpty);
    },
  );

  blocTest<DeviceEditorCubit, DeviceEditorState>(
    'a move names its control until it is let go',
    build: build,
    act: (cubit) => cubit.move('Lfo_Amount', 0.5),
    verify: (cubit) {
      expect(cubit.state.moving, 'Lfo_Amount');
      expect(cubit.state.values['Lfo_Amount'], 0.5);
    },
  );

  blocTest<DeviceEditorCubit, DeviceEditorState>(
    'a parameter the device lacks is refused',
    build: build,
    act: (cubit) async {
      cubit.move('Nope', 1);
      await cubit.commit('Nope', 1);
    },
    expect: () => <DeviceEditorState>[],
  );

  blocTest<DeviceEditorCubit, DeviceEditorState>(
    'a write that fails says so; the edit still plays',
    build: build,
    act: (cubit) async {
      rig.store.failing.add('instruments.working_copy');
      await cubit.commit('Lfo_Amount', 0.9);
      await settle();
    },
    verify: (cubit) {
      expect(cubit.state.saveFailed, isTrue);
      expect(cubit.state.moving, isNull);
      expect(
        (rig.stored.byId(id)!.sound as AbletonSound).values['Lfo_Amount'],
        glassSub.values['Lfo_Amount'],
      );
    },
  );

  blocTest<DeviceEditorCubit, DeviceEditorState>(
    'cancel drops the draft: the saved values play again',
    build: build,
    act: (cubit) async {
      cubit.move('Global_Volume', 0.1);
      await settle();
      cubit.cancel();
      await settle();
    },
    verify: (cubit) {
      expect(cubit.state.moving, isNull);
      expect(cubit.state.values, glassSub.values);
      expect(rig.instruments.state.deviceDrafts, isEmpty);
    },
  );

  blocTest<DeviceEditorCubit, DeviceEditorState>(
    'a write finishing keeps the feedback of another control moving',
    build: build,
    act: (cubit) async {
      final write = cubit.commit('Filter_Resonance', 0.7);
      cubit.move('Lfo_Amount', 0.5);
      await write;
    },
    verify: (cubit) => expect(cubit.state.moving, 'Lfo_Amount'),
  );

  blocTest<DeviceEditorCubit, DeviceEditorState>(
    'a move whose control goes is dropped; a write under way is not',
    build: build,
    act: (cubit) async {
      cubit
        ..dropMove()
        ..move('Lfo_Amount', 0.5)
        ..dropMove();
      expect(cubit.state.moving, isNull);
      expect(rig.instruments.state.deviceDrafts, isEmpty);
      final write = cubit.commit('Filter_Resonance', 0.7);
      cubit.dropMove();
      expect(cubit.state.moving, 'Filter_Resonance');
      await write;
      await settle();
    },
    verify: (cubit) {
      expect(cubit.state.moving, isNull);
      expect(cubit.state.values['Lfo_Amount'], glassSub.values['Lfo_Amount']);
      expect(cubit.state.values['Filter_Resonance'], 0.7);
    },
  );

  test('closing mid-move drops the draft', () async {
    final cubit = build()..move('Global_Volume', 0.1);
    await settle();
    expect(rig.instruments.state.deviceDrafts, contains(id));
    await cubit.close();
    expect(rig.instruments.state.deviceDrafts, isEmpty);
    expect(rig.stored.byId(id)!.sound, glassSub);
  });

  test('Revert puts back every value the editor opened with', () async {
    final cubit = build();
    final resonance = glassSub.values['Filter_Resonance']!;
    await cubit.commit('Filter_Resonance', resonance == 0.7 ? 0.2 : 0.7);
    await settle();
    expect(cubit.state.edited, isTrue);
    await cubit.revert();
    await settle();
    expect(cubit.state.edited, isFalse);
    expect(
      (rig.stored.byId(id)!.sound as AbletonSound).values['Filter_Resonance'],
      resonance,
    );
    await cubit.close();
  });

  test('an instrument given a device with no editor leaves nothing to '
      'edit', () async {
    final cubit = build();
    final tension = AbletonSound(
      device: 'StringStudio',
      presetName: 'Pluck',
      values: {
        for (final p in rig.instruments.parametersOfDevice('StringStudio'))
          p.name: p.min,
      },
    );
    await rig.settings.chooseAbletonPreset(id, tension);
    await settle();
    expect(rig.stored.byId(id)!.sound, tension);
    expect(cubit.state.sound, isNull);
    await cubit.close();
  });

  test('an instrument given a Segno sound leaves nothing to edit', () async {
    final cubit = build();
    await rig.settings.chooseSound(id, 'keys');
    await settle();
    expect(cubit.state.instrument, isNull);
    expect(cubit.state.sound, isNull);
    expect(cubit.state.parameters, isEmpty);
    await cubit.close();
  });
}
