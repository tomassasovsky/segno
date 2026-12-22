import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/pedal_led_map.dart';
import 'package:segno/looper/model/interaction_mode.dart';

void main() {
  const violet = PedalColor(138, 60, 255);

  test('the defaults: red, amber, green, white, white', () {
    const lights = PedalLedMap();
    expect(
      {for (final light in PedalLight.values) light: lights.of(light)},
      {
        PedalLight.recording: ledRed,
        PedalLight.overdub: const PedalColor(0xFF, 0xB0, 0x20),
        PedalLight.playing: ledGreen,
        PedalLight.selected: ledWhite,
        PedalLight.pressed: ledWhite,
      },
    );
    expect(lights.isEmpty, isTrue);
    expect(lights.toJson(), isEmpty);
  });

  test('every default is one of the twelve colours', () {
    expect(PedalLedMap.palette.toSet(), hasLength(12));
    for (final light in PedalLight.values) {
      expect(PedalLedMap.palette, contains(PedalLedMap.defaultOf(light)));
    }
  });

  test('a colour changes its light alone, and its default removes it', () {
    final lights = const PedalLedMap().withColour(PedalLight.playing, violet);
    expect(lights.of(PedalLight.playing), violet);
    expect(lights.of(PedalLight.recording), ledRed);
    expect(lights.toJson(), {'playing': violet.rgb});
    expect(lights.withDefault(PedalLight.playing), const PedalLedMap());
  });

  test('round-trips, byte-stable whatever the order of the choices', () {
    final a = const PedalLedMap()
        .withColour(PedalLight.pressed, ledRed)
        .withColour(PedalLight.recording, violet);
    final b = const PedalLedMap()
        .withColour(PedalLight.recording, violet)
        .withColour(PedalLight.pressed, ledRed);
    expect(a, b);
    expect(a.toJson().toString(), b.toJson().toString());
    expect(PedalLedMap.fromJson(a.toJson()), a);
  });

  test('colours stored per group and per Custom assignment are ignored', () {
    expect(
      PedalLedMap.fromJson(const {
        'modes': {
          'record': {
            'tracks': {'playing': 0},
          },
        },
        'custom': [
          {'button': 'stop', 'lit': 0},
        ],
      }),
      const PedalLedMap(),
    );
  });

  test('a malformed colour is rejected', () {
    for (final value in ['red', -1, 0x1000000, null]) {
      expect(
        () => PedalLedMap.fromJson({'playing': value}),
        throwsFormatException,
        reason: '$value',
      );
    }
  });

  test('Selected is a light in Tracks alone; a loop and a press are lights '
      'in every mode', () {
    for (final mode in InteractionMode.values) {
      expect(
        PedalLight.of(mode, PedalLedState.selected),
        mode == InteractionMode.record ? PedalLight.selected : isNull,
        reason: mode.name,
      );
      for (final (state, light) in const [
        (PedalLedState.recording, PedalLight.recording),
        (PedalLedState.overdubbing, PedalLight.overdub),
        (PedalLedState.playing, PedalLight.playing),
        (PedalLedState.pressed, PedalLight.pressed),
        (PedalLedState.lit, null),
        (PedalLedState.laterBank, null),
        (PedalLedState.idle, null),
      ]) {
        expect(PedalLight.of(mode, state), light, reason: '$mode $state');
      }
    }
  });
}
