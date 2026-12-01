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
  test('the standalone effects are the built-ins, without none or a rack '
      'kind', () {
    expect(fxSingleTypes, isNotEmpty);
    expect(fxSingleTypes, isNot(contains(TrackEffectType.none)));
    expect(fxSingleTypes.where((type) => type.isRackKind), isEmpty);
    expect(fxSingleTypes, [
      for (final type in TrackEffectType.values)
        if (type != TrackEffectType.none && !type.isRackKind) type,
    ]);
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
      fxRackPresetKey(_eds, _rhythm),
      fxRackPresetKey(_rhythmic, _pulse),
      for (final type in fxSingleTypes) fxSingleKey(type),
      fxSavedKey(saved),
    });
    expect(additions[fxRackPresetKey(_eds, _rhythm)], fxRackEntries(_rhythm));
    expect(
      additions[fxRackPresetKey(_rhythmic, _pulse)],
      fxRackEntries(_pulse),
    );
    for (final type in fxSingleTypes) {
      expect(additions[fxSingleKey(type)], [BuiltInEffect(type: type)]);
    }
    expect(additions[fxSavedKey(saved)], saved.entries);
  });

  test('keys tell apart a preset id two families share', () {
    const twin = FxFamily(name: 'Other', slug: 'other', presets: [_rhythm]);
    expect(
      fxRackPresetKey(_eds, _rhythm),
      isNot(fxRackPresetKey(twin, _rhythm)),
    );
  });
}
