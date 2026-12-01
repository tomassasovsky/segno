import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';

/// The seven built-ins, which is what a standalone effect can be here
/// (#887: the singles library keeps them only). The Looper X kinds are rack
/// modules and arrive through a rack or "Add an effect to a rack".
final List<TrackEffectType> fxSingleTypes = List.unmodifiable([
  for (final type in TrackEffectType.values)
    if (type != TrackEffectType.none && !type.isRackKind) type,
]);

/// The key the library weighs a factory rack [preset] of [family] under.
String fxRackPresetKey(FxFamily family, FxPreset preset) =>
    'rack:${family.slug}:${preset.id}';

/// The key the library weighs a standalone [type] under.
String fxSingleKey(TrackEffectType type) => 'single:${type.name}';

/// The key the library weighs a saved [preset] under.
String fxSavedKey(FxUserPreset preset) => 'saved:${preset.id}';

/// Every addition the effect library offers, by its key, with the entries
/// choosing it would append: each factory rack preset in [catalogue], each
/// standalone effect, and each of the [saved] sounds. What
/// `FxCubit.weighAdditions` weighs before the library opens.
Map<String, List<TrackEffect>> fxLibraryAdditions(
  FxCatalogue catalogue,
  List<FxUserPreset> saved,
) => {
  for (final family in catalogue.families)
    for (final preset in family.presets)
      fxRackPresetKey(family, preset): fxRackEntries(preset),
  for (final type in fxSingleTypes)
    fxSingleKey(type): [BuiltInEffect(type: type)],
  for (final preset in saved) fxSavedKey(preset): preset.entries,
};
