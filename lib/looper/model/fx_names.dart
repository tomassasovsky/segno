import 'package:looper_repository/looper_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_labels.dart';

/// The display name for chain entry [effect], the one every surface names it
/// by: a rack pedal's catalogue module, localized (the Lo-Fi Rack's
/// Distortion, whatever kind it is built on, #1750, #1752), a single
/// built-in's type label, or a hosted plugin's resolved name (its id, then a
/// generic label, as fallbacks).
///
/// A module the catalogue no longer has keeps the name it was saved with,
/// never its kind's, so two pedals on one kind stay apart. A plugin is always
/// named as itself, so a missing one says what to install.
String fxBlockName(AppLocalizations l10n, TrackEffect effect) =>
    switch (effect) {
      BuiltInEffect(:final module?) => l10n.fxModuleLabel(module) ?? module,
      BuiltInEffect(:final type) => l10n.effectTypeLabel(type),
      PluginEffect(:final name, :final ref) =>
        name.isNotEmpty
            ? name
            : (ref.id.isEmpty ? l10n.signalPluginUnknownName : ref.id),
    };

/// What a group is called: the rack's own name, or the single effect's.
String fxGroupName(AppLocalizations l10n, FxChainGroup group) =>
    group.rack?.name ?? fxBlockName(l10n, group.entries.first);

/// What the parts picker calls lane [lane], recorded from [input]
/// (`FxParts`): the input's name, an instrument's own, or `Part N` for an
/// input with no name.
String fxPartName(
  AppLocalizations l10n, {
  required int lane,
  required int input,
  required Map<int, String> names,
  List<LiveSource> sources = const [],
}) {
  if (input >= kInstrumentSourceBase) {
    return l10n.inputName(names, input, sources: sources);
  }
  final given = names[input] ?? '';
  return given.isNotEmpty ? given : l10n.fxPartNumber(lane + 1);
}
