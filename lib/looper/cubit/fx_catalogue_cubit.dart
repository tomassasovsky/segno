import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:segno/logging/log_sink.dart';

/// The factory catalogue the Effects surfaces offer: null until [load] has
/// read it, then the catalogue, which the repository keeps for the process.
class FxCatalogueCubit extends Cubit<FxCatalogue?> {
  /// Creates an [FxCatalogueCubit] over [_repository], logging a catalogue
  /// that fails to load to [_log].
  new({required this._repository, required this._log}) : super(null);

  final FxCatalogueRepository _repository;
  final LogSink _log;

  /// Reads the catalogue. The repository reads it once and keeps it, so a
  /// second call answers the same catalogue and emits nothing new. A
  /// catalogue that fails to load leaves the state null, and the Effects
  /// page, which waits for it, does not open.
  void load() => unawaited(_load());

  Future<void> _load() async {
    final FxCatalogue catalogue;
    try {
      catalogue = await _repository.catalogue();
    } on Object catch (error, stack) {
      _log.error('fx catalogue: load failed', error: error, stack: stack);
      return;
    }
    if (!isClosed) emit(catalogue);
  }
}
