import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';
import 'package:segno/library/application/eds_setup.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/session/new_loop_template.dart';
import 'package:segno_engine/segno_engine.dart' show MockAudioEngine;

import '../../helpers/helpers.dart';

/// The app's bundle with one of Ed's setup's presets missing from it.
class _WithoutBoomDry extends TestAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    if (key != 'AssetManifest.bin') return await super.load(key);
    final manifest = await AssetManifest.loadFromAssetBundle(TestAssetBundle());
    return const StandardMessageCodec().encodeMessage({
      for (final asset in manifest.listAssets())
        if (!asset.contains('Boom Dry')) asset: <Object>[],
    })!;
  }
}

FxCatalogueRepository _catalogue(AssetBundle bundle) =>
    FxCatalogueRepository(source: AssetBundleFxCatalogueSource(bundle));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group("Ed's setup (#1513)", () {
    test('names tracks 1 to 4 Guitar, Boom, RC20 and Vox, with no '
        'preset on RC20', () {
      expect(edsSetup, const [
        (
          channel: 0,
          name: 'Guitar',
          preset: 'Acoustic Rhythm 1',
          records: [EdsInput.guitar],
        ),
        (
          channel: 1,
          name: 'Boom',
          preset: 'Boom Dry',
          records: [EdsInput.guitar],
        ),
        (
          channel: 2,
          name: 'RC20',
          preset: null,
          records: [EdsInput.guitar, EdsInput.mic],
        ),
        (
          channel: 3,
          name: 'Vox',
          preset: 'Vocal Close',
          records: [EdsInput.mic],
        ),
      ]);
    });

    group('the inputs (SEG-280)', () {
      const first = (input: 0, paired: false);
      const second = (input: 1, paired: false);
      const third = (input: 2, paired: false);
      const pair = (input: 2, paired: true);

      for (final (what, inputs, names, expected)
          in <(String, List<SoundSource>, Map<int, String>, EdsInputs?)>[
            (
              'no names: the guitar first, the mic next',
              [first, second, third],
              {},
              (guitar: first, mic: second),
            ),
            (
              'both named',
              [first, second, third],
              {1: 'Vocal mic', 2: 'Guitar'},
              (guitar: third, mic: second),
            ),
            (
              'a mic named on the first input leaves the guitar the next',
              [first, second],
              {0: 'Voz'},
              (guitar: second, mic: first),
            ),
            (
              'a guitar named on the second input leaves the mic the first',
              [first, second],
              {1: 'Guitarra'},
              (guitar: second, mic: first),
            ),
            (
              'one input is both',
              [first],
              {0: 'Vocal mic'},
              (guitar: first, mic: first),
            ),
            ('no inputs', [], {}, null),
          ]) {
        test('guesses with $what', () {
          expect(guessEdsInputs(inputs, names), expected);
        });
      }

      test('Guitar and Boom record the guitar, Vox the mic and RC20 both', () {
        expect(edsTrackInputs((guitar: first, mic: second)), {
          0: [0],
          1: [0],
          2: [0, 1],
          3: [1],
        });
      });

      test('a stereo pair is recorded on both sides', () {
        expect(edsTrackInputs((guitar: pair, mic: first)), {
          0: [2, 3],
          1: [2, 3],
          2: [2, 3, 0],
          3: [0],
        });
      });

      test('one input for both is recorded once', () {
        expect(edsTrackInputs((guitar: first, mic: first)), {
          for (var c = 0; c < 4; c++) c: [0],
        });
      });
    });

    test(
      'builds one rack per preset from the shipped files, with only the '
      'pedals each turns on, Post and the chain on, and leaves RC20 empty',
      () async {
        final template = await loadEdsSetup(_catalogue(TestAssetBundle()));

        expect(template, isNotNull);
        expect(template!.names, {0: 'Guitar', 1: 'Boom', 2: 'RC20', 3: 'Vox'});
        expect(template.trackChains.keys, [0, 1, 2, 3]);
        final modules = {
          for (final MapEntry(:key, :value) in template.trackChains.entries)
            key: [for (final e in value.entries) (e as BuiltInEffect).module],
        };
        expect(modules, {
          0: ['Compressor', 'Reverb', 'Four-band EQ'],
          1: ['Compressor', 'Four-band EQ'],
          2: <String>[],
          3: ['Compressor', 'Reverb', 'Four-band EQ'],
        });
        for (final (i, track) in edsSetup.indexed) {
          final chain = template.trackChains[i]!;
          expect(chain.chainEnabled, isTrue);
          if (track.preset == null) continue;
          final rack = chain.entries.first.rack!;
          expect(rack.name, track.preset);
          expect(rack.art, 'edsguitar');
          for (final entry in chain.entries) {
            expect(entry.enabled, isTrue);
            expect(entry.placement, FxPlacement.post);
            expect(entry.rack, rack);
            expect(entry.slotId, isNotNull);
          }
        }
      },
    );

    test('the racks fit the 96 kHz effects budget together', () async {
      final template = (await loadEdsSetup(_catalogue(TestAssetBundle())))!;

      final cost = template.trackChains.values.fold(
        0,
        (sum, chain) => sum + fxChainCostNs(chain.entries),
      );

      expect(cost, lessThanOrEqualTo(fxBudgetNs(96000)));
    });

    test('fits a 96 kHz rig through the admission every edit uses, and a '
        'template five times as heavy does not', () async {
      final template = (await loadEdsSetup(_catalogue(TestAssetBundle())))!;
      final engine = MockAudioEngine();
      final looper = LooperRepository(engine: engine)
        ..startEngine(const EngineConfig(sampleRate: 96000));
      addTearDown(looper.dispose);

      expect(newLoopTemplateFits(looper, template), isTrue);
      // Each rack five times over: past the budget on the callback.
      final heavy = NewLoopTemplate(
        trackChains: {
          for (final MapEntry(:key, :value) in template.trackChains.entries)
            key: FxChainEnvelope(
              entries: [for (var i = 0; i < 5; i++) ...value.entries],
            ),
        },
        names: const {},
      );
      expect(
        heavy.trackChains.values.fold(
          0,
          (sum, chain) => sum + fxChainCostNs(chain.entries),
        ),
        greaterThan(fxBudgetNs(96000)),
      );
      expect(newLoopTemplateFits(looper, heavy), isFalse);
    });

    test('a missing preset gives no template', () async {
      expect(await loadEdsSetup(_catalogue(_WithoutBoomDry())), isNull);
    });
  });
}
