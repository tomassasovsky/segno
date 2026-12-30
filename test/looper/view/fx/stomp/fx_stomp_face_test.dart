import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_editor_controls.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_face.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_spec.dart';

import 'factory_pedals.dart';

void main() {
  late AppLocalizations l10n;
  final presets = factoryPresets();

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  String label(String key) => l10n.fxParamKeyName(key).toUpperCase();

  FxStompFace faceOf(BuiltInEffect effect, {bool live = true}) =>
      fxStompFace(l10n, fxEntryArt(effect, live: live)!)!;

  /// The first factory preset of [family] that holds [module].
  BuiltInEffect pedal(String module, String family) {
    final m = fxModuleNamed(module)!;
    return factoryPedal(
      m,
      presets.firstWhere(
        (p) => p.family == family && fxPresetModules(p).contains(m),
      ),
    );
  }

  test('every catalogue module and every standalone built-in has a look, '
      'and only they do', () {
    expect(kFxStompSpecs.keys.toSet(), {
      ...kFxModules.map((m) => m.name),
      ...kFxBuiltInLooks.values,
    });
  });

  test('every standalone built-in is drawn with its look and shows its own '
      'controls (#1730)', () {
    final singles = [
      for (final type in TrackEffectType.values)
        if (type != TrackEffectType.none && !type.isRackKind) type,
    ];
    expect(kFxBuiltInLooks.keys.toSet(), singles.toSet());
    for (final type in singles) {
      final entry = BuiltInEffect(type: type);
      final face = faceOf(entry);
      expect(face.spec, kFxStompSpecs[kFxBuiltInLooks[type]], reason: '$type');
      expect(face.knobs.map((k) => k.label), [
        for (final p in type.params) label(p.key),
      ], reason: '$type');
      expect(face.knobs.map((k) => k.setting), [
        for (var i = 0; i < type.params.length; i++) entry.params[i],
      ], reason: '$type');
    }
  });

  test("every standalone built-in's face prints its own English name, in "
      "its look's case (#1754)", () {
    final want = {
      TrackEffectType.drive: 'Drive',
      TrackEffectType.filter: 'FILTER',
      TrackEffectType.delay: 'DELAY',
      TrackEffectType.tremolo: 'Tremolo',
      TrackEffectType.octaver: 'OCTAVER',
      TrackEffectType.echo: 'ECHO',
      TrackEffectType.reverb: 'REVERB',
    };
    expect(want.keys.toSet(), kFxBuiltInLooks.keys.toSet());
    for (final MapEntry(key: type, value: name) in want.entries) {
      expect(faceOf(BuiltInEffect(type: type)).name, name, reason: '$type');
    }
  });

  test("a rack's pedal keeps its look's own name, also where a built-in "
      'shares the look', () {
    for (final module in ['Overdrive', 'Low-pass filter', 'Octaver']) {
      final entry = BuiltInEffect(
        type: TrackEffectType.overdrive,
        module: module,
      );
      expect(faceOf(entry).name, kFxStompSpecs[module]!.name, reason: module);
    }
  });

  test('an entry that names a catalogue module is drawn as the module, '
      "not as its engine type's look", () {
    final entry = BuiltInEffect(
      type: TrackEffectType.reverb,
      module: 'Ambience',
    );
    expect(faceOf(entry).spec, kFxStompSpecs['Ambience']);
    // A module name the catalogue does not have is no pedal at all.
    expect(
      fxEntryArt(entry.copyWith(module: 'Removed module'), live: true),
      isNull,
    );
  });

  test('every typeface a look names is bundled with the app', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final families = RegExp(
      r'^    - family: (.+)$',
      multiLine: true,
    ).allMatches(pubspec).map((m) => m.group(1)!.trim()).toSet();
    for (final MapEntry(key: module, value: spec) in kFxStompSpecs.entries) {
      expect(families, contains(spec.font), reason: module);
    }
  });

  test('every look prints a name of its own', () {
    final names = [for (final spec in kFxStompSpecs.values) spec.name];
    expect(names.toSet(), hasLength(names.length));
  });

  test('names and labels print dark on a light body, light on a dark one, '
      'unless the design sets the ink', () {
    expect(kFxStompSpecs['High-pass gate']!.bodyInk, kFxStompDarkInk);
    expect(kFxStompSpecs['Delay']!.bodyInk, kFxStompLightInk);
    expect(kFxStompSpecs['Amp']!.bodyInk, const Color(0xFF2A1A08));
    expect(kFxStompSpecs['Spring reverb']!.bodyInk, const Color(0xFFF1D39A));
    // A window face's labels print on its panel.
    expect(kFxStompSpecs['Pitch shift']!.panelInk, kFxStompDarkInk);
  });

  group('every factory pedal', () {
    test('wears its look and shows only its own controls, as many as its '
        'face holds', () {
      final drawn = <String>{};
      for (final preset in presets) {
        for (final module in fxPresetModules(preset)) {
          final entry = factoryPedal(module, preset);
          final face = faceOf(entry);
          final where = '${module.name} in ${preset.family}/${preset.name}';
          expect(face.spec, kFxStompSpecs[module.name], reason: where);
          final room = face.spec.face.maxKnobs;
          // A real control, never one the pedal does not have, and one knob
          // for a time set by note or by time.
          final controls = fxPedalControls(entry);
          final count = controls.keys.length;
          expect(face.knobs.length, count.clamp(0, room), reason: where);
          expect(
            controls.keys.map(label),
            containsAll(face.knobs.map((k) => k.label)),
            reason: where,
          );
          // A module the table picks for gets exactly those controls.
          final preferred = kFxStompKnobKeys[module.name];
          if (preferred != null && count > room) {
            expect(
              face.knobs.map((k) => k.label).toSet(),
              preferred.map(label).toSet(),
              reason: where,
            );
          }
          drawn.add(module.name);
        }
      }
      // Every module the catalogue names is on some factory pedal, so the
      // loop above has drawn each of them.
      expect(drawn, kFxModules.map((m) => m.name).toSet());
    });
  });

  group('a variant with more controls than its face holds', () {
    test("shows the four-band EQ's gains and cuts, not its whole low band", () {
      final eq = pedal('Four-band EQ', "Ed's Rack");

      expect(fxEntryControls(eq).keys, hasLength(14));
      expect(faceOf(eq).knobs.map((k) => k.label), [
        label('low_cut'),
        label('low_gain'),
        label('lo_mid_gain'),
        label('hi_mid_gain'),
        label('high_gain'),
        label('high_cut'),
      ]);
    });

    test('tops the table up from the front until the face is full', () {
      // Only the four gains of the table, among eight controls.
      const controls = (
        params: [0, 1, 2, 3, 4, 5, 6, 7],
        keys: [
          'low_freq',
          'low_gain',
          'lo_mid_freq',
          'lo_mid_gain',
          'hi_mid_freq',
          'hi_mid_gain',
          'high_freq',
          'high_gain',
        ],
      );

      expect(fxStompKnobs('Four-band EQ', controls, room: 6), [
        0,
        1,
        2,
        3,
        5,
        7,
      ]);
    });

    test('otherwise shows the first ones the rack editor lists', () {
      final face = faceOf(pedal('Dub delay', 'Dub Rack'));

      expect(face.spec.face, FxStompFaceKind.treadle);
      expect(face.knobs.map((k) => k.label), [
        label('delay_time'),
        label('feedback'),
        label('damp'),
        label('lr_ratio'),
      ]);
    });

    test('a delay set to a time keeps its knobs, the first at the time', () {
      final note = pedal('Dub delay', 'Dub Rack');
      final time = note.copyWith(
        params: [...note.params]
          ..[9] = 1
          ..[10] = .25,
      );

      expect(
        faceOf(time).knobs.map((k) => k.label),
        faceOf(note).knobs.map((k) => k.label),
      );
      expect(faceOf(note).knobs.first.setting, note.params[0]);
      expect(faceOf(time).knobs.first.setting, .25);
    });

    test('a rocker shows none', () {
      final face = faceOf(pedal('Whammy', 'Guitar Rack'));

      expect(fxEntryControls(pedal('Whammy', 'Guitar Rack')).keys, isNotEmpty);
      expect(face.knobs, isEmpty);
    });
  });

  test('a box face holds six', () {
    final face = faceOf(pedal('Reverb', 'Drum Rack'));

    expect(face.spec.face, FxStompFaceKind.box);
    expect(face.knobs, hasLength(6));
  });

  test('a dial prints its value with its sign', () {
    final entry = pedal('Volume', 'Guitar Rack');
    String? at(double setting) =>
        faceOf(entry.copyWith(params: [...entry.params]..[0] = setting))
            .knobs
            .single
            .value;

    expect(at(19 / 24), '+7 dB');
    expect(at(.4), '-2.4 dB');
    expect(at(.5), '0 dB');
    expect(faceOf(pedal('Overdrive', "Ed's Rack")).knobs.first.value, isNull);
  });

  test('a live knob points where its control is set', () {
    final entry = pedal('Overdrive', "Ed's Rack");
    final turned = entry.copyWith(
      params: [...entry.params]
        ..[0] = 0
        ..[1] = 1,
    );

    expect(faceOf(turned).knobs.map((k) => k.setting), [0, 1]);
  });

  test('the LED is on while the effect is engaged', () {
    final entry = pedal('Overdrive', "Ed's Rack");

    expect(faceOf(entry.copyWith(enabled: true)).led, FxStompLed.on);
    expect(faceOf(entry.copyWith(enabled: false)).led, FxStompLed.off);
    // A chain switched off passes nothing through its pedals.
    expect(
      fxStompFace(l10n, fxEntryArt(entry, live: true, chainOn: false)!)!.led,
      FxStompLed.off,
    );
    // A still picture shows no state: its surface does not follow the rig.
    expect(
      faceOf(entry.copyWith(enabled: false), live: false).led,
      FxStompLed.still,
    );
  });

  test('a still picture is the same picture whatever the settings', () {
    final entry = pedal('Overdrive', "Ed's Rack");
    final turned = entry.copyWith(params: [...entry.params]..[0] = 0);

    expect(fxEntryArt(turned, live: false), fxEntryArt(entry, live: false));
    expect(
      fxEntryArt(turned, live: true),
      isNot(fxEntryArt(entry, live: true)),
    );
    expect(faceOf(turned, live: false).knobs, faceOf(entry, live: false).knobs);
  });

  test(
    'a catalogue pedal this build runs as a plugin draws, without knobs',
    () {
      const plugin = PluginEffect(
        ref: PluginRef(format: PluginFormat.vst3, id: 'harmony'),
        module: 'Harmonizer',
      );

      final art = fxEntryArt(plugin, live: true);
      expect(art, isNotNull);
      expect(fxStompFace(l10n, art!)!.knobs, isEmpty);
      expect(fxStompFace(l10n, art)!.spec, kFxStompSpecs['Harmonizer']);
    },
  );

  test('an effect that is not a catalogue pedal has no picture', () {
    expect(
      fxEntryArt(BuiltInEffect(type: TrackEffectType.eq), live: true),
      isNull,
    );
    expect(
      fxEntryArt(
        BuiltInEffect(type: TrackEffectType.eq, module: 'Removed module'),
        live: true,
      ),
      isNull,
    );
  });
}
