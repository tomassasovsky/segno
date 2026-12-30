import 'package:flutter/services.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';

/// Reads the factory catalogue through a Flutter [AssetBundle].
///
/// The catalogue stays plain Dart. This is the bundle the app reads: the
/// asset manifest's keys, then each file's text.
class AssetBundleFxCatalogueSource implements FxCatalogueSource {
  /// Creates a source that reads [bundle].
  const new(this.bundle);

  /// The bundle whose manifest and files this source reads.
  final AssetBundle bundle;

  @override
  Future<Set<String>> listKeys() async {
    final manifest = await AssetManifest.loadFromAssetBundle(bundle);
    return manifest.listAssets().toSet();
  }

  /// Read past the bundle's own cache, which keeps a failed read for the life
  /// of the process: a later call must be able to read again.
  @override
  Future<String> loadString(String key) => bundle.loadString(key, cache: false);
}
