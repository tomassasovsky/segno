import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';

/// A bundle whose asset manifest cannot be read.
class _NoManifestBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async => throw FormatException(key);
}

/// A bundle whose files cannot be read while [broken].
class _FlakyBundle extends CachingAssetBundle {
  bool broken = true;

  @override
  Future<ByteData> load(String key) async {
    if (broken) throw FlutterError('Unable to load asset: "$key".');
    return ByteData.sublistView(Uint8List.fromList(utf8.encode('text')));
  }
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

  test('a file that could not be read is read again', () async {
    final bundle = _FlakyBundle();
    final source = AssetBundleFxCatalogueSource(bundle);
    await expectLater(source.loadString('a'), throwsFlutterError);
    bundle.broken = false;
    expect(await source.loadString('a'), 'text');
  });
}
