import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';

/// A factory catalogue held in memory: [loaded] for the whole catalogue, and
/// [presets] by family and name for the presets read alone.
class TestFxCatalogue implements FxCatalogueRepository {
  /// Creates a [TestFxCatalogue].
  new({this.loaded = FxCatalogue.empty, this.presetsByName = const {}});

  /// What [catalogue] answers.
  final FxCatalogue loaded;

  /// The presets [presets] reads, keyed `family/name`.
  final Map<String, FxPreset> presetsByName;

  /// How many times the whole catalogue was asked for.
  int reads = 0;

  @override
  Future<FxCatalogue> catalogue() async {
    reads++;
    return loaded;
  }

  @override
  Future<List<FxPreset>?> presets(String family, List<String> names) async {
    final found = <FxPreset>[];
    for (final name in names) {
      final preset = presetsByName['$family/$name'];
      if (preset == null) return null;
      found.add(preset);
    }
    return found;
  }
}
