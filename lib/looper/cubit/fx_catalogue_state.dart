part of 'fx_catalogue_cubit.dart';

/// Where reading the factory catalogue stands.
enum FxCatalogueStatus {
  /// Not asked for yet.
  initial,

  /// Being read.
  loading,

  /// Read: [FxCatalogueState.catalogue] holds it.
  loaded,

  /// The read failed.
  failed,
}

/// State for [FxCatalogueCubit]: the [catalogue] once [status] is
/// [FxCatalogueStatus.loaded], null before that and after a failed read.
class FxCatalogueState extends Equatable {
  /// Creates an [FxCatalogueState].
  const new({this.status = FxCatalogueStatus.initial, this.catalogue});

  /// Where reading the catalogue stands.
  final FxCatalogueStatus status;

  /// The catalogue, once read.
  final FxCatalogue? catalogue;

  @override
  List<Object?> get props => [status, catalogue];
}
