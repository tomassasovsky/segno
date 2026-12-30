import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno/looper/cubit/keyboard_instrument_cubit.dart';

import '../../helpers/helpers.dart';

Instrument _instrument(String name, int slot, {bool layer = false}) =>
    Instrument(
      id: name,
      slot: slot,
      name: name,
      sound: const PatchSound(id: 'piano', params: [50, 50, 50]),
      midi: MidiNoteInput(enabled: true, layer: layer, deviceId: 'kb'),
    );

void main() {
  group(KeyboardInstrumentCubit, () {
    test('offers nothing without instruments', () {
      final cubit = KeyboardInstrumentCubit(instruments: null)..choose('a');
      expect(cubit.state, const KeyboardInstrumentState());
      expect(cubit.state.chosen, isNull);
      expect(cubit.state.next, isNull);
    });

    blocTest<KeyboardInstrumentCubit, KeyboardInstrumentState>(
      'starts on the first and follows the one chosen',
      build: () => KeyboardInstrumentCubit(
        instruments: stageMenuInstruments([
          _instrument('Bass', 0),
          _instrument('Lead', 1),
          _instrument('Pads', 2, layer: true),
        ]),
      ),
      act: (cubit) {
        expect(cubit.state.chosen!.name, 'Bass');
        expect(cubit.state.next!.name, 'Lead');
        expect(cubit.state.layers, ['Pads']);
        cubit.choose('Lead');
      },
      verify: (cubit) {
        expect(cubit.state.chosen!.name, 'Lead');
        expect(cubit.state.next!.name, 'Bass');
      },
    );

    test('has no next with one instrument', () {
      final cubit = KeyboardInstrumentCubit(
        instruments: stageMenuInstruments([_instrument('Bass', 0)]),
      );
      expect(cubit.state.chosen!.name, 'Bass');
      expect(cubit.state.next, isNull);
    });
  });
}
