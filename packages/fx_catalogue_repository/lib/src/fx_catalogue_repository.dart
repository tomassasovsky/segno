import 'package:fx_catalogue/fx_catalogue.dart';

/// The factory catalogue as the app reads it, over the [FxCatalogueSource]
/// the composition root gives it.
class FxCatalogueRepository {
  /// Creates an [FxCatalogueRepository] reading through [_source].
  new({required this._source});

  final FxCatalogueSource _source;
  Future<FxCatalogue>? _catalogue;

  /// The whole catalogue, read on the first call and kept for the life of
  /// the process. A read that fails is kept too: every later call answers
  /// the same error.
  ///
  /// Read lazily, not at startup: it is 6 MB of assets that only the Effects
  /// surfaces want, and a rig that never opens them should not pay for it on
  /// the way to the stage.
  Future<FxCatalogue> catalogue() =>
      _catalogue ??= FxCatalogueLoader(source: _source).load();

  /// The presets [names] of [family], in that order, read alone rather than
  /// with the whole catalogue; null when the source cannot list what it
  /// holds, or one of them is missing or does not parse.
  Future<List<FxPreset>?> presets(String family, List<String> names) async {
    final Set<String> present;
    try {
      present = await _source.listKeys();
    } on Exception {
      return null;
    }
    final presets = <FxPreset>[];
    for (final name in names) {
      final key = FxCatalogueLoader.assetKey(
        'assets/presets/$family/$name.fxpreset',
      );
      // A missing key is checked first: a source may raise an Error for it.
      if (!present.contains(key)) return null;
      final preset = FxPreset.tryParse(family, await _source.loadString(key));
      if (preset == null) return null;
      presets.add(preset);
    }
    return presets;
  }
}
