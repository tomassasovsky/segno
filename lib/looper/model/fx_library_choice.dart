import 'package:equatable/equatable.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';

/// The effect or saved sound selected in the library.
sealed class FxLibraryChoice extends Equatable {
  const new();
}

/// A factory rack preset, instantiated as a run of chain entries.
final class FxRackChoice extends FxLibraryChoice {
  /// Creates an [FxRackChoice].
  const new(this.preset);

  /// The selected factory preset.
  final FxPreset preset;

  @override
  List<Object?> get props => [preset];
}

/// A standalone built-in effect.
final class FxSingleChoice extends FxLibraryChoice {
  /// Creates an [FxSingleChoice].
  const new(this.type);

  /// The selected effect type.
  final TrackEffectType type;

  @override
  List<Object?> get props => [type];
}

/// One pedal of the catalogue on its own, set as [preset] sets it, or as the
/// pedal comes when there is none.
final class FxModuleChoice extends FxLibraryChoice {
  /// Creates an [FxModuleChoice].
  const new(this.module, {this.preset});

  /// The pedal's name in the catalogue.
  final String module;

  /// The ready-made sound its settings are from.
  final FxPreset? preset;

  @override
  List<Object?> get props => [module, preset];
}

/// A player's saved sound.
final class FxSavedChoice extends FxLibraryChoice {
  /// Creates an [FxSavedChoice].
  const new(this.preset);

  /// The saved preset.
  final FxUserPreset preset;

  @override
  List<Object?> get props => [preset];
}
