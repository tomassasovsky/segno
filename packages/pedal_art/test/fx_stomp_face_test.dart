import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_art/pedal_art.dart';

void main() {
  group(FxStompFace, () {
    final spec = kFxStompSpecs['Delay']!;
    const knobs = [FxStompKnob(label: 'TIME', setting: .4)];

    test("prints its look's name unless the pedal names itself", () {
      expect(FxStompFace(spec: spec, knobs: knobs).name, spec.name);
      expect(FxStompFace(spec: spec, knobs: knobs, name: 'MINE').name, 'MINE');
    });

    test('is the same picture for the same pedal, and another one for '
        'another setting, value or LED', () {
      final face = FxStompFace(spec: spec, knobs: knobs);

      expect(
        face,
        FxStompFace(
          spec: spec,
          knobs: const [FxStompKnob(label: 'TIME', setting: .4)],
        ),
      );
      for (final knob in const [
        FxStompKnob(label: 'TIME', setting: .5),
        FxStompKnob(label: 'TIME', setting: .4, value: '4'),
      ]) {
        expect(face, isNot(FxStompFace(spec: spec, knobs: [knob])));
      }
      expect(face, isNot(face.withLed(FxStompLed.off)));
    });

    test('withLed changes the LED only', () {
      final face = FxStompFace(
        spec: spec,
        knobs: knobs,
        name: 'MINE',
        live: false,
      );

      expect(
        face.withLed(FxStompLed.off),
        FxStompFace(
          spec: spec,
          knobs: knobs,
          name: 'MINE',
          live: false,
          led: FxStompLed.off,
        ),
      );
    });
  });

  group('fxStompKnobs', () {
    ({List<int> params, List<String> keys}) controls(List<String> keys) =>
        (params: [for (var i = 0; i < keys.length; i++) i], keys: keys);

    test('shows every control while they fit', () {
      expect(
        fxStompKnobs('Reverb', controls(['length', 'mix', 'room']), room: 6),
        [0, 1, 2],
      );
    });

    test('shows the first ones of a look the table does not name', () {
      expect(
        fxStompKnobs('Dub delay', controls(['a', 'b', 'c', 'd']), room: 2),
        [0, 1],
      );
    });

    test('tops the table up from the front until the face is full', () {
      // Only the four gains of the table, among eight controls.
      expect(
        fxStompKnobs(
          'Four-band EQ',
          controls([
            'low_freq',
            'low_gain',
            'lo_mid_freq',
            'lo_mid_gain',
            'hi_mid_freq',
            'hi_mid_gain',
            'high_freq',
            'high_gain',
          ]),
          room: 6,
        ),
        [0, 1, 2, 3, 5, 7],
      );
    });
  });
}
