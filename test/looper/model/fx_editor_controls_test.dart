import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/fx_editor_controls.dart';

void main() {
  group('fxEditorControls', () {
    const controlsOf = fxEditorControls;

    BuiltInEffect harmonizer({required bool scale}) {
      final fx = BuiltInEffect(type: TrackEffectType.harmonizer);
      return BuiltInEffect(
        type: fx.type,
        params: [if (scale) 1 else 0, ...fx.params.skip(1)],
      );
    }

    List<String> voice(int n, String interval) => [
      'voice_$n',
      'voice_${n}_$interval',
      'voice_${n}_level',
      'voice_${n}_gender',
      'voice_${n}_pan',
      'voice_${n}_delay',
    ];
    const mix = [
      'lead_level',
      'harm_level',
      'low_gain',
      'low_freq',
      'mid_gain',
      'mid_freq',
      'high_gain',
      'high_freq',
    ];

    test('the Harmonizer in Scale lists the key, the scale and the scale '
        'intervals', () {
      expect(controlsOf(harmonizer(scale: true)).keys, [
        'harm_mode',
        'harm_key',
        'harm_scale',
        'harm_stereo',
        ...voice(1, 'interval'),
        ...voice(2, 'interval'),
        ...mix,
      ]);
    });

    test(
      'the Harmonizer in Auto lists the chord source and intervals, no key',
      () {
        expect(controlsOf(harmonizer(scale: false)).keys, [
          'harm_mode',
          'harm_source',
          'harm_stereo',
          ...voice(1, 'chord_interval'),
          ...voice(2, 'chord_interval'),
          ...mix,
        ]);
      },
    );

    test('each control is the parameter its key names, and every one is '
        'listed in one mode or the other', () {
      final params = TrackEffectType.harmonizer.params;
      final listed = <int>{};
      for (final scale in [true, false]) {
        final controls = controlsOf(harmonizer(scale: scale));
        expect([for (final p in controls.params) params[p].key], controls.keys);
        listed.addAll(controls.params);
      }
      // Less each voice's Note or Time and its time, which its delay's row
      // stands for.
      expect(listed, hasLength(params.length - 4));
    });

    test('every other kind lists its controls as they are, a time by note '
        'or by time as one', () {
      for (final type in TrackEffectType.values) {
        if (type == TrackEffectType.none ||
            type == TrackEffectType.harmonizer) {
          continue;
        }
        final effect = BuiltInEffect(type: type);
        final all = fxEntryControls(effect).keys;
        expect(fxEditorControls(effect).keys, [
          for (final key in all)
            if (!const {
              'delay_time_mode',
              'delay_ms',
              'lfo_time_mode',
              'lfo_hz',
              'pumper_time_mode',
              'pumper_hz',
              'slicer_time_mode',
              'slicer_ms',
            }.contains(key))
              key,
        ], reason: type.name);
      }
    });
  });

  group('fxPedalControls', () {
    test('a time is one knob under the note’s name, at what plays', () {
      final note = BuiltInEffect(type: TrackEffectType.modeDelay);
      final time = note.copyWith(params: [...note.params]..[9] = 1);
      expect(fxPedalControls(note).params, [0, 1, 2, 3, 4, 5, 6, 7, 8]);
      expect(fxPedalControls(time).params, [10, 1, 2, 3, 4, 5, 6, 7, 8]);
      expect(fxPedalControls(time).keys, fxPedalControls(note).keys);
      expect(fxPedalControls(time).keys.first, 'delay_time');
    });
  });
}
