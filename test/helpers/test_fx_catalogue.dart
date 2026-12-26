import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';

import 'test_log.dart';

/// A factory catalogue held in memory: [loaded] for the whole catalogue, and
/// [presets] by family and name for the presets read alone. With [failure]
/// set, the whole catalogue fails to load with it.
class TestFxCatalogue implements FxCatalogueRepository {
  /// Creates a [TestFxCatalogue].
  new({
    this.loaded = FxCatalogue.empty,
    this.presetsByName = const {},
    this.failure,
  });

  /// What [catalogue] answers.
  final FxCatalogue loaded;

  /// What [catalogue] throws instead, when set.
  final Error? failure;

  /// The presets [presets] reads, keyed `family/name`.
  final Map<String, FxPreset> presetsByName;

  @override
  Future<FxCatalogue> catalogue() async {
    if (failure case final failure?) throw failure;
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

/// The app's catalogue cubit over an empty catalogue, or one that has failed
/// to load when [failed].
FxCatalogueCubit testFxCatalogueCubit({bool failed = false}) =>
    FxCatalogueCubit(
      repository: TestFxCatalogue(
        failure: failed ? StateError('no assets') : null,
      ),
      log: silentLog,
    )..load();
