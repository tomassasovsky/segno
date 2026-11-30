import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';

/// A bundle whose asset manifest cannot be read.
class _NoManifestBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async => throw FormatException(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reads the bundled factory catalogue', () async {
    final catalogue = await FxCatalogueLoader(
      source: AssetBundleFxCatalogueSource(rootBundle),
    ).load();

    expect(catalogue.families.map((family) => family.name), [
      'Drum Rack',
      'Dub Rack',
      "Ed's Rack",
      'Guitar Rack',
      'Lo-Fi Rack',
      'Rhythmic Rack',
      'Studio Rack',
      'Vocal Rack',
      'Vocal Tuner Rack',
    ]);
    expect(catalogue.presets, hasLength(159));
  });

  test('a bundle with no asset manifest loads an empty catalogue', () async {
    final catalogue = await FxCatalogueLoader(
      source: AssetBundleFxCatalogueSource(_NoManifestBundle()),
    ).load();

    expect(catalogue.isEmpty, isTrue);
  });
}
