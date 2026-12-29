import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:instrument_repository/src/ableton_note_effects.dart';
import 'package:instrument_repository/src/ableton_racks.dart';
import 'package:segno_engine/segno_engine.dart'
    show InstrumentNoteEffect, kNoteEffectsMax;

import 'helpers/presets.dart';

/// What a rack's notes pass before its instrument (SEG-109).
void main() {
  final drift = chainDevice('Drift', driftStored());

  AbletonSound? soundOf(List<String> devices) => soundOfRack(
    AbletonPresetReader.decode(
      rackPreset([rackChain(devices)]),
      name: 'Bass One',
    ),
  );

  /// A note effect that stores 1 for every parameter, and [over].
  Map<String, String> stored(
    String device, [
    Map<String, String> over = const {},
  ]) => {
    'On': 'true',
    for (final name in abletonNoteEffects[device]!.parameters) name: '1',
    for (final name in abletonNoteEffects[device]!.off) name: 'false',
    for (final name in abletonNoteEffects[device]!.idle.keys) name: '0',
    ...over,
  };
  String effect(String device, [Map<String, String> over = const {}]) =>
      chainDevice(device, stored(device, over));

  test('lists as many parameters for each effect as the engine takes', () {
    for (final MapEntry(:key, :value) in abletonNoteEffects.entries) {
      expect(value.parameters.length, value.engine.params, reason: key);
    }
    expect({
      for (final table in abletonNoteEffects.values) table.engine,
    }, InstrumentNoteEffect.values.toSet());
  });

  test('a chain plays its note effects in order before its instrument', () {
    final sound = soundOf([
      effect('MidiPitcher', const {'Pitch': '-12'}),
      effect('MidiVelocity'),
      drift,
    ])!;
    expect(sound.device, abletonInstrumentRack);
    final chain = sound.chains.single;
    expect(chain.sound.device, 'Drift');
    expect(chain.noteEffects.map((e) => e.device), [
      'MidiPitcher',
      'MidiVelocity',
    ]);
    expect(chain.noteEffects.first.values, {
      'Pitch': -12,
      'Lowest': 1,
      'Range': 1,
      'RangeMode': 1,
    });
    final native = rackPartsOf(sound)!.single.loaded()!;
    expect(native.noteEffects.map((e) => e.effect), [
      InstrumentNoteEffect.pitch,
      InstrumentNoteEffect.velocity,
    ]);
    expect(native.noteEffects.first.values, [-12, 1, 1, 1]);
    expect(native.isValid, isTrue);
    expect(AbletonSound.fromJson(sound.toJson()), sound);
  });

  test('a chain keeps time with an arpeggio and a note length', () {
    final sound = soundOf([
      effect('MidiArpeggiator', const {
        'SyncState': 'true',
        'SyncedRate': '6',
        'Hold': 'false',
        'TransposeMode': '2',
      }),
      effect('MidiNoteLength', const {'Mode': 'true', 'TimeLength': '250'}),
      drift,
    ])!;
    final native = rackPartsOf(sound)!.single.loaded()!;
    expect(native.noteEffects.map((e) => e.effect), [
      InstrumentNoteEffect.arpeggiator,
      InstrumentNoteEffect.noteLength,
    ]);
    expect(native.noteEffects.first.values.take(11), [
      ...[1, 1, 1, 1, 6, 1, 1, 1, 1, 0, 2],
    ]);
    expect(native.noteEffects.last.values, [1, 1, 1, 1, 250, 1, 1, 1, 1]);
    expect(native.isValid, isTrue);
  });

  test('leaves out an effect that is off or changes only how notes end', () {
    for (final idle in [
      effect('MidiPitcher', const {'On': 'false'}),
      effect('MidiVelocity', const {'Operation': '1'}),
    ]) {
      expect(soundOf([idle, drift])!.device, 'Drift');
    }
  });

  test('refuses what this build does not play', () {
    for (final (why, device) in [
      ('a strum', effect('MidiChord', const {'Strum': '40'})),
      (
        "the set's scale",
        effect('MidiScale', const {'UseCurrentScale': 'true'}),
      ),
      ('a groove', effect('MidiArpeggiator', const {'Groove': '1'})),
      (
        'a scale but major and minor',
        effect('MidiArpeggiator', const {'TransposeMode': '3'}),
      ),
      ('no number', effect('MidiRandom', const {'Chance': 'often'})),
      ('no end', effect('MidiRandom', const {'Chance': 'Infinity'})),
      ('another patch', maxDevice('Bouncy Notes')),
      (
        'no number in MPE Control',
        maxDevice(
          'MPE Control',
          parameters: const {'Slide Default': double.nan},
        ),
      ),
    ]) {
      expect(soundOf([device, drift]), isNull, reason: why);
    }
    final control = maxDevice(
      'MPE Control',
      parameters: const {'Press Default': 64},
    );
    expect(soundOf([control, control, drift]), isNull);
  });

  test('a chain takes no more note effects than the engine, all it knows', () {
    const pitch = AbletonEffect(
      device: 'MidiPitcher',
      values: {'Pitch': 1, 'Lowest': 0, 'Range': 127, 'RangeMode': 0},
    );
    expect(
      engineNoteEffects(List.filled(kNoteEffectsMax, pitch)),
      hasLength(kNoteEffectsMax),
    );
    expect(engineNoteEffects(List.filled(kNoteEffectsMax + 1, pitch)), isNull);
    const unknown = AbletonEffect(device: 'MidiVector', values: {});
    const short = AbletonEffect(device: 'MidiPitcher', values: {'Pitch': 1});
    for (final wrong in [unknown, short]) {
      expect(engineNoteEffects([wrong]), isNull);
      expect(
        rackPartsOf(
          AbletonSound(
            device: abletonInstrumentRack,
            presetName: 'Rack',
            values: const {},
            chains: [
              AbletonChain(sound: driftSound(), noteEffects: [wrong]),
            ],
          ),
        ),
        isNull,
      );
    }
  });

  group('MPE Control', () {
    ChainRests? rests(
      Map<String, num> parameters, [
      Map<String, num> settings = const {},
    ]) {
      final sound = soundOf([
        maxDevice('MPE Control', parameters: parameters, settings: settings),
        drift,
      ])!;
      return sound.device == 'Drift' ? null : sound.chains.single.rests;
    }

    double? slide(Map<String, num> parameters) =>
        switch (rests({'Slide Default': 100, ...parameters})?.slide) {
          null => null,
          final rest => rest * 127,
        };

    test('gives the notes the slide and pressure they start at', () {
      final given = rests({'Slide Default': 100, 'Press Default': 64})!;
      expect(given.slide, 100 / 127);
      expect(given.pressure, 64 / 127);
      expect(given.modulation, isNull);
      expect(rests(const {})!.slide, 0);
      expect(
        rests(const {
          'Slide Default': 100,
          'Slide On': 0,
          'Press Default': 9,
          'Pressure On': 0,
        }),
        isNull,
      );
    });

    test('along the curve between its ends', () {
      expect(slide(const {'slide_Curve1': 0.4}), closeTo(75, 1e-9));
      expect(slide(const {'slide_Curve1': -0.4}), closeTo(116, 1e-9));
      expect(slide(const {'slide_Min': 13}), closeTo(102, 1e-9));
      expect(slide(const {'slide_Max': 100}), closeTo(78, 1e-9));
      expect(
        slide(const {'slide_Min': 127, 'slide_Max': 0}),
        closeTo(26, 1e-9),
      );
    });

    test('or two curves that meet where they are drawn to', () {
      const bent = {
        'slide_CurveType': 1,
        'slide_Curve1': 0.4,
        'slide_Curve2': 0.6,
      };
      expect(slide(bent), closeTo(84, 1e-9));
      expect(slide({...bent, 'Slide Default': 30}), closeTo(45, 1e-9));
      expect(
        slide({...bent, 'Slide Default': 30, 'slide_Curve_link': 0}),
        closeTo(6, 1e-9),
      );
      expect(
        slide(const {
          'slide_CurveType': 1,
          'slide_Mid X': 40,
          'slide_Mid Y': 90,
        }),
        closeTo(115, 1e-9),
      );
      // Where they meet at the end, there is no second one.
      expect(
        slide(const {
          'Slide Default': 127,
          'slide_CurveType': 1,
          'slide_Mid X': 127,
          'slide_Mid Y': 90,
        }),
        closeTo(127, 1e-9),
      );
    });

    test('where its settings send them', () {
      const parameters = {'Slide Default': 100, 'Press Default': 10};
      final wheel = rests(parameters, const {'Slide-->Modwheel': 1})!;
      expect(wheel.modulation, 100 / 127);
      expect(wheel.slide, isNull);
      final swapped = rests(parameters, const {'Press <> Slide': 1})!;
      expect(swapped.pressure, 100 / 127);
      expect(swapped.slide, 10 / 127);
      expect(rests(parameters, const {'SlideBehavior': 1})!.slide, 64 / 127);
    });

    test('reaches the engine', () {
      final sound = soundOf([
        maxDevice('MPE Control', parameters: const {'Press Default': 64}),
        drift,
      ])!;
      final chain = rackPartsOf(sound)!.single.loaded()!;
      expect(chain.pressure, 64 / 127);
      expect(chain.slide, 0);
      expect(chain.modulation, isNull);
      expect(AbletonSound.fromJson(sound.toJson()), sound);
    });
  });
}
