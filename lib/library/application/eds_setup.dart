import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/input_kind.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/session/new_loop_template.dart';

/// What a track of Ed's setup records (SEG-280).
enum EdsInput {
  /// The guitar.
  guitar,

  /// The voice's microphone.
  mic,
}

/// One track of a built-in loop template: the channel (0-based) it sets up,
/// the name it gives it, the factory preset it puts on it, or null for a
/// track that starts with no effects, and what it records.
typedef NewLoopTemplateTrack = ({
  int channel,
  String name,
  String? preset,
  List<EdsInput> records,
});

/// Which inputs are the guitar and the mic.
typedef EdsInputs = ({SoundSource guitar, SoundSource mic});

/// The family Ed's setup takes its sounds from.
const String edsSetupFamily = "Ed's Rack";

/// Ed's setup (#1513): the track roles of a published breakdown of Ed
/// Sheeran's pedal, with an Ed's Rack sound we chose for Guitar, Boom and
/// Vox. The sounds are our inference, not his settings. RC20 takes vocals,
/// guitar or beats, so no one sound suits it and it starts with no effects
/// (SEG-279). What each records follows a published guide to the pedal, not
/// his own routing (SEG-280).
const List<NewLoopTemplateTrack> edsSetup = [
  (
    channel: 0,
    name: 'Guitar',
    preset: 'Acoustic Rhythm 1',
    records: [EdsInput.guitar],
  ),
  (channel: 1, name: 'Boom', preset: 'Boom Dry', records: [EdsInput.guitar]),
  (
    channel: 2,
    name: 'RC20',
    preset: null,
    records: [EdsInput.guitar, EdsInput.mic],
  ),
  (channel: 3, name: 'Vox', preset: 'Vocal Close', records: [EdsInput.mic]),
];

/// The guitar and the mic among [inputs], or null with none: the first input
/// whose name in [names] says so, and for a choice no name settles, the first
/// input the other does not have. A single input is both.
EdsInputs? guessEdsInputs(List<SoundSource> inputs, Map<int, String> names) {
  if (inputs.isEmpty) return null;
  SoundSource? named(InputKind kind) => inputs
      .where((source) => inputKindOf(names[source.input] ?? '') == kind)
      .firstOrNull;
  SoundSource besides(SoundSource? other) =>
      inputs.where((source) => source != other).firstOrNull ?? inputs.first;
  final mic = named(InputKind.mic);
  final guitar = named(InputKind.guitar) ?? besides(mic);
  return (guitar: guitar, mic: mic ?? besides(guitar));
}

/// The inputs each track of Ed's setup records with [chosen], by channel: both
/// sides of a stereo pair, and an input that is both only once.
Map<int, List<int>> edsTrackInputs(EdsInputs chosen) => {
  for (final track in edsSetup)
    track.channel: {
      for (final part in track.records)
        ...switch (part) {
          EdsInput.guitar => sidesOf(chosen.guitar),
          EdsInput.mic => sidesOf(chosen.mic),
        },
    }.toList(),
};

/// The inputs [source] records: both sides of a stereo pair.
List<int> sidesOf(SoundSource source) => [
  source.input,
  if (source.paired) source.input + 1,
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
