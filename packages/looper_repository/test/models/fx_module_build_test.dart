import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:looper_repository/src/models/track_effect.dart';

/// One real preset's worth of parameters, as the catalogue files carry them:
/// Ed's Rack / Acoustic Rhythm 1, trimmed to the modules under test.
FxPreset _preset(Map<String, double> params) => FxPreset(
  family: "Ed's Rack",
  name: 'Acoustic Rhythm 1',
  id: 'ed53e7b8-a878-4907-8c61-f529eaa3d5d0',
  type: 0,
  params: params,
);

FxModule _module(String name) => kFxModules.firstWhere((m) => m.name == name);

void main() {
  group('every module', () {
    test('the engine builds every catalogue module', () {
      for (final module in kFxModules) {
        expect(
          fxModuleBuild(module).type,
          isNot(TrackEffectType.none),
          reason: module.name,
        );
      }
    });

    test("each rack's delay carries the controls its rack shows", () {
      // The Drum Rack's delay carries its Freq on the Drum's own delay
      // (#1473), and the seven racks with the mode delay every control.
      final drum = fxModuleBuild(_module('Delay'), family: 'Drum Rack');
      expect(drum.params, [
        'Del Time',
        'Del Feedback',
        'Del Mix',
        null,
        'Del Freq',
      ]);
      expect(drum.fixed, {3: 12 / 13});
      final mode = fxModuleBuild(_module('Delay'), family: 'Guitar Rack');
      expect(mode.params, ['Del Time', 'Del Feedback', 'Del Mix', 'Del Mode']);
    });

    test("the Dub Rack's delay builds from its own power key and keys", () {
      final dub = fxModuleBuild(_module('Dub delay'));

      expect(dub.type, TrackEffectType.modeDelay);

      final entry = fxModuleEntry(
        _module('Dub delay'),
        const FxPreset(
          family: 'Dub Rack',
          name: 'Light',
          id: 'dub',
          type: 4,
          params: {
            'Dub Delay': 0,
            'Del Time': 0.3,
            'Del Feedback': 0.6,
            'Del Damp': 0.5,
            'Del L/R Ratio': 0.5,
            'Del Res-Freq': 0.5,
            'Del Reso': 0.5,
          },
        ),
      );
      // Powered by `Dub Delay`, which the dub reverb used to take as one of
      // its own parameters, leaving the delay always on.
      expect(entry.enabled, isFalse);
      expect(entry.params[0], closeTo(0.3, 1e-9));
      expect(entry.params[1], closeTo(0.6, 1e-9));
      // Echoes only: the Dub path's dry comes from the rack's paths (#891).
      expect(entry.params[2], 1);
      // The Dub's own delay (#1473), the kind's last position, with its
      // damping, ratio, resonance and resonance frequency.
      expect(entry.params[3], 1);
      expect(entry.params.sublist(5, 9), [0.5, 0.5, 0.5, 0.5]);
      expect(fxEntryBuild(entry)?.exposed, [0, 9, 10, 1, 5, 6, 7, 8]);
      expect(dub.path, FxModulePath.dub);
    });

    test("each rack's reverb carries the controls its rack shows", () {
      Map<String, List<String?>> params(String family) => {
        family: fxModuleBuild(_module('Reverb'), family: family).params,
      };
      // The modes' racks: Length, Mix, the mode and (where shown) Bright;
      // Ed's plays HALL; the Drum Rack's ER rooms and their controls.
      expect(params('Vocal Rack'), {
        'Vocal Rack': ['Rev Length', 'Rev Mix', 'Rev Mode', 'Rev Bright'],
      });
      expect(params('Studio Rack'), {
        'Studio Rack': ['Rev Length', 'Rev Mix', 'Rev Mode'],
      });
      expect(params("Ed's Rack"), {
        "Ed's Rack": ['Rev Length', 'Rev Mix', null, 'Rev Bright'],
      });
      expect(params('Drum Rack'), {
        'Drum Rack': [
          'Rev Length',
          'Rev Mix',
          'Rev ER',
          null,
          'Rev Lo/Hi',
          'Rev Tail/ER',
          'Rev Density',
        ],
      });
    });
  });

  group('building an entry', () {
    test("reads the preset's values into the parameters they feed", () {
      final entry = fxModuleEntry(
        _module('Delay'),
        _preset(const {
          'Delay': 1,
          'Del Time': 0.42,
          'Del Feedback': 0.35,
          'Del Mix': 0.25,
          'Del Mode': 0.545,
        }),
      );

      expect(entry.type, TrackEffectType.modeDelay);
      expect(entry.params[0], closeTo(0.42, 1e-9));
      expect(entry.params[1], closeTo(0.35, 1e-9));
      expect(entry.params[2], closeTo(0.25, 1e-9));
      // The preset's 6 of 0..11 lands on the kind's 6 of 0..13.
      expect(entry.params[3], closeTo(6 / 13, 1e-9));
      // 1/8D and RESO LO, positions 8 and 6.
      expect(entry.type.params[0].positionOf(entry.params[0]), 8);
      expect(entry.type.params[3].positionOf(entry.params[3]), 6);
    });

    test("follows the preset's own power key", () {
      expect(
        fxModuleEntry(_module('Delay'), _preset(const {'Delay': 0})).enabled,
        isFalse,
      );
      expect(
        fxModuleEntry(_module('Delay'), _preset(const {'Delay': 1})).enabled,
        isTrue,
      );
      // The compressor is `Comp` in most families and `Compressor` in Ed's
      // Rack, and either spelling has to be read.
      expect(
        fxModuleEntry(
          _module('Compressor'),
          _preset(const {'Compressor': 0}),
        ).enabled,
        isFalse,
      );
      expect(
        fxModuleEntry(
          _module('Compressor'),
          _preset(const {'Comp': 0}),
        ).enabled,
        isFalse,
      );
    });

    test('a parameter the preset says nothing about keeps the engine default, '
        'rather than falling to zero', () {
      // A preset without Octave 1 Vol keeps the kind's own 100 %, not 0,
      // which would silence the voice.
      final entry = fxModuleEntry(
        _module('Octaver'),
        _preset(const {'Oct': 1, 'Oct High Mode': 0, 'Octave Mix': 1}),
      );
      final engineDefault = BuiltInEffect(type: TrackEffectType.dualOctaver);

      expect(entry.type, TrackEffectType.dualOctaver);
      expect(entry.params[1], engineDefault.params[1]);
      expect(entry.params[1], 1.0);
      expect(entry.params[2], 1.0);
    });

    test("keeps the preset's id and every value it gives the module, "
        'including the ones this build drops', () {
      final entry = fxModuleEntry(
        _module('Delay'),
        _preset(const {
          'Delay': 1,
          'Del Time': 0.42,
          'Del Mode': 0.545,
          'Rev Mix': 0.05,
        }),
      );

      expect(entry.presetId, 'ed53e7b8-a878-4907-8c61-f529eaa3d5d0');
      // `Del Mode` has no engine parameter and is kept anyway; `Rev Mix` is
      // the reverb's, so it is not this entry's.
      expect(entry.source, {'Delay': 1, 'Del Time': 0.42, 'Del Mode': 0.545});
      expect(decodeTrackEffects(encodeTrackEffects([entry])).single, entry);
    });

    test('gives Smart Tune and the Harmonizer their own Vocal Tuner keys', () {
      // Vocal Tuner Rack / Midi Harm Mid, trimmed: Smart Tune is off.
      const preset = FxPreset(
        family: 'Vocal Tuner Rack',
        name: 'Midi Harm Mid',
        id: 'midi-harm',
        type: 7,
        params: {
          'Smart Tune': 0,
          'Harmonize': 1,
          'Mode': 0,
          'Auto Source': 1,
          'Key': 0,
          'Scale': 0,
          'Scale Root': 9 / 11,
          'Scale Type': 1 / 13,
          'Speed': 0.4,
          'Voice 1 Vol': 0.7,
        },
      );

      final tune = fxModuleEntry(_module('Smart tune'), preset);
      final harm = fxModuleEntry(_module('Harmonizer'), preset);

      expect(tune.enabled, isFalse);
      expect(tune.source, {
        'Smart Tune': 0,
        'Scale Root': 9 / 11,
        'Scale Type': 1 / 13,
        'Speed': 0.4,
      });
      expect(harm.enabled, isTrue);
      expect(harm.source, {
        'Harmonize': 1,
        'Mode': 0,
        'Auto Source': 1,
        'Key': 0,
        'Scale': 0,
        'Voice 1 Vol': 0.7,
      });
    });

    test('an out-of-range preset value is clamped rather than pushed on', () {
      final entry = fxModuleEntry(
        _module('Delay'),
        _preset(const {'Del Time': 2, 'Del Feedback': -1}),
      );

      expect(entry.params[0], 1.0);
      expect(entry.params[1], 0.0);
    });
  });

  group('building a whole rack', () {
    test('Master Vol becomes the rack level, on the last entry, and no '
        'module parameter', () {
      final entries = fxRackEntries(
        _preset(const {
          'Comp': 1,
          'Delay': 1,
          'Del Time': 0.4,
          'Master Vol': 0.7083,
        }),
      );

      expect(entries.map((e) => e.module), ['Compressor', 'Delay']);
      // Read back the way the editor reads a rack's level.
      final group = fxChainGroups([
        for (final e in entries)
          e.copyWith(
            rack: const FxRack(id: 'r', name: 'Rack'),
          ),
      ]).single;
      // 0.7083 is -12 + 24 * 0.7083 = 5.0 dB on the Looper X's scale.
      expect(fxRackLevelDb(group.channels.level), 5.0);
      expect(group.channels.level, closeTo(1.7783, 1e-4));
      expect(entries.first.channels, FxChannels.defaults);
      for (final entry in entries) {
        expect(entry.source.containsKey('Master Vol'), isFalse);
      }
    });

    test('a preset without Master Vol leaves the rack at unity', () {
      final entries = fxRackEntries(_preset(const {'Delay': 1}));

      expect(entries.single.channels.level, 1);
    });

    test('Master Vol 0.5 is unity, and a level above +6 dB plays as set', () {
      expect(
        fxRackEntries(_preset(const {'Delay': 1, 'Master Vol': 0.5}))
            .single
            .channels
            .level,
        1,
      );
      // Guitar Rack / Rhythm Atmos: +10.6 dB, past the old ceiling of x2.
      final loud = fxRackEntries(
        _preset(const {'Delay': 1, 'Master Vol': 0.94166667}),
      ).single.channels.level;
      expect(fxRackLevelDb(loud), 10.6);
      expect(loud, closeTo(3.3884, 1e-4));
    });

    test('a Master Vol outside 0..1 is clamped to -12 and +12 dB', () {
      final low = fxRackEntries(_preset(const {'Delay': 1, 'Master Vol': -0.2}))
          .single
          .channels
          .level;
      final high = fxRackEntries(_preset(const {'Delay': 1, 'Master Vol': 1.3}))
          .single
          .channels
          .level;

      expect(fxRackLevelDb(low), -12);
      expect(low, closeTo(0.2512, 1e-4));
      expect(fxRackLevelDb(high), 12);
      expect(high, closeTo(3.9811, 1e-4));
    });

    test('only the modules the preset turns on, with the level on the last '
        'one kept when the last module is off (#1513)', () {
      final preset = _preset(const {
        'Comp': 1,
        'Delay': 0,
        'Del Time': 0.4,
        'Master Vol': 0.7083,
      });

      final all = fxRackEntries(preset);
      final on = fxRackEntries(preset, onlyEnabled: true);

      expect(all.map((e) => e.module), ['Compressor', 'Delay']);
      expect(on.map((e) => e.module), ['Compressor']);
      expect(on.single.enabled, isTrue);
      expect(fxRackLevelDb(on.single.channels.level), 5.0);
      expect(on.single.params, all.first.params);
    });
  });

  group('fxFactoryRack', () {
    final preset = _preset(const {'Comp': 1, 'Delay': 0, 'Master Vol': 0.5});

    test('groups the entries under a new rack named after the preset, with '
        "its family's art, at the placement given", () {
      final entries = fxFactoryRack(preset, placement: FxPlacement.pre);

      expect(entries.map((e) => e.module), ['Compressor', 'Delay']);
      final rack = entries.first.rack!;
      expect(rack.name, 'Acoustic Rhythm 1');
      expect(rack.art, 'edsguitar');
      for (final entry in entries) {
        expect(entry.rack, rack);
        expect(entry.placement, FxPlacement.pre);
      }
      expect(entries, [
        for (final e in fxRackEntries(preset))
          e.copyWith(placement: FxPlacement.pre, rack: rack),
      ]);
    });

    test('adds into a rack it is given, and can keep only the pedals on', () {
      const into = FxRack(id: 'r', name: 'Mine');

      final entries = fxFactoryRack(
        preset,
        placement: FxPlacement.post,
        into: into,
        onlyEnabled: true,
      );

      expect(entries.single.module, 'Compressor');
      expect(entries.single.rack, into);
    });
  });

  group('reading a preset', () {
    test('lists the modules it names, by power key or by parameter', () {
      // Some presets carry a module's controls without its power key and the
      // other way round, so either is enough to say the rack has it.
      final byKey = fxPresetModules(_preset(const {'Pumper': 1}));
      expect(byKey.map((m) => m.name), ['Pumper']);

      final byParam = fxPresetModules(_preset(const {'Del Time': 0.4}));
      expect(byParam.map((m) => m.name), ['Delay']);
    });

    test("follows the rack's measured processing order", () {
      final modules = fxPresetModules(
        _preset(const {'Delay': 0, 'Comp': 1, 'Reverb': 1}),
      );

      // Ed's Rack runs Reverb before Delay, although its editor draws Delay
      // first.
      expect(modules.map((m) => m.name), ['Compressor', 'Reverb', 'Delay']);
    });

    test('keeps the modules the order does not place, after the placed ones '
        'and in table order', () {
      final modules = fxPresetModules(
        _preset(const {
          'Vinyl': 1,
          'Pumper': 1,
          'Delay': 1,
          'Slicer': 1,
          'Oct': 1,
        }),
      );

      expect(modules.map((m) => m.name), [
        'Octaver',
        'Delay',
        'Pumper',
        'Slicer',
        'Vinyl',
      ]);
    });

    test('keeps every module, in table order, for a family with no '
        'order', () {
      const preset = FxPreset(
        family: 'Unknown Rack',
        name: 'Unknown',
        id: 'unknown',
        type: 0,
        params: {'Reverb': 1, 'Wah': 1, 'Comp': 1, 'Amp': 1},
      );

      expect(kFxRackOrders.containsKey(preset.family), isFalse);
      expect(fxPresetModules(preset).map((m) => m.name), [
        'Amp',
        'Compressor',
        'Wah',
        'Reverb',
      ]);
    });

    test('names nothing for a preset carrying nothing it knows', () {
      expect(fxPresetModules(_preset(const {'Nonsense': 1})), isEmpty);
    });
  });

  group('the EQ variants', () {
    FxPreset preset(String family, Map<String, double> params) =>
        FxPreset(family: family, name: 'p', id: 'p', type: 0, params: params);
    double hz(BuiltInEffect e, int i) => e.type.params[i].valueAt(e.params[i]);

    test("Ed's 4-band EQ copies every control as it is", () {
      final build = fxModuleBuild(_module('Four-band EQ'), family: "Ed's Rack");
      expect(build.type, TrackEffectType.eq);
      expect(build.exposed, List<int>.generate(14, (i) => i));

      final e = fxModuleEntry(
        _module('Four-band EQ'),
        preset("Ed's Rack", const {
          'EQ 4-Band': 1,
          'EQ Low Cut': 0.21,
          'EQ Low Q': 1,
          'EQ Lo Mid Freq': 0.17574,
          'EQ Hi Mid': 0.75,
          'EQ Hi Mid Freq': 0.66061,
          'EQ High Freq': 0.5278,
        }),
      );
      expect(e.type, TrackEffectType.eq);
      // The kind's rows are the Looper X's controls: copied as they are.
      expect(e.params[0], closeTo(0.21, 1e-12));
      expect(e.params[5], closeTo(0.17574, 1e-12));
      // Lo Mid on 40..8000 Hz, Hi Mid on 120..16000 Hz, High on
      // 1200..20000 Hz, Low Q up to 10.
      expect(hz(e, 5), closeTo(101.5, 0.05));
      expect(hz(e, 8), closeTo(3040, 1));
      expect(hz(e, 11), closeTo(5298, 1));
      expect(hz(e, 3), closeTo(10, 1e-9));
      // Gains share the kind's -18..18 dB scale.
      expect(e.type.params[7].valueAt(e.params[7]), closeTo(9, 1e-9));
      // Four bells and both cuts.
      expect(e.type.params[14].positionOf(e.params[14]), 1);
    });

    test('the Drum Rack: shelves at 2/3 gain, one swept mid, no cuts', () {
      final e = fxModuleEntry(
        _module('Four-band EQ'),
        preset('Drum Rack', const {
          'EQ': 1,
          'EQ Low': 1,
          'EQ Mid': 0.25,
          'EQ Mid Freq': 0.5,
          'EQ High': 0.6,
        }),
      );
      expect(hz(e, 5), closeTo(40 * math.sqrt(200), 1e-6));
      expect(e.type.params[4].valueAt(e.params[4]), closeTo(-9, 1e-9));
      // The gains copy as they are: +18 and +3.6 shown, which the shelves
      // apply as +12 and +2.4 (-12 + 24 v).
      expect(e.type.params[1].valueAt(e.params[1]), closeTo(18, 1e-9));
      expect(-12 + 24 * e.params[1], closeTo(12, 1e-9));
      expect(-12 + 24 * e.params[10], closeTo(2.4, 1e-6));
      expect(hz(e, 2), closeTo(200, 1e-6));
      // A shelf applies its Q row on 0.4..2: Q 0.5 and 0.7.
      expect(0.4 * math.pow(5, e.params[3]), closeTo(0.5, 1e-9));
      expect(hz(e, 6), closeTo(0.9, 1e-9));
      expect(hz(e, 11), closeTo(4000, 1e-6));
      expect(0.4 * math.pow(5, e.params[12]), closeTo(0.7, 1e-9));
      expect(e.type.params[14].positionOf(e.params[14]), 0);

      final build = fxEntryBuild(e)!;
      expect(build.exposed, [1, 4, 5, 10]);
      expect(build.labels[4], 'mid_gain');
    });

    test('the Rhythmic Rack is the parametric EQ with its Q at 1', () {
      const keys = {
        'EQ': 1.0,
        'EQ Low Cut': 0.0,
        'EQ High Cut': 1.0,
        'EQ Mid Freq': 0.5,
        'EQ Mid Gain': 0.5,
      };
      final rhythmic = fxModuleEntry(
        _module('Parametric EQ'),
        preset('Rhythmic Rack', keys),
      );
      // The bell is the high-mid band, as on the Looper X.
      expect(fxEntryBuild(rhythmic)!.exposed, [0, 7, 8, 13]);
      expect(
        rhythmic.type.params[9].valueAt(rhythmic.params[9]),
        closeTo(1, 1e-9),
      );
      expect(hz(rhythmic, 8), closeTo(120 * math.sqrt(16000 / 120), 1e-6));
    });

    test("the Dub Rack's Mid Freq sets the gain of a bell held at 2 kHz", () {
      final dub = fxModuleEntry(
        _module('Parametric EQ'),
        preset('Dub Rack', const {
          'Para EQ': 1,
          'EQ Low Cut': 0,
          'EQ High Cut': 1,
          'EQ Mid Freq': 0.25,
          'EQ Mid Gain': 0.75,
          'EQ Mid Q': 0.2,
        }),
      );
      expect(dub.enabled, isTrue);
      expect(hz(dub, 8), closeTo(2000, 1e-6));
      // The order a player reads them in: the frequency beside its gain.
      expect(fxEntryControls(dub).keys, [
        'low_cut',
        'mid_gain',
        'mid_freq',
        'mid_q',
        'high_cut',
      ]);
      // A preset loads Mid Gain's setting, and each shows its own.
      expect(dub.params[7], 0.75);
      expect(dub.params[15], 0.25);
      // The last one moved wins.
      final freq = fxEntryWithSettings(dub, const {15: 0.1});
      expect((freq.params[15], freq.params[7]), (0.1, 0.1));
      final gain = fxEntryWithSettings(freq, const {7: 0.9});
      expect((gain.params[15], gain.params[7]), (0.1, 0.9));
      // Both at once: Mid Gain, as a preset loads them; and a Mid Freq that
      // does not change leaves the gain alone.
      final both = fxEntryWithSettings(dub, const {7: 0.6, 15: 0.1});
      expect((both.params[15], both.params[7]), (0.1, 0.6));
      expect(fxEntryWithSettings(gain, const {15: 0.1}).params, gain.params);
      expect(fxEntryWrites(dub, 9, 0.5), {9: 0.5});
      // The Lo-Fi Rack's still moves its bell.
      final lofi = fxModuleEntry(
        _module('Parametric EQ'),
        preset('Lo-Fi Rack', const {'Para EQ': 1, 'EQ Mid Freq': 0.5}),
      );
      expect(hz(lofi, 8), closeTo(120 * math.sqrt(16000 / 120), 1e-6));
      expect(fxEntryWrites(lofi, 8, 0.1), {8: 0.1});
    });

    test('Studio, Vocal and Vocal Tuner show four gains on fixed bells', () {
      for (final family in ['Studio Rack', 'Vocal Rack', 'Vocal Tuner Rack']) {
        final e = fxModuleEntry(
          _module('Four-band EQ'),
          preset(family, const {
            'EQ': 1,
            'EQ Low': 0.5,
            'EQ Mid': 0.5,
            'EQ High': 0.5,
            'EQ Air': 0.7,
          }),
        );
        final build = fxEntryBuild(e)!;
        expect(build.exposed, [1, 4, 7, 10], reason: family);
        expect(fxEntryControls(e).keys, [
          'low_gain',
          'mid_gain',
          'high_gain',
          'air_gain',
        ]);
        expect(e.type.params[10].valueAt(e.params[10]), closeTo(7.2, 1e-6));
        expect(
          [hz(e, 2), hz(e, 5), hz(e, 8), hz(e, 11)],
          [
            closeTo(300, 1e-6),
            closeTo(900, 1e-6),
            closeTo(2700, 1e-6),
            closeTo(8100, 1e-6),
          ],
        );
        expect(
          [hz(e, 3), hz(e, 6), hz(e, 9), hz(e, 12)],
          [
            closeTo(3.6, 1e-9),
            closeTo(1.2, 1e-9),
            closeTo(1.2, 1e-9),
            closeTo(3.6, 1e-9),
          ],
        );
        expect(e.type.params[14].positionOf(e.params[14]), 2);
      }
    });
  });

  group('the dynamics variants', () {
    FxPreset preset(String family, Map<String, double> params) =>
        FxPreset(family: family, name: 'p', id: 'p', type: 0, params: params);
    double value(BuiltInEffect e, int i) =>
        e.type.params[i].valueAt(e.params[i]);

    test("Ed's compressor copies all five controls", () {
      final build = fxModuleBuild(_module('Compressor'), family: "Ed's Rack");
      expect(build.type, TrackEffectType.compressor);
      expect(build.exposed, [0, 1, 2, 3, 4]);

      final e = fxModuleEntry(
        _module('Compressor'),
        preset("Ed's Rack", const {
          'Compressor': 1,
          'Comp Thresh': 0.35,
          'Comp Ratio': 0.758,
          'Comp Attack': 0.5,
          'Comp Release': 0.5,
          'Comp Make-Up': 0.06,
        }),
      );
      // The derived tables' readings of these settings.
      expect(value(e, 0), closeTo(-21, 1e-6));
      expect(value(e, 1), closeTo(4.0, 0.01));
      expect(value(e, 2), closeTo(math.sqrt(0.1 * 300), 1e-6));
      expect(value(e, 3), closeTo(math.sqrt(10 * 4000), 1e-6));
      // The make-up row is the Looper X's control: 1.8 dB.
      expect(value(e, 4), closeTo(1.8, 1e-6));
      expect(fxEntryControls(e).keys, [
        'threshold',
        'ratio',
        'attack',
        'release',
        'makeup',
      ]);
    });

    test('a Dub compressor holding Comp Attack stays the Dub variant: the '
        'entry stores the variant it was built as (#1421)', () {
      final e = fxModuleEntry(
        _module('Compressor'),
        preset('Dub Rack', const {
          'Comp': 1,
          'Comp Thresh': 0.7,
          'Comp Attack': 0.2,
          'Comp Make-Up': 0.2,
        }),
      );
      expect(e.variant, 'Dub Rack');
      expect(fxEntryBuild(e)!.exposed, [0, 4]);
      // The key guess an entry saved without a variant gets once at decode
      // picks the Drum variant for these keys; a stored variant is never
      // guessed again.
      expect(fxLegacyEntryVariant(e.copyWith()), 'Drum Rack');
      // Saved inside a Dub rack, the guess takes the rack's own family.
      expect(
        fxLegacyEntryVariant(
          e.copyWith(
            rack: FxRack(id: 'r', name: 'Dub', art: kFxFamilySlugs['Dub Rack']),
          ),
        ),
        'Dub Rack',
      );
      final decoded = decodeTrackEffects(encodeTrackEffects([e])).single;
      expect((decoded as BuiltInEffect).variant, 'Dub Rack');
    });

    test('an entry saved before entries stored their variant takes the '
        'key guess once, at decode, and keeps it from then on', () {
      final built = fxModuleEntry(
        _module('Compressor'),
        preset('Drum Rack', const {
          'Comp': 1,
          'Comp Thresh': 0.7,
          'Comp Attack': 0.2,
          'Comp Make-Up': 0.2,
        }),
      );
      final legacy = (jsonDecode(encodeTrackEffects([built])) as List)
          .cast<Map<String, dynamic>>()
          .map((m) => Map<String, dynamic>.of(m)..remove('variant'))
          .toList();
      expect(legacy.single.containsKey('variant'), isFalse);
      final converted =
          decodeTrackEffects(jsonEncode(legacy)).single as BuiltInEffect;
      expect(converted.variant, 'Drum Rack');
      expect(fxEntryBuild(converted)!.exposed, [0, 2, 4]);
      expect(encodeTrackEffects([converted]), contains('"variant"'));
      // An entry with no variant and no conversion is no rack pedal.
      expect(
        fxEntryBuild(
          BuiltInEffect(
            type: built.type,
            params: built.params,
            module: built.module,
            source: built.source,
          ),
        ),
        isNull,
      );
    });

    test("the Drum Rack's attack reads on the Looper X's 0.1 to 300 ms", () {
      final e = fxModuleEntry(
        _module('Compressor'),
        preset('Drum Rack', const {
          'Comp': 1,
          'Comp Thresh': 0.7,
          'Comp Attack': 0.2,
          'Comp Make-Up': 0.2,
        }),
      );
      expect(e.type, TrackEffectType.compressor);
      expect(value(e, 2), closeTo(0.1 * math.pow(3000, 0.2), 1e-6));
      expect(value(e, 0), closeTo(-42, 1e-6));
      // The hidden ratio and release, as the Looper X's Drum Rack sets them.
      expect(value(e, 1), closeTo(4, 1e-9));
      expect(value(e, 3), closeTo(50, 1e-6));
      expect(value(e, 4), closeTo(6, 1e-6));
      expect(fxEntryBuild(e)!.exposed, [0, 2, 4]);
    });

    test('Dub, Studio, Vocal and Vocal Tuner show threshold and make-up', () {
      // The hidden ratio, attack and release: the Looper X's Vocal Rack's,
      // and the Dub Rack's as measured.
      const hidden = {
        'Dub Rack': (6.0, 1.0, 80.0),
        'Studio Rack': (4.0, 4.0, 80.0),
        'Vocal Rack': (4.0, 4.0, 80.0),
        'Vocal Tuner Rack': (4.0, 4.0, 80.0),
      };
      for (final MapEntry(key: family, value: h) in hidden.entries) {
        final e = fxModuleEntry(
          _module('Compressor'),
          preset(family, const {
            'Comp': 1,
            'Comp Thresh': 0.8,
            'Comp Make-Up': 0.6,
          }),
        );
        expect(fxEntryBuild(e)!.exposed, [0, 4], reason: family);
        expect(value(e, 0), closeTo(-48, 1e-6));
        expect(value(e, 4), closeTo(18, 1e-6));
        expect(value(e, 1), closeTo(h.$1, 1e-6), reason: family);
        expect(value(e, 2), closeTo(h.$2, 1e-6), reason: family);
        expect(value(e, 3), closeTo(h.$3, 1e-6), reason: family);
      }
    });

    test('the transient shaper and the high-pass gate copy every control', () {
      final t = fxModuleEntry(
        _module('Transient'),
        preset('Drum Rack', const {
          'Transient': 1,
          'Attack': 0.75,
          'Attack Length': 0.48,
          'Sustain': 0.6,
        }),
      );
      expect(t.type, TrackEffectType.transient);
      expect(t.params.take(3), [0.75, 0.48, 0.6]);
      expect(fxEntryBuild(t)!.exposed, [0, 1, 2]);

      final g = fxModuleEntry(
        _module('High-pass gate'),
        preset('Vocal Tuner Rack', const {
          'HP/Gate': 1,
          'Highpass': 0.2,
          'Gate Thresh': 0.4,
        }),
      );
      expect(g.type, TrackEffectType.hpGate);
      // The derived tables' on-screen checks: 4 Hz and -72 dB.
      expect(value(g, 0), closeTo(3.98, 0.01));
      expect(value(g, 1), closeTo(-72, 1e-6));
      expect(fxEntryControls(g).keys, ['highpass', 'gate_threshold']);
      // The hidden release (7.4 ms to fall 20 dB) and the detector off.
      expect(g.params[2], closeTo(0.25, 1e-12));
      expect(value(g, 2), closeTo(7.4008, 1e-4));
      expect(g.params[3], 0);
    });

    test('a Vocal gate saved with other release and detector rows loads '
        'with the hidden ones', () {
      for (final family in ['Vocal Rack', 'Vocal Tuner Rack']) {
        final built = fxModuleEntry(
          _module('High-pass gate'),
          preset(family, const {
            'HP/Gate': 1,
            'Highpass': 0.2,
            'Gate Thresh': 0.4,
          }),
        );
        // Saved when the release row's default was 0, with a detector set.
        final saved = built.copyWith(
          params: [built.params[0], built.params[1], 0, 0.3],
        );
        final loaded =
            decodeTrackEffects(encodeTrackEffects([saved])).single
                as BuiltInEffect;
        expect(loaded.params[2], closeTo(0.25, 1e-12), reason: family);
        expect(loaded.params[3], 0, reason: family);
        expect(loaded.params.take(2), built.params.take(2), reason: family);
      }
    });

    test('every factory preset builds its Looper X modules in full', () {
      final dir = Directory('../fx_catalogue/assets/presets');
      var built = 0;
      for (final family in dir.listSync().whereType<Directory>()) {
        final name = family.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
        for (final file in family.listSync().whereType<File>()) {
          final parsed = FxPreset.tryParse(name, file.readAsStringSync());
          expect(parsed, isNotNull, reason: file.path);
          final p = parsed!;
          for (final module in fxPresetModules(p)) {
            if (!const [
              'Compressor',
              'Transient',
              'High-pass gate',
              'Doubler',
              'Chorus',
              'Wah',
              'Overdrive',
              'Distortion',
              'Vinyl',
              'Degrade',
              'Low-pass filter',
              'Spring reverb',
              'Modulation',
            ].contains(module.name)) {
              continue;
            }
            final e = fxModuleEntry(module, p);
            final build = fxEntryBuild(e);
            expect(build, isNotNull, reason: '${p.name} ${module.name}');
            // Every key the preset gives the module, but its power key, has
            // a parameter.
            final placed = build!.params.whereType<String>().toSet();
            for (final key in e.source.keys) {
              if (module.poweredBy(key)) {
                continue;
              }
              expect(placed, contains(key), reason: '${p.name} $key');
            }
            built++;
          }
        }
      }
      // Dynamics (part 5): 36 Ed's, 12 Drum (compressor and transient), 11
      // Dub, 19 Studio, 17 Vocal and 25 Vocal Tuner (compressor and gate).
      // Modulation (part 6): the doubler in 11 Dub, 19 Studio, 17 Vocal and
      // 25 Vocal Tuner; the chorus and the wah in 36 Ed's; the wah in 14
      // Guitar. Drives (part 7): the overdrive in 36 Ed's, 14 Guitar and 15
      // Lo-Fi (its Distort, #1737); the Studio Dist in 19 Studio (on the
      // Amp's STUDIO voicing, SEG-120). Lo-fi (part 7): the vinyl, the
      // degrade and the low-pass filter in 15 Lo-Fi, the filter in 10
      // Rhythmic. Reverbs (part 8): the spring in 14 Guitar. The Mod (part
      // 13) in 14 Guitar and 19 Studio.
      expect(
        built,
        (36 + 24 + 11 + 19 + 34 + 50) +
            (11 + 19 + 17 + 25 + 72 + 14) +
            (36 + 14 + 15 + 19) +
            (45 + 10) +
            14 +
            (14 + 19),
      );
    });
  });

  group('the modulation variants', () {
    FxPreset preset(String family, Map<String, double> params) =>
        FxPreset(family: family, name: 'p', id: 'p', type: 0, params: params);

    test("the Dub Rack's doubler shows mix and separation, the others the "
        'mix alone, at the 50 ms separation', () {
      final dub = fxModuleEntry(
        _module('Doubler'),
        preset('Dub Rack', const {
          'Doubler': 1,
          'Doubler Mix': 0.7,
          'Doubler Sep': 0.3,
        }),
      );
      expect(dub.type, TrackEffectType.doubler);
      expect(dub.params.take(2), [0.7, 0.3]);
      expect(fxEntryBuild(dub)!.exposed, [0, 1]);
      for (final family in ['Studio Rack', 'Vocal Rack', 'Vocal Tuner Rack']) {
        final e = fxModuleEntry(
          _module('Doubler'),
          preset(family, const {'Doubler': 1, 'Doubler Mix': 0.4}),
        );
        expect(fxEntryBuild(e)!.exposed, [0], reason: family);
        expect(e.params.take(2), [0.4, 0.49], reason: family);
      }
    });

    test("the Guitar Rack's Mod copies its four controls, its modes the "
        "kind's first three", () {
      // Rhythm Wet+Dirty as shipped: PHASER (0.5, the middle of three),
      // Rate 36.5 %, Depth 93.4 %, Mix 69.8 %.
      final e = fxModuleEntry(
        _module('Modulation'),
        preset('Guitar Rack', const {
          'Mod': 1,
          'Mod Rate': 0.365,
          'Mod Depth': 0.934,
          'Mod Mix': 0.698,
          'Mod Mode': 0.5,
        }),
      );
      expect(e.type, TrackEffectType.mod);
      expect(e.params.take(3), [
        closeTo(0.365, 1e-9),
        closeTo(0.934, 1e-9),
        closeTo(0.698, 1e-9),
      ]);
      // The PHASER: the kind's second of four.
      expect(e.params[3], closeTo(1 / 3, 1e-9));
      final build = fxEntryBuild(e)!;
      expect(build.exposed, [0, 1, 2, 3]);
      expect(fxEntryControls(e).keys, ['rate', 'depth', 'mix', 'mod_mode']);
      final mode = fxEntryParam(e, 3);
      expect(mode.steps, 3);
      expect(fxEntryShownSetting(e, 3), closeTo(0.5, 1e-9));
      // Its FLANGER is the kind's third.
      expect(fxEntryKindSetting(e, 3, 1), closeTo(2 / 3, 1e-9));
    });

    test("the Studio Rack's Mod shows rate, depth and Chorus or Tremolo, "
        'its chorus at half mix', () {
      // Studio Tremolo as shipped: Tremolo, Rate 82.7 %, Depth 100 %.
      final e = fxModuleEntry(
        _module('Modulation'),
        preset('Studio Rack', const {
          'Mod': 1,
          'Mod Rate': 0.827,
          'Mod Depth': 1,
          'Mod Mode': 1,
        }),
      );
      expect(e.type, TrackEffectType.mod);
      expect(e.params.take(3), [closeTo(0.827, 1e-9), 1, 0.5]);
      // Tremolo: the kind's last.
      expect(e.params[3], 1);
      final build = fxEntryBuild(e)!;
      expect(build.exposed, [0, 1, 3]);
      expect(fxEntryParam(e, 3).steps, 2);
      expect(fxEntryKindSetting(e, 3, 0), 0);
      final chorus = fxModuleEntry(
        _module('Modulation'),
        preset('Studio Rack', const {
          'Mod': 1,
          'Mod Rate': 0.272,
          'Mod Depth': 0.511,
          'Mod Mode': 0,
        }),
      );
      expect(chorus.params[3], 0);
    });

    test("Ed's chorus and both racks' wah copy every control", () {
      final chorus = fxModuleEntry(
        _module('Chorus'),
        preset("Ed's Rack", const {
          'Chor': 1,
          'Chor Rate': 0.45,
          'Chor Depth': 0.21,
          'Chor Mix': 0.5,
        }),
      );
      expect(chorus.type, TrackEffectType.chorus);
      expect(chorus.params.take(3), [0.45, 0.21, 0.5]);
      expect(fxEntryControls(chorus).keys, ['rate', 'depth', 'mix']);
      for (final family in ["Ed's Rack", 'Guitar Rack']) {
        final wah = fxModuleEntry(
          _module('Wah'),
          preset(family, const {'Wah': 0, 'Wah Pedal': 0.619}),
        );
        expect(wah.type, TrackEffectType.wah, reason: family);
        expect(wah.params.first, 0.619);
        expect(wah.enabled, isFalse);
        expect(fxEntryControls(wah).keys, ['pedal']);
      }
    });
  });

  group('the drive variants', () {
    FxPreset preset(String family, Map<String, double> params) =>
        FxPreset(family: family, name: 'p', id: 'p', type: 0, params: params);

    test("Ed's and the Guitar Rack's overdrive copy drive and tone", () {
      for (final family in ["Ed's Rack", 'Guitar Rack']) {
        final e = fxModuleEntry(
          _module('Overdrive'),
          preset(family, const {'OvDrive': 1, 'OD Drive': 0.3, 'OD Tone': 0.6}),
        );
        expect(e.type, TrackEffectType.overdrive, reason: family);
        expect(e.params.take(2), [0.3, 0.6]);
      }
    });

    test("the Lo-Fi Rack's Distort is the Overdrive at +4.08 dB, showing "
        "drive and tone; the Studio Rack's Dist the Amp's STUDIO voicing on "
        'the D.I., its drive as it is', () {
      final lofi = fxModuleEntry(
        _module('Distortion'),
        preset('Lo-Fi Rack', const {
          'Distort': 1,
          'Dist Drive': 0.2,
          'Dist Tone': 0.7,
        }),
      );
      expect(lofi.type, TrackEffectType.overdrive);
      expect(lofi.module, 'Distortion');
      expect(lofi.enabled, isTrue);
      expect(fxEntryBuild(lofi)!.exposed, [0, 1]);
      expect(lofi.params.take(2), [0.2, 0.7]);
      // A gain of 1.6 (#1737, s19lofi).
      expect(
        math.pow(
          10,
          TrackEffectType.overdrive.params[2].valueAt(lofi.params[2]) / 20,
        ),
        closeTo(1.6, 1e-6),
      );
      final studio = fxModuleEntry(
        _module('Distortion'),
        preset('Studio Rack', const {'Dist Drive': 0.5}),
      );
      expect(studio.type, TrackEffectType.ampCab);
      expect(studio.module, 'Distortion');
      expect(fxEntryBuild(studio)!.exposed, [0]);
      // The Looper X's Studio Rack runs its amp on Dist Drive as it is
      // (SEG-120): Bass, Treble and Modern 50 %, the D.I., STUDIO.
      expect(studio.params[0], 0.5);
      expect(studio.params.sublist(1, 6), [0.5, 0.5, 0.5, 0.0, 1.0]);
      final top = fxModuleEntry(
        _module('Distortion'),
        preset('Studio Rack', const {'Dist Drive': 0.9}),
      );
      expect(top.params[0], closeTo(0.9, 1e-9));
    });

    test("the Guitar and Ed's racks' OvDrive keeps the level at 0 dB", () {
      for (final family in const ["Ed's Rack", 'Guitar Rack']) {
        final od = fxModuleEntry(
          _module('Overdrive'),
          preset(family, const {'OD Drive': 0.5, 'OD Tone': 0.5}),
        );
        expect(od.params[2], 0, reason: family);
      }
    });
  });

  group('the lo-fi variants', () {
    FxPreset preset(String family, Map<String, double> params) =>
        FxPreset(family: family, name: 'p', id: 'p', type: 0, params: params);

    test("the Lo-Fi Rack's vinyl and degrade copy every control", () {
      final vinyl = fxModuleEntry(
        _module('Vinyl'),
        preset('Lo-Fi Rack', const {
          'Vinyl': 1,
          'Vinyl Drive': 0.2,
          'Vinyl Freq': 0.5,
          'Vinyl Noise': 0.25,
          'Vinyl Noise-Tone': 0.9,
        }),
      );
      expect(vinyl.type, TrackEffectType.vinyl);
      expect(vinyl.params.take(4), [0.2, 0.5, 0.25, 0.9]);
      final degrade = fxModuleEntry(
        _module('Degrade'),
        preset('Lo-Fi Rack', const {
          'Degrade': 1,
          'Degrade Freq': 0.45,
          'Degrade Filter': 0.6,
          'Degrade Mix': 0.7,
        }),
      );
      expect(degrade.type, TrackEffectType.degrade);
      expect(degrade.params.take(3), [0.45, 0.6, 0.7]);
    });

    test("the low-pass filter: both racks' are full, the Rhythmic Rack's "
        'with its LFO', () {
      final lofi = fxModuleEntry(
        _module('Low-pass filter'),
        preset('Lo-Fi Rack', const {
          'LPF': 1,
          'LPF Cutoff': 0.7,
          'LPF Reso': 0.57,
        }),
      );
      expect(lofi.type, TrackEffectType.lpf);
      final rhythmic = fxModuleEntry(
        _module('Low-pass filter'),
        preset('Rhythmic Rack', const {
          'LPF': 1,
          'LPF Cutoff': 0.6,
          'LPF Reso': 0.3,
          'LPF LFO Depth': 0.8,
          'LPF LFO Rate': 0.6,
        }),
      );
      expect(rhythmic.params.take(4), [0.6, 0.3, 0.8, 0.6]);
      // Position 9 of 16: 4, a quarter note.
      expect(rhythmic.type.params[3].positionOf(0.6), 9);
      // Its rate by note, then the choice and the rate by time.
      expect(fxEntryBuild(rhythmic)!.exposed, [0, 1, 2, 3, 4, 5]);
      // The Lo-Fi Rack's has no LFO: its depth stays at 0 and it shows two.
      expect(lofi.params[2], 0);
      expect(fxEntryBuild(lofi)!.exposed, [0, 1]);
    });
  });

  group('the pitch shift variant', () {
    BuiltInEffect entry(String family, double shift, double mix) =>
        fxModuleEntry(
          _module('Pitch shift'),
          FxPreset(
            family: family,
            name: 'p',
            id: 'p',
            type: 0,
            params: {'Pitch': 1, 'Pitch Shift': shift, 'Pitch Mix': mix},
          ),
        );

    test("the Studio Rack's is the whole Studio pitch shift", () {
      // The Bass Amp preset: 0.7917 is +7 semitones on the rack's -12..+12,
      // which is the kind's own range.
      final e = entry('Studio Rack', 0.791666686534882, 0.402);
      expect(e.type, TrackEffectType.studioPitch);
      expect(e.params.take(2), [0.791666686534882, 0.402]);
      expect(e.type.params[0].valueAt(e.params[0]), closeTo(7, 1e-4));
      expect(fxEntryControls(e).params, [0, 1]);
      expect(fxEntryParam(e, 0), e.type.params[0]);
    });

    test("the Vocal Rack's is the whole Vocal pitch shift", () {
      final e = entry('Vocal Rack', 0.791666686534882, 0.402);
      expect(e.type, TrackEffectType.vocalPitch);
      expect(e.params.take(2), [0.791666686534882, 0.402]);
      expect(e.type.params[0].valueAt(e.params[0]), closeTo(7, 1e-4));
      expect(fxEntryControls(e).params, [0, 1]);
      expect(fxEntryParam(e, 0), e.type.params[0]);
    });

    test('a preset without the shift starts at unison', () {
      for (final family in ['Studio Rack', 'Vocal Rack']) {
        final e = fxModuleEntry(
          _module('Pitch shift'),
          FxPreset(
            family: family,
            name: 'p',
            id: 'p',
            type: 0,
            params: const {'Pitch': 1, 'Pitch Mix': 1},
          ),
        );
        expect(
          e.type.params[0].valueAt(e.params[0]),
          closeTo(0, 1e-9),
          reason: family,
        );
      }
    });
  });

  group('the reverb variants', () {
    test("the Dub Rack's reverbs copy decay and volume", () {
      const preset = FxPreset(
        family: 'Dub Rack',
        name: 'p',
        id: 'p',
        type: 0,
        params: {
          'Dub-Verb': 1,
          'Dub-Verb Dec': 0.8,
          'Dub-Verb Vol': 0.35,
          'Amb-Verb': 1,
          'Amb-Verb Dec': 0.3,
          'Amb-verb Vol': 0.5,
          'Amb-Dub Mix': 0.404,
        },
      );
      final dub = fxModuleEntry(_module('Dub reverb'), preset);
      expect(dub.type, TrackEffectType.dubVerb);
      expect(dub.params.take(2), [0.8, 0.35]);
      // The Looper X's display at Dec 0.8: (0.8 + 0.45) / 0.2 = 6.25 s.
      expect(dub.type.params[0].valueAt(0.8), closeTo(6.25, 1e-9));
      expect(dub.type.params[0].settingFor(6.25), closeTo(0.8, 1e-9));
      final amb = fxModuleEntry(_module('Ambience'), preset);
      expect(amb.type, TrackEffectType.ambVerb);
      // The Amb-Dub Mix rides the Amb-Verb, which mixes the rack's paths.
      expect(amb.params.take(3), [0.3, 0.5, 0.404]);
    });

    test("the Dub Rack's paths: Amb-Verb on one, the rest of the Dub "
        'pedals on the other, every other module on none', () {
      final preset = FxPreset.tryParse(
        'Dub Rack',
        File('../fx_catalogue/assets/presets/Dub Rack/Dub FX 1.fxpreset')
            .readAsStringSync(),
      )!;
      const rack = FxRack(id: 'r', name: 'Dub FX 1');
      final entries = [
        for (final e in fxRackEntries(preset)) e.copyWith(rack: rack),
      ];
      expect(
        {
          for (final (i, p) in fxEntryPaths(entries).indexed)
            entries[i].module: p,
        },
        {
          'Doubler': FxModulePath.dub,
          'Dub delay': FxModulePath.dub,
          'Dub reverb': FxModulePath.dub,
          'Ambience': FxModulePath.amb,
          'Compressor': null,
          'Parametric EQ': null,
        },
      );
      // Outside a rack an entry runs on no path, and so does a Dub path
      // module in a rack without the Amb-Verb that mixes the paths.
      final verb = fxRackEntries(preset)
          .firstWhere((e) => e.module == 'Dub reverb');
      expect(fxEntryPaths([verb]), [null]);
      expect(
        fxEntryPaths([
          for (final e in entries)
            if (e.module != 'Ambience') e,
        ]),
        everyElement(isNull),
      );
      // A Dub Rack beside a rack holding a stray Dub module: only the Dub
      // Rack has paths.
      final stray = [
        for (final e in entries)
          if (e.module == 'Doubler')
            e.copyWith(
              rack: const FxRack(id: 'other', name: 'Other'),
            ),
      ];
      expect(fxEntryPaths([...entries, ...stray]), [
        FxModulePath.dub,
        FxModulePath.dub,
        FxModulePath.dub,
        FxModulePath.amb,
        null,
        null,
        null,
      ]);
      // Every other family's modules run on none, the Studio, Vocal and Vocal
      // Tuner doublers included (their presets carry no Doubler Sep).
      final dir = Directory('../fx_catalogue/assets/presets');
      for (final family in dir.listSync().whereType<Directory>()) {
        final name = family.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
        if (name == 'Dub Rack') continue;
        for (final file in family.listSync().whereType<File>()) {
          final p = FxPreset.tryParse(name, file.readAsStringSync())!;
          expect(
            fxEntryPaths([
              for (final e in fxRackEntries(p)) e.copyWith(rack: rack),
            ]),
            everyElement(isNull),
            reason: file.path,
          );
        }
      }
      // And the engine model carries it for the performance render.
      final engine = trackEffectsToEngine(entries);
      expect(
        [for (final e in engine) e.toJson()['rackPath']],
        ['dub', 'dub', 'dub', 'amb', null, null],
      );
    });

    test('the Guitar Amp copies drive, tone, Modern and the cabinet', () {
      // Lead Crunch as shipped: drive 22.7 %, Bass 60 %, Treble 50 %,
      // Modern 66.7 %, the 4x12" (7 of 0..11).
      final e = fxModuleEntry(
        _module('Amp'),
        const FxPreset(
          family: 'Guitar Rack',
          name: 'Lead Crunch',
          id: 'l',
          type: 0,
          params: {
            'Amp': 1,
            'Amp Drive': 0.227,
            'Amp Bass': 0.6,
            'Amp Treble': 0.5,
            'Amp Modern': 0.667,
            'Cab': 7 / 11,
          },
        ),
      );
      expect(e.type, TrackEffectType.ampCab);
      expect(e.params.take(5), [
        closeTo(0.227, 1e-9),
        closeTo(0.6, 1e-9),
        0.5,
        closeTo(0.667, 1e-9),
        closeTo(7 / 11, 1e-9),
      ]);
      final build = fxEntryBuild(e)!;
      expect(build.exposed, [0, 1, 2, 3, 4]);
      expect(fxEntryControls(e).keys, [
        'drive',
        'bass',
        'treble',
        'modern',
        'cabinet',
      ]);
    });

    test("Ed's Octaver copies both octaves, high mode and the mix", () {
      // Bass Octave Layer as shipped: high mode off, Octave 2 at 60 %.
      final e = fxModuleEntry(
        _module('Octaver'),
        const FxPreset(
          family: "Ed's Rack",
          name: 'Bass Octave Layer',
          id: 'b',
          type: 0,
          params: {
            'Oct': 1,
            'Oct High Mode': 0,
            'Octave 1 Vol': 1,
            'Octave 2 Vol': 0.6,
            'Octave Mix': 1,
          },
        ),
      );
      expect(e.type, TrackEffectType.dualOctaver);
      expect(e.params.take(4), [0.0, 1.0, 1.0, closeTo(0.6, 1e-9)]);
      final build = fxEntryBuild(e)!;
      expect(build.exposed, [0, 1, 2, 3]);
      expect(fxEntryControls(e).keys, [
        'oct_high_mode',
        'octave_1_vol',
        'mix',
        'octave_2_vol',
      ]);
    });

    test('builds the whole Smart Tune on its kind', () {
      // Vocal Tuner Rack / Retune Slow Wet, trimmed: A minor, Speed 63 ms.
      final e = fxModuleEntry(
        _module('Smart tune'),
        const FxPreset(
          family: 'Vocal Tuner Rack',
          name: 'Retune Slow Wet',
          id: 'p',
          type: 7,
          params: {
            'Smart Tune': 1,
            'Speed': 0.6,
            'Tracking': 0.25,
            'Scale Root': 9 / 11,
            'Scale Type': 1 / 13,
            'Audio Type': 0.5,
            'Reference': 0.5,
          },
        ),
      );
      expect(e.type, TrackEffectType.smartTune);
      expect(e.enabled, isTrue);
      expect(e.params.take(4), [
        closeTo(0.6, 1e-9),
        closeTo(9 / 11, 1e-9),
        closeTo(1 / 13, 1e-9),
        closeTo(0.5, 1e-9),
      ]);
      expect(fxEntryControls(e).keys, [
        'speed',
        'scale_root',
        'scale_type',
        'reference',
        'tracking',
        'audio_type',
      ]);
      expect(
        e.type.params[2].positionOf(e.params[2]),
        1, // Minor
      );
      expect(e.type.params[4].positionOf(e.params[4]), 1); // Default
      expect(e.type.params[5].positionOf(e.params[5]), 2); // Mid
    });

    group('the Harmonizer', () {
      BuiltInEffect harmonizer(Map<String, double> params) => fxModuleEntry(
        _module('Harmonizer'),
        FxPreset(
          family: 'Vocal Tuner Rack',
          name: 'p',
          id: 'p',
          type: 7,
          params: {'Harmonize': 1, ...params},
        ),
      );
      int position(BuiltInEffect e, String key) {
        final i = e.type.params.indexWhere((p) => p.key == key);
        return e.type.params[i].positionOf(e.params[i]);
      }

      test('builds on its kind, with every control', () {
        final e = harmonizer(const {
          'Mode': 1,
          'Key': 3 / 11,
          'Scale': 1 / 8,
          'Auto Source': 1,
        });
        expect(e.type, TrackEffectType.harmonizer);
        expect(e.enabled, isTrue);
        expect(position(e, 'harm_mode'), 1);
        expect(position(e, 'harm_key'), 3); // C, from A
        expect(position(e, 'harm_scale'), 1); // minor
        final build = fxEntryBuild(e)!;
        expect(position(e, 'harm_source'), 4); // MIDI
        expect(build.exposed, hasLength(e.type.params.length));
      });

      test("a voice's stored pitch is a position in its own mode's list", () {
        // Scale Harm Lo's 9 of 13, and an Auto preset's 1 of 6.
        final scale = harmonizer(const {'Mode': 1, 'Voice 1 Pitch': 9 / 13});
        expect(position(scale, 'voice_1_interval'), 9);
        final auto = harmonizer(const {'Mode': 0, 'Voice 2 Pitch': 1 / 6});
        expect(position(auto, 'voice_2_chord_interval'), 1);
      });

      test('21 factory presets switch it on, each at its stored values', () {
        final directory = Directory(
          '../fx_catalogue/assets/presets/Vocal Tuner Rack',
        );
        final presets = [
          for (final f in directory.listSync().whereType<File>())
            if (f.path.endsWith('.fxpreset'))
              FxPreset.tryParse('Vocal Tuner Rack', f.readAsStringSync())!,
        ];
        expect(presets, hasLength(25));
        var on = 0;
        var auto = 0;
        var midi = 0;
        for (final preset in presets) {
          final e = fxModuleEntry(_module('Harmonizer'), preset);
          if (!e.enabled) continue;
          on++;
          if (position(e, 'harm_mode') == 0) {
            auto++;
            // Chords come from input 1 or from MIDI.
            expect(position(e, 'harm_source'), anyOf(0, 4));
            if (position(e, 'harm_source') == 4) midi++;
          }
          final build = fxEntryBuild(e)!;
          for (var i = 0; i < build.params.length; i++) {
            expect(
              e.params[i],
              closeTo(preset.params[build.params[i]]!, 1e-9),
              reason: '${preset.name}: ${build.params[i]}',
            );
          }
          // Each voice's pitch is a whole position in its mode's list.
          final last = preset.params['Mode']! >= 0.5 ? 13 : 6;
          for (final key in ['Voice 1 Pitch', 'Voice 2 Pitch']) {
            final at = preset.params[key]! * last;
            expect(at, closeTo(at.roundToDouble(), 1e-4), reason: preset.name);
          }
        }
        expect((on, auto, midi), (21, 12, 7));
      });
    });

    group('the Room reverb', () {
      BuiltInEffect verb(String family, Map<String, double> params) =>
          fxModuleEntry(
            _module('Reverb'),
            FxPreset(
              family: family,
              name: 'p',
              id: 'p',
              type: 0,
              params: {'Reverb': 1, ...params},
            ),
          );
      int room(BuiltInEffect e) => e.type.params[2].positionOf(e.params[2]);

      test(
        "reads a mode rack's stored mode as the kind's first four rooms",
        () {
          for (var k = 0; k < 4; k++) {
            final e = verb('Studio Rack', {'Rev Mode': k / 3});
            expect(room(e), k);
            // Studio and Rhythmic hide Bright and play the 75 % they read.
            expect(e.params[3], closeTo(0.75, 1e-9));
          }
          expect(room(verb('Vocal Rack', {'Rev Mode': 2 / 3})), 2);
        },
      );

      test("plays HALL on Ed's whatever its stored mode", () {
        final e = verb("Ed's Rack", {'Rev Mode': 1, 'Rev Bright': 0.8});
        expect(room(e), 0);
        expect(fxEntryControls(e).keys, ['length', 'mix', 'bright']);
        expect(e.source['Rev Mode'], 1);
        expect(e.params[3], closeTo(0.8, 1e-9));
      });

      test("reads the Drum Rack's 15 ER rooms", () {
        // A preset stores one of the Looper X's 15 positions (k / 14); the
        // kind's ER rooms are its rooms 4 to 18.
        for (var k = 0; k < 15; k++) {
          final e = verb('Drum Rack', {
            'Rev Length': 0.16,
            'Rev Mix': 0.3,
            'Rev ER': k / 14,
            'Rev Lo/Hi': 0.5,
            'Rev Tail/ER': 0.3,
            'Rev Density': 1,
          });
          expect(room(e), 4 + k, reason: 'position $k');
          expect(fxEntryShownSetting(e, 2), closeTo(k / 14, 1e-9));
        }
      });

      test('names the room control Mode on the mode racks, ER on the Drum', () {
        final drum = {
          'Rev Length': 0.16,
          'Rev Mix': 0.3,
          'Rev ER': 0.5,
          'Rev Lo/Hi': 0.5,
          'Rev Tail/ER': 0.3,
          'Rev Density': 1.0,
        };
        for (final (family, params, keys) in [
          (
            'Studio Rack',
            {'Rev Length': 0.4, 'Rev Mix': 0.1, 'Rev Mode': 0.0},
            ['length', 'mix', 'room_mode'],
          ),
          (
            'Vocal Rack',
            {
              'Rev Length': 0.4,
              'Rev Mix': 0.1,
              'Rev Mode': 0.0,
              'Rev Bright': 0.8,
            },
            ['length', 'mix', 'room_mode', 'bright'],
          ),
          (
            'Drum Rack',
            drum,
            ['length', 'mix', 'er_room', 'lo_hi', 'tail_er', 'density'],
          ),
        ]) {
          expect(
            fxEntryControls(verb(family, params)).keys,
            keys,
            reason: family,
          );
        }
      });

      test('a Drum preset without its ER room plays LARGE STUDIO', () {
        expect(room(verb('Drum Rack', {'Rev Length': 0.16})), 4 + 7);
      });

      test("tells Ed's reverb from the Vocal Rack's by its rack", () {
        // Their keys are the same; the rack each was built in decides.
        final keys = {
          'Rev Length': 0.4,
          'Rev Mix': 0.1,
          'Rev Mode': 0.0,
          'Rev Bright': 0.8,
        };
        for (final (family, exposed) in [
          ("Ed's Rack", [0, 1, 3]),
          ('Vocal Rack', [0, 1, 2, 3]),
        ]) {
          final e = verb(family, keys).copyWith(
            rack: FxRack(id: 'r', name: 'r', art: kFxFamilySlugs[family]),
          );
          expect(fxEntryBuild(e)?.exposed, exposed, reason: family);
        }
      });
    });

    test("the Rhythmic Rack's Slicer copies pattern, step and mix", () {
      final e = fxModuleEntry(
        _module('Slicer'),
        const FxPreset(
          family: 'Rhythmic Rack',
          name: 'Reverse',
          id: 'r',
          type: 0,
          params: {
            'Slicer': 1,
            'Slic Patt': 0.8421052694320679,
            'Slic Step Len': 0.5,
            'Slic Mix': 1,
          },
        ),
      );

      expect(e.type, TrackEffectType.slicer);
      expect(e.enabled, isTrue);
      expect(e.params[1], 0.5);
      expect(e.params[2], 1);
      // The Looper X's position 16 of 20: <<<<, the factory Reverse.
      expect(e.type.params[0].positionOf(e.params[0]), 16);
    });

    test("the Rhythmic Rack's Slicer reads each of the 20 patterns", () {
      int position(double stored) {
        final e = fxModuleEntry(
          _module('Slicer'),
          FxPreset(
            family: 'Rhythmic Rack',
            name: 'p',
            id: 'p',
            type: 0,
            params: {'Slicer': 1, 'Slic Patt': stored},
          ),
        );
        return e.type.params[0].positionOf(e.params[0]);
      }

      for (var k = 0; k < 20; k++) {
        expect(position(k / 19), k);
      }
    });

    test("the Rhythmic Rack's Pumper copies rate and depth", () {
      final e = fxModuleEntry(
        _module('Pumper'),
        const FxPreset(
          family: 'Rhythmic Rack',
          name: 'p',
          id: 'p',
          type: 0,
          params: {'Pumper': 1, 'Pumper Rate': 0.7, 'Pumper Depth': 0.35},
        ),
      );
      expect(e.type, TrackEffectType.pumper);
      expect(e.params.take(2), [0.7, 0.35]);
      // Position 7 of 11: 1/16.
      expect(e.type.params[0].positionOf(0.7), 7);
    });

    test("the Guitar Rack's Whammy copies pedal and range", () {
      final e = fxModuleEntry(
        _module('Whammy'),
        const FxPreset(
          family: 'Guitar Rack',
          name: 'p',
          id: 'p',
          type: 0,
          params: {'Whammy': 1, 'Whammy Pedal': 0.5, 'Whammy Range': 1},
        ),
      );
      expect(e.type, TrackEffectType.whammy);
      expect(e.enabled, isTrue);
      expect(e.params.take(2), [0.5, 1.0]);
    });

    test("the Guitar Rack's spring copies time and mix", () {
      final e = fxModuleEntry(
        _module('Spring reverb'),
        const FxPreset(
          family: 'Guitar Rack',
          name: 'p',
          id: 'p',
          type: 0,
          params: {'Spring': 1, 'Spring Time': 0.30103, 'Spring Mix': 0.289},
        ),
      );
      expect(e.type, TrackEffectType.spring);
      expect(e.params.take(2), [0.30103, 0.289]);
      // The derived tables' on-screen check: 0.30103 is 2.00 s.
      expect(e.type.params[0].valueAt(e.params[0]), closeTo(2.0, 1e-4));
    });
  });

  group("the Guitar Rack's gate (#1644, segno's)", () {
    FxPreset guitar(String name) => FxPreset.tryParse(
      'Guitar Rack',
      File('../fx_catalogue/assets/presets/Guitar Rack/$name.fxpreset')
          .readAsStringSync(),
    )!;
    test('opens every Guitar Rack preset, on in the drive presets and off '
        'in the rest, timed for a guitar', () {
      // Every preset the catalogue ships, read from its files.
      final names = [
        for (final f in Directory(
          '../fx_catalogue/assets/presets/Guitar Rack',
        ).listSync())
          f.uri.pathSegments.last.replaceAll('.fxpreset', ''),
      ];
      expect(names, hasLength(14));
      expect(kFxGuitarGateOn.every(names.contains), isTrue);
      for (final name in names) {
        final entries = fxRackEntries(guitar(name));
        final gate = entries.first;
        expect(entries, hasLength(8), reason: name);
        expect(gate.module, 'High-pass gate', reason: name);
        expect(gate.type, TrackEffectType.hpGate, reason: name);
        expect(gate.variant, 'Guitar Rack', reason: name);
        expect(gate.enabled, kFxGuitarGateOn.contains(name), reason: name);
        final p = gate.type.params;
        expect(p[0].isOffAt(gate.params[0]), isTrue, reason: name);
        expect(p[1].valueAt(gate.params[1]), closeTo(-70.5, 1e-6));
        expect(p[2].valueAt(gate.params[2]), closeTo(276, 1e-3));
        expect(p[3].valueAt(gate.params[3]), closeTo(10, 1e-4));
      }
    });

    test('leaves the source preset and its other pedals as they were', () {
      final source = guitar('Full Drive Power');
      expect(source.params.containsKey('HP/Gate'), isFalse);
      expect(fxPresetModules(source).map((m) => m.name), [
        'Whammy',
        'Overdrive',
        'Wah',
        'Amp',
        'Modulation',
        'Spring reverb',
        'Delay',
      ]);
      final built = fxRackEntries(source);
      final pedals = [
        for (final module in fxPresetModules(source))
          fxModuleEntry(module, source),
      ];
      expect(built.skip(1).take(6), pedals.take(6));
      // The rack level still rides the last entry.
      expect(built.last.channels.level, fxRackLevelGainAt(0.45));
    });

    test("keeps the Vocal Rack's gate the Looper X's: its release at the "
        "Looper X's and the detector off", () {
      final vocal = FxPreset.tryParse(
        'Vocal Rack',
        File(
          '../fx_catalogue/assets/presets/Vocal Rack/Compression Only.fxpreset',
        ).readAsStringSync(),
      )!;
      final gate = fxRackEntries(vocal)
          .firstWhere((e) => e.module == 'High-pass gate');
      expect(gate.variant, 'Vocal Rack');
      expect(gate.params.sublist(2, 4), [0.25, 0.0]);
    });

    test('a gate saved before entries stored their variant, whose keys tie '
        'the Vocal and Guitar gates, takes neither and keeps its rows; in '
        "its rack it takes the rack's", () {
      final legacy = BuiltInEffect(
        type: TrackEffectType.hpGate,
        module: 'High-pass gate',
        source: const {'HP/Gate': 1, 'Highpass': 0.2, 'Gate Thresh': 0.4},
      );
      expect(legacy.variant, isNull);
      final decoded =
          decodeTrackEffects(encodeTrackEffects([legacy])).single
              as BuiltInEffect;
      expect(decoded.variant, isNull);
      expect(decoded.params, legacy.params);
      final inGuitar = legacy.copyWith(
        rack: FxRack(id: 'r', name: 'G', art: kFxFamilySlugs['Guitar Rack']),
      );
      expect(fxLegacyEntryVariant(inGuitar), 'Guitar Rack');
    });

    test(
      'a compressor saved before entries stored their variant, whose keys '
      'tie the Dub and the Studio, Vocal and Vocal Tuner ones, keeps its '
      "own rows: no variant's fixed ratio or attack is written over them",
      () {
        final legacy = BuiltInEffect(
          type: TrackEffectType.compressor,
          module: 'Compressor',
          source: const {'Comp': 1, 'Comp Thresh': 0.6, 'Comp Make-Up': 0.3},
        );
        final params = [...legacy.params]
          ..[1] = 0.3
          ..[2] = 0.4;
        final entry = legacy.copyWith(params: params);
        expect(fxLegacyEntryVariant(entry), isNull);
        final decoded =
            decodeTrackEffects(encodeTrackEffects([entry])).single
                as BuiltInEffect;
        expect(decoded.variant, isNull);
        expect(decoded.params, params);
        // In a Vocal rack it is the Vocal compressor, with its fixed rows.
        final inVocal = entry.copyWith(
          rack: FxRack(id: 'r', name: 'V', art: kFxFamilySlugs['Vocal Rack']),
        );
        expect(fxLegacyEntryVariant(inVocal), 'Vocal Rack');
        final vocal =
            decodeTrackEffects(encodeTrackEffects([inVocal])).single
                as BuiltInEffect;
        expect(vocal.variant, 'Vocal Rack');
        expect(vocal.params[1], isNot(params[1]));
        // A Drum compressor's extra key picks the Drum one.
        expect(
          fxLegacyEntryVariant(
            entry.copyWith(source: {...entry.source, 'Comp Attack': 0.2}),
          ),
          'Drum Rack',
        );
        // Variants that share one build are no tie: the Studio, Vocal and
        // Vocal Tuner doublers.
        expect(
          fxLegacyEntryVariant(
            BuiltInEffect(
              type: TrackEffectType.doubler,
              module: 'Doubler',
              source: const {'Doubler': 1, 'Doubler Mix': 0.5},
            ),
          ),
          'Studio Rack',
        );
      },
    );

    test('a Guitar Rack saved before the gate decodes and builds as it was '
        'saved, with no gate', () {
      final source = guitar('Lead Crunch');
      const rack = FxRack(id: 'r', name: 'Lead Crunch');
      final saved = [
        for (final module in fxPresetModules(source))
          fxModuleEntry(module, source).copyWith(rack: rack),
      ];
      final decoded = decodeTrackEffects(encodeTrackEffects(saved));
      expect(decoded, saved);
      expect(
        decoded.whereType<BuiltInEffect>().map((e) => e.module),
        isNot(contains('High-pass gate')),
      );
      for (final e in decoded.whereType<BuiltInEffect>()) {
        expect(fxEntryBuild(e), isNotNull, reason: e.module);
      }
    });
  });

  group('a saved rack', () {
    // A chain saved before a variant's fixed rows changed value or range:
    // every fixed row at a stale setting no control reaches.
    String savedChain(String module, String family) {
      final build = kFxModuleVariants[module]![family]!;
      final type = build.type;
      final params = List<double>.of(type.defaultParams);
      for (final row in build.fixed.keys) {
        params[row] = 0.123;
      }
      return encodeTrackEffects([
        BuiltInEffect(
          type: type,
          params: params,
          module: module,
          variant: family,
        ),
      ]);
    }

    test("decodes with every variant's fixed rows at their values", () {
      for (final MapEntry(key: module, value: variants)
          in kFxModuleVariants.entries) {
        for (final MapEntry(key: family, value: build) in variants.entries) {
          if (build.fixed.isEmpty) continue;
          final entry =
              decodeTrackEffects(savedChain(module, family)).single
                  as BuiltInEffect;
          for (final MapEntry(key: row, :value) in build.fixed.entries) {
            expect(
              entry.params[row],
              closeTo(build.type.params[row].settingFor(value), 1e-6),
              reason: '$family $module row $row',
            );
          }
        }
      }
    });

    test("the Dub Rack's EQ no longer sounds a hidden bell gain", () {
      final entry =
          decodeTrackEffects(savedChain('Parametric EQ', 'Dub Rack')).single
              as BuiltInEffect;
      // Row 4, the low-mid bell's gain, is held at 0 dB.
      expect(
        TrackEffectType.eq.params[4].valueAt(entry.params[4]),
        closeTo(0, 1e-6),
      );
    });

    test('a pattern or room saved on the shorter list keeps its sound', () {
      int decoded(TrackEffectType type, int row, double saved, {int? choices}) {
        final params = List<double>.of(type.defaultParams)..[row] = saved;
        final entry =
            decodeTrackEffects(
                  jsonEncode([
                    {
                      'type': type.code,
                      'params': params.sublist(0, type.params.length),
                      'choices': ?choices,
                    },
                  ]),
                ).single
                as BuiltInEffect;
        return type.params[row].positionOf(entry.params[row]);
      }

      for (var k = 0; k <= 16; k++) {
        expect(decoded(TrackEffectType.slicer, 0, k / 16), k);
      }
      for (var k = 0; k <= 15; k++) {
        expect(decoded(TrackEffectType.roomVerb, 2, k / 15), k);
      }
      // One saved on today's lists is read on them.
      expect(decoded(TrackEffectType.slicer, 0, 1, choices: 20), 19);
      expect(decoded(TrackEffectType.roomVerb, 2, 1, choices: 19), 18);
      for (final (type, row, steps) in [
        (TrackEffectType.slicer, 0, 20),
        (TrackEffectType.roomVerb, 2, 19),
      ]) {
        for (var k = 0; k < steps; k++) {
          final entry = BuiltInEffect(
            type: type,
            params: List<double>.of(type.defaultParams)
              ..[row] = k / (steps - 1),
          );
          expect(decodeTrackEffects(encodeTrackEffects([entry])).single, entry);
        }
      }
    });

    test('an effect outside a rack lists only what is heard', () {
      final entry = BuiltInEffect(type: TrackEffectType.eq);
      final keys = fxEntryControls(entry).keys;
      expect(entry.type.params.map((p) => p.key), contains('dub_mid_freq'));
      expect(keys, isNot(contains('dub_mid_freq')));
      expect(keys, hasLength(entry.type.params.length - 1));
    });

    test('a saved rack that already holds its fixed rows decodes as saved', () {
      final entry = fxModuleEntry(
        _module('Compressor'),
        const FxPreset(
          family: 'Drum Rack',
          name: 'Ballad',
          id: 'drum-ballad',
          type: 0,
          params: {},
        ),
      );
      final decoded =
          decodeTrackEffects(encodeTrackEffects([entry])).single
              as BuiltInEffect;
      expect(decoded.params, entry.params);
    });
  });

  group('fxNoteTimes', () {
    final delay = fxNoteTimes(TrackEffectType.modeDelay).single;
    final voices = fxNoteTimes(TrackEffectType.harmonizer);

    BuiltInEffect at(TrackEffectType type, FxNoteTime time, int position) {
      final fx = BuiltInEffect(type: type);
      return fx.copyWith(
        params: [...fx.params]
          ..[time.note] = position / (type.params[time.note].steps - 1),
      );
    }

    double msOf(
      TrackEffectType type,
      FxNoteTime time,
      int position, {
      double bpm = 120,
      int tsNum = 4,
      int tsDen = 4,
    }) => type.params[time.time].valueAt(
      time.settingOfNote(
        at(type, time, position),
        bpm: bpm,
        tsNum: tsNum,
        tsDen: tsDen,
      ),
    );

    double delayMs(int position, {double bpm = 120, int tsDen = 4}) => msOf(
      TrackEffectType.modeDelay,
      delay,
      position,
      bpm: bpm,
      tsDen: tsDen,
    );

    test('each is a note list, a choice of two and a time', () {
      for (final type in TrackEffectType.values) {
        for (final time in fxNoteTimes(type)) {
          final params = type.params;
          expect(time.quarters, hasLength(params[time.note].steps));
          expect(params[time.choice].steps, 2);
          expect(params[time.choice].defaultValue, 0);
          expect(params[time.time].unit, anyOf(FxParamUnit.ms, FxParamUnit.hz));
          // The time starts at the default note's length at 120 BPM.
          final fx = BuiltInEffect(type: type);
          expect(
            time.settingOfNote(fx, bpm: 0, tsNum: 4, tsDen: 4),
            closeTo(params[time.time].defaultValue, 1e-5),
            reason: '${type.name} ${time.note}',
          );
          expect(time.onTime(fx), isFalse);
        }
      }
      expect(voices, hasLength(2));
    });

    test('a note lasts as long as it does at the tempo', () {
      expect(delayMs(9), closeTo(500, .01)); // 1/4
      expect(delayMs(9, bpm: 0), closeTo(500, .01)); // no tempo: 120
      expect(delayMs(9, bpm: 90), closeTo(666.667, .01));
      // 120 eighths a minute: a quarter lasts two of them.
      expect(delayMs(6, tsDen: 8), closeTo(500, .01));
    });

    test('a delay note over a second halves until it fits, as it plays', () {
      expect(delayMs(12), closeTo(1000, .01)); // 2/4
      expect(delayMs(14), closeTo(750, .01)); // 3/4: 1500
      expect(delayMs(19), closeTo(1000, .01)); // 8/4: 4000
      expect(delayMs(12, bpm: 100), closeTo(600, .01)); // 1200
      // 7/8 at 104.9998 is 1000.002 ms, 48000 whole frames.
      expect(delayMs(15, bpm: 104.9998 * 2), closeTo(1000, .01));
    });

    test("a voice's note is cut to whole ms and stops at the longest", () {
      double voice(int position, {double bpm = 120}) =>
          msOf(TrackEffectType.harmonizer, voices.last, position, bpm: bpm);
      expect(voice(0), 0); // Off
      expect(voice(13), closeTo(250, 1e-6)); // 1/8
      expect(voice(14), closeTo(333, 1e-6)); // 1/4T: 333.33
      expect(voice(15, bpm: 133), closeTo(338, 1e-6)); // 338.35
      expect(voice(22, bpm: 60), closeTo(2000, 1e-6)); // 4/4: 4000
    });

    test("a rate's note is how many of it a second holds", () {
      double sweeps(int position, {double bpm = 120}) => msOf(
        TrackEffectType.lpf,
        fxNoteTimes(TrackEffectType.lpf).single,
        position,
        bpm: bpm,
      );
      expect(sweeps(9), closeTo(2, 1e-4)); // 1/4
      expect(sweeps(0), closeTo(.25, 1e-4)); // 8/4
      expect(sweeps(15, bpm: 300), closeTo(20, 1e-4)); // 1/16
      expect(sweeps(0, bpm: 20), closeTo(.05, 1e-4)); // .0417, the slowest
    });

    test("the Pumper's Bar is the signature's", () {
      double ducks(int position, {int tsNum = 4, int tsDen = 4}) => msOf(
        TrackEffectType.pumper,
        fxNoteTimes(TrackEffectType.pumper).single,
        position,
        tsNum: tsNum,
        tsDen: tsDen,
      );
      expect(ducks(0), closeTo(.5, 1e-4));
      expect(ducks(0, tsNum: 3), closeTo(1 / 1.5, 1e-4));
      // Six eighths at 120 eighths a minute last three seconds.
      expect(ducks(0, tsNum: 6, tsDen: 8), closeTo(1 / 3, 1e-4));
      expect(ducks(3), closeTo(2, 1e-4)); // 1/4
    });

    test("the Slicer's step is a letter of its pattern", () {
      double step(int position, {double bpm = 120}) => msOf(
        TrackEffectType.slicer,
        fxNoteTimes(TrackEffectType.slicer).single,
        position,
        bpm: bpm,
      );
      expect(step(4), closeTo(125, .01)); // 1/16
      expect(step(1), closeTo(666.667, .01)); // 1/4T, as it plays
      expect(step(0, bpm: 40), closeTo(990, .01)); // 1500, the longest
    });

    test("the Lo-Fi Rack's filter shows no rate, so no time", () {
      final module = _module('Low-pass filter');
      FxPreset preset(String family) => FxPreset(
        family: family,
        name: 'p',
        id: 'p',
        type: 0,
        params: const {'LPF Cutoff': 0.5, 'LPF Reso': 0.5},
      );
      List<int> shown(String family) =>
          fxEntryControls(fxModuleEntry(module, preset(family))).params;
      expect(shown('Lo-Fi Rack'), [0, 1]);
      expect(shown('Rhythmic Rack'), [0, 1, 2, 3, 4, 5]);
    });

    test('a rack shows the choice and the time after the note', () {
      final module = kFxModules.firstWhere((m) => m.name == 'Delay');
      final entry = fxModuleEntry(
        module,
        const FxPreset(
          family: 'Drum Rack',
          name: 'p',
          id: 'p',
          type: 0,
          params: {
            'Del Time': 0.5,
            'Del Feedback': 0.5,
            'Del Mix': 0.5,
            'Del Freq': 0.5,
          },
        ),
      );
      final controls = fxEntryControls(entry);
      expect(controls.params, [0, 9, 10, 1, 2, 4]);
      expect(controls.keys.take(3), [
        'delay_time',
        'delay_time_mode',
        'delay_ms',
      ]);
      expect(delay.onTime(entry), isFalse);
    });

    test('an entry saved before there was a time reads as its note', () {
      final fx = BuiltInEffect(type: TrackEffectType.modeDelay);
      final old = encodeTrackEffects([fx]);
      final row = (jsonDecode(old) as List<Object?>).single! as Map;
      row['params'] = (row['params'] as List).take(9).toList();
      final back = decodeTrackEffects(jsonEncode([row])).single;
      expect(delay.onTime(back as BuiltInEffect), isFalse);
      expect(back.params, fx.params);
    });
  });

  group('one pedal of the catalogue', () {
    test('comes on, on the side asked for', () {
      final entry = fxLoneModule('Reverb', placement: FxPlacement.pre)!;
      expect(entry.enabled, isTrue);
      expect(entry.placement, FxPlacement.pre);
      expect(entry.module, 'Reverb');
    });

    test('takes the settings of a ready-made sound', () {
      final plain = fxLoneModule('Reverb', placement: FxPlacement.post)!;
      final set = fxLoneModule(
        'Reverb',
        placement: FxPlacement.post,
        preset: _preset({'Reverb': 0, 'Rev Mix': 0.91}),
      )!;
      expect(set.enabled, isTrue);
      expect(set.params, isNot(plain.params));
    });

    test('is nothing when the catalogue has no such pedal', () {
      expect(fxLoneModule('Kazoo', placement: FxPlacement.post), isNull);
    });

    test('left out of a sound goes back to its place in it', () {
      final preset = _preset({'Compressor': 1, 'Reverb': 1, 'Delay': 0});
      BuiltInEffect pedal(String name) =>
          fxLoneModule(name, placement: FxPlacement.post)!;
      final chain = [pedal('Compressor'), pedal('Delay')];
      expect(fxSpareModules(preset, chain), ['Reverb']);
      expect(fxSparePlace(preset, chain, 'Reverb'), 1);
      expect(fxSparePlace(preset, [pedal('Compressor')], 'Delay'), 1);
    });
  });

  group('fxEntryResets', () {
    test('a pedal just added has nothing to reset', () {
      for (final module in kFxModules) {
        final entry = fxLoneModule(module.name, placement: FxPlacement.post)!;
        expect(fxEntryResets(entry), isEmpty, reason: module.name);
      }
    });

    test('every control goes back, whichever mode the pedal is in', () {
      for (final module in kFxModules) {
        final comes = fxLoneModule(module.name, placement: FxPlacement.post)!;
        final controls = fxEntryControls(comes).params;
        for (final to in [0.0, 1.0]) {
          final turned = comes.copyWith(
            params: [
              for (final (i, p) in comes.params.indexed)
                if (controls.contains(i)) to else p,
            ],
          );
          final reset = fxEntryWithSettings(turned, fxEntryResets(turned));
          for (final i in controls) {
            expect(
              reset.params[i],
              moreOrLessEquals(comes.params[i], epsilon: 0.0005),
              reason: '${module.name} $i from $to',
            );
          }
        }
      }
    });
  });
}
