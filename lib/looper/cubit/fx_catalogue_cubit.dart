import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';

/// The factory catalogue the Effects surfaces offer: null until [load] has
/// read it, then the catalogue, which the repository keeps for the process.
class FxCatalogueCubit extends Cubit<FxCatalogue?> {
  /// Creates an [FxCatalogueCubit] over [_repository].
  new({required this._repository}) : super(null);

  final FxCatalogueRepository _repository;
  var _loading = false;

  /// Reads the catalogue, once: a second call while it loads, or after,
  /// does nothing.
  void load() {
    if (_loading) return;
    _loading = true;
    unawaited(
      _repository.catalogue().then((catalogue) {
        if (!isClosed) emit(catalogue);
      }),
    );
  }
}
