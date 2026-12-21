import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/looper/cubit/stage_instrument_cubit.dart';

import '../../helpers/helpers.dart';

Instrument _instrument(String name, {required int slot, String? device}) =>
    Instrument(
      id: name,
      slot: slot,
      name: name,
      sound: const PatchSound(id: 'piano', params: [50, 50, 50]),
      midi: MidiNoteInput(enabled: device != null, deviceId: device),
    );

void main() {
  group(StageInstrumentCubit, () {
    StageInstrumentCubit build(
      List<Instrument> instruments, [
      MidiConnection connection = const MidiConnection(),
    ]) => StageInstrumentCubit(
      instruments: stageMenuInstruments(instruments),
      midi: stageMenuMidi(connection),
    );

    test('says nothing with no instruments', () {
      expect(build(const []).state, const StageInstrumentNote());
    });

    test('names the first instrument when no device plays any', () {
      final cubit = build([
        _instrument('Bass', slot: 1),
        _instrument('Warm pad', slot: 0),
      ]);
      expect(cubit.state, const StageInstrumentNote(instrument: 'Warm pad'));
    });

    blocTest<StageInstrumentCubit, StageInstrumentNote>(
      'names the instrument a device plays and the device',
      build: () => build(
        [
          _instrument('Warm pad', slot: 0),
          _instrument('Bass', slot: 1, device: 'usb-1'),
        ],
        const MidiConnection(
          devices: [MidiDevice(id: 'usb-1', name: 'USB keyboard')],
        ),
      ),
      verify: (cubit) => expect(
        cubit.state,
        const StageInstrumentNote(instrument: 'Bass', device: 'USB keyboard'),
      ),
    );

    test('falls back to the device id when the device was never seen', () {
      final cubit = build([_instrument('Bass', slot: 0, device: 'usb-9')]);
      expect(
        cubit.state,
        const StageInstrumentNote(instrument: 'Bass', device: 'usb-9'),
      );
    });
  });
}
