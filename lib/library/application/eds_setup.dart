import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/session/new_loop_template.dart';

/// One track of a built-in loop template: the channel (0-based) it sets up,
/// the name it gives it and the factory preset it puts on it.
typedef NewLoopTemplateTrack = ({int channel, String name, String preset});

/// The family Ed's setup takes its sounds from.
const String edsSetupFamily = "Ed's Rack";

/// Ed's setup (#1513): the track roles of a published breakdown of Ed
/// Sheeran's pedal, each with an Ed's Rack sound we chose for it. The sounds
/// are our inference, not his settings.
const List<NewLoopTemplateTrack> edsSetup = [
  (channel: 0, name: 'Guitar', preset: 'Acoustic Rhythm 1'),
  (channel: 1, name: 'Boom', preset: 'Boom Dry'),
  (channel: 2, name: 'RC20', preset: 'Bass Octave 1'),
  (channel: 3, name: 'Vox', preset: 'Vocal Close'),
];

/// Reads Ed's setup's presets from [catalogue] and builds its template, or
/// returns null when one of them is missing or unreadable.
///
/// Reads the four preset files alone rather than the whole catalogue. Each
/// track gets the rack the Effects library adds for its preset, with only
/// the pedals the preset turns on (#1513 Q1), Post, the chain on.
Future<NewLoopTemplate?> loadEdsSetup(FxCatalogueRepository catalogue) async {
  final presets = await catalogue.presets(edsSetupFamily, [
    for (final track in edsSetup) track.preset,
  ]);
  if (presets == null) return null;
  final chains = <int, FxChainEnvelope>{};
  for (final (index, track) in edsSetup.indexed) {
    final rack = withFreshSlotIds(
      fxFactoryRack(
        presets[index],
        placement: FxPlacement.post,
        onlyEnabled: true,
      ),
    );
    if (rack.isEmpty) return null;
    chains[track.channel] = FxChainEnvelope(entries: rack);
  }
  return NewLoopTemplate(
    trackChains: chains,
    names: {for (final track in edsSetup) track.channel: track.name},
  );
}
