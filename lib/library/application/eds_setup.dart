import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/session/new_loop_template.dart';

/// One track of a built-in loop template: the channel (0-based) it sets up,
/// the name it gives it and the factory preset it puts on it, or null for a
/// track that starts with no effects.
typedef NewLoopTemplateTrack = ({int channel, String name, String? preset});

/// The family Ed's setup takes its sounds from.
const String edsSetupFamily = "Ed's Rack";

/// Ed's setup (#1513): the track roles of a published breakdown of Ed
/// Sheeran's pedal, with an Ed's Rack sound we chose for Guitar, Boom and
/// Vox. The sounds are our inference, not his settings. RC20 takes vocals,
/// guitar or beats, so no one sound suits it and it starts with no effects
/// (SEG-279).
const List<NewLoopTemplateTrack> edsSetup = [
  (channel: 0, name: 'Guitar', preset: 'Acoustic Rhythm 1'),
  (channel: 1, name: 'Boom', preset: 'Boom Dry'),
  (channel: 2, name: 'RC20', preset: null),
  (channel: 3, name: 'Vox', preset: 'Vocal Close'),
];

/// Reads Ed's setup's presets from [catalogue] and builds its template, or
/// returns null when one of them is missing or unreadable.
///
/// Reads those preset files alone rather than the whole catalogue. Each
/// track gets the rack the Effects library adds for its preset, with only
/// the pedals the preset turns on (#1513 Q1), Post, the chain on. A track
/// with no preset gets an empty chain, which replaces the one it carried.
Future<NewLoopTemplate?> loadEdsSetup(FxCatalogueRepository catalogue) async {
  final names = [for (final track in edsSetup) ?track.preset];
  final presets = await catalogue.presets(edsSetupFamily, names);
  if (presets == null) return null;
  final byName = Map.fromIterables(names, presets);
  final chains = <int, FxChainEnvelope>{};
  for (final track in edsSetup) {
    final preset = byName[track.preset];
    if (preset == null) {
      chains[track.channel] = const FxChainEnvelope();
      continue;
    }
    final rack = withFreshSlotIds(
      fxFactoryRack(preset, placement: FxPlacement.post, onlyEnabled: true),
    );
    if (rack.isEmpty) return null;
    chains[track.channel] = FxChainEnvelope(entries: rack);
  }
  return NewLoopTemplate(
    trackChains: chains,
    names: {for (final track in edsSetup) track.channel: track.name},
  );
}
