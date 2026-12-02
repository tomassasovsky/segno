import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/view/fx/fx_library_additions.dart';

const _rhythm = FxPreset(
  family: "Ed's Rack",
  name: 'Acoustic Rhythm 1',
  id: 'ed53e7b8',
  type: 0,
  params: {'Compressor': 1, 'Comp Ratio': 0.75, 'Reverb': 1, 'Rev Mix': 0.05},
);

const _pulse = FxPreset(
  family: 'Rhythmic Rack',
  name: 'Pulse',
  id: 'r1',
  type: 0,
  params: {'Delay': 1, 'Del Time': 0.5},
);

const _eds = FxFamily(name: "Ed's Rack", slug: 'edsguitar', presets: [_rhythm]);
const _rhythmic = FxFamily(
  name: 'Rhythmic Rack',
  slug: 'rhythmic',
  presets: [_pulse],
);

void main() {
  test('the standalone effects are the seven built-ins', () {
    expect(fxSingleTypes, const [
      TrackEffectType.drive,
      TrackEffectType.filter,
      TrackEffectType.delay,
      TrackEffectType.tremolo,
      TrackEffectType.octaver,
      TrackEffectType.echo,
      TrackEffectType.reverb,
    ]);
    // None, and a sample of the rack kinds, stay out.
    for (final excluded in const [
      TrackEffectType.none,
      TrackEffectType.eq,
      TrackEffectType.compressor,
      TrackEffectType.ampCab,
      TrackEffectType.smartTune,
    ]) {
      expect(fxSingleTypes, isNot(contains(excluded)), reason: '$excluded');
    }
  });

  test('offers each choice under the key its row reads, with the entries '
      'choosing it appends', () {
    final saved = FxUserPreset(
      id: 'u1',
      name: 'Mine',
      entries: [BuiltInEffect(type: TrackEffectType.drive, slotId: 's')],
      isRack: false,
    );
    final additions = fxLibraryAdditions(
      const FxCatalogue(families: [_eds, _rhythmic]),
      [saved],
    );
    expect(additions.keys, {
      'rack:edsguitar:ed53e7b8',
      'rack:rhythmic:r1',
      'single:drive',
      'single:filter',
      'single:delay',
      'single:tremolo',
      'single:octaver',
      'single:echo',
      'single:reverb',
      'saved:u1',
    });
    expect(additions['rack:edsguitar:ed53e7b8'], fxRackEntries(_rhythm));
    expect(additions['rack:rhythmic:r1'], fxRackEntries(_pulse));
    expect(additions['single:drive'], [
      BuiltInEffect(type: TrackEffectType.drive),
    ]);
    expect(additions['single:reverb'], [
      BuiltInEffect(type: TrackEffectType.reverb),
    ]);
    expect(additions['saved:u1'], saved.entries);
  });

  test('keys tell apart a preset id two families share', () {
    const twin = FxFamily(name: 'Other', slug: 'other', presets: [_rhythm]);
    expect(fxRackPresetKey(_eds, _rhythm), 'rack:edsguitar:ed53e7b8');
    expect(fxRackPresetKey(twin, _rhythm), 'rack:other:ed53e7b8');
  });
}
