import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:segno/logging/log_sink.dart';

part 'fx_catalogue_state.dart';

/// The factory catalogue the Effects surfaces offer: read on the first
/// [load], then kept by the repository for the process.
class FxCatalogueCubit extends Cubit<FxCatalogueState> {
  /// Creates an [FxCatalogueCubit] over [_repository], logging a catalogue
  /// that fails to load to [_log].
  new({required this._repository, required this._log})
    : super(const FxCatalogueState());

  final FxCatalogueRepository _repository;
  final LogSink _log;

  /// Reads the catalogue, unless it is read or being read. A read that
  /// failed is tried again, and the repository answers it the same way.
  void load() {
    if (state.status
        case FxCatalogueStatus.loading || FxCatalogueStatus.loaded) {
      return;
    }
    emit(const FxCatalogueState(status: FxCatalogueStatus.loading));
    unawaited(_load());
  }

  Future<void> _load() async {
    final FxCatalogue catalogue;
    try {
      catalogue = await _repository.catalogue();
    } on Object catch (error, stack) {
      _log.error('fx catalogue: load failed', error: error, stack: stack);
      if (!isClosed) {
        emit(const FxCatalogueState(status: FxCatalogueStatus.failed));
      }
      return;
    }
    if (!isClosed) {
      emit(
        FxCatalogueState(
          status: FxCatalogueStatus.loaded,
          catalogue: catalogue,
        ),
      );
    }
  }
}
