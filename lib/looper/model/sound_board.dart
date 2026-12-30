import 'package:equatable/equatable.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/model/sound_rig.dart';

/// The two things that play but have no effects: Levels has their level, and
/// they have no board.
enum SoundPlayer {
  /// The song file.
  backing,

  /// The metronome.
  click;

  /// What it is called.
  String label(AppLocalizations l10n) => switch (this) {
    backing => l10n.soundBacking,
    click => l10n.soundClick,
  };
}

/// What has a level on the Sound page: a board, or a player.
sealed class SoundSpot extends Equatable {
  const new();
}

/// A board of the Sound page: an input, a track, an output, or everything the
/// tracks play together.
final class ChainSpot extends SoundSpot {
  /// Creates a [ChainSpot] on [destination], a track's own chain for a track.
  const new(this.destination);

  /// Whose board it is.
  final FxDestination destination;

  @override
  List<Object?> get props => [destination];
}

/// The backing or the click, which only Levels shows.
final class PlayerSpot extends SoundSpot {
  /// Creates a [PlayerSpot].
  const new(this.player);

  /// Which one.
  final SoundPlayer player;

  @override
  List<Object?> get props => [player];
}

/// Every board, in the bottom row's three groups: what comes in, the tracks,
/// and what they play through.
List<List<ChainSpot>> soundSpots(SoundRig rig) => [
  [
    for (final source in [...rig.inputs, ...rig.instruments])
      ChainSpot(FxDestination.liveInput(source.input)),
  ],
  [
    for (final channel in rig.channels)
      ChainSpot(FxDestination.recordedTrack(channel)),
  ],
  [
    const ChainSpot(FxDestination.allTracks()),
    for (var bus = 0; bus < rig.buses; bus++)
      ChainSpot(FxDestination.output(bus)),
  ],
];

/// One input of a track with a recording, whose effects stand before the
/// track's own.
typedef BoardInput = ({int input, FxDestination destination});

/// The inputs [track]'s recording is made of, or none while it is empty.
///
/// A lane that neither holds sound nor records is left out.
List<BoardInput> boardInputs(Track? track) => track == null || !track.hasContent
    ? const []
    : [
        for (final (:lane, :input) in fxTrackInputs(track))
          if (track.lanes[lane].hasContent)
            (
              input: input,
              destination: FxDestination.recordedTrack(
                track.channel,
                part: FxTrackPart.part(lane),
              ),
            ),
      ];

/// Whether the echoes of a track's pedals ring out after Stop.
enum BoardTrails {
  /// They all do.
  on,

  /// None does.
  off,

  /// Some do: an input's pedals came with a take, beside the track's own.
  mixed;

  /// What [pedals] are set to, or null with none.
  static BoardTrails? of(Iterable<TrackEffect> pedals) =>
      switch ({for (final fx in pedals) fx.placement}.toList()) {
        [] => null,
        [FxPlacement.post] => on,
        [FxPlacement.pre] => off,
        _ => mixed,
      };
}

/// One stretch of pedals on one cable. [chains] are the chains it runs
/// through, in order: a track with one input runs through that input's
/// effects and then its own.
class BoardRun extends Equatable {
  /// Creates a [BoardRun].
  const new(this.chains, {this.input});

  /// The chains, in order.
  final List<FxDestination> chains;

  /// The input whose pedals these are, or null when they are on everything.
  final int? input;

  @override
  List<Object?> get props => [chains, input];
}

/// The runs of the board for [spot]: one, or one for each of a track's
/// [inputs] and then the one they share.
List<BoardRun> boardRuns(ChainSpot spot, List<BoardInput> inputs) => [
  if (inputs.length < 2)
    BoardRun([for (final each in inputs) each.destination, spot.destination])
  else ...[
    for (final each in inputs) BoardRun([each.destination], input: each.input),
    BoardRun([spot.destination]),
  ],
];

/// Where in a run something goes: a chain and the place in it.
typedef BoardSlot = ({FxDestination destination, int at});

/// The chain and the place in it of place [at] in a run whose entries are in
/// the chains [owners], one for each entry. An entry of the chain [from] stays
/// in it when it is beside another of its own.
BoardSlot boardSlot(
  BoardRun run,
  List<FxDestination> owners,
  int at, {
  FxDestination? from,
}) {
  final before = at > 0 ? owners[at - 1] : null;
  final after = at < owners.length ? owners[at] : null;
  final home =
      from != null &&
          run.chains.contains(from) &&
          (before == from || after == from || owners.isEmpty)
      ? from
      : after ?? run.chains.last;
  return (
    destination: home,
    at: owners.take(at).where((owner) => owner == home).length,
  );
}

/// What a chain is called: the ready-made or saved sound it came from and
/// whether it was changed since. Null name with pedals is the player's own.
class SoundName extends Equatable {
  const new _({this.name, this.changed = false, this.preset, this.saved});

  /// Names [chain] out of the ready-made sounds of [catalogue] and [mine].
  factory of(
    List<TrackEffect> chain,
    FxCatalogue catalogue,
    List<FxUserPreset> mine,
  ) {
    final rack = fxSoleRack(chain);
    if (rack == null) return const SoundName._();
    for (final saved in mine) {
      if (saved.name == rack.name) {
        return SoundName._(
          name: rack.name,
          saved: saved,
          changed: _differs(chain, saved.entries),
        );
      }
    }
    // A pedal added to the sound can be of another one, or of none.
    final ids = {for (final fx in chain) ?fx.presetIdOrNull};
    final from = [
      for (final family in catalogue.families)
        if (family.slug == rack.art)
          for (final preset in family.presets)
            if (preset.id.isNotEmpty && ids.contains(preset.id)) preset,
    ];
    final preset =
        from.where((preset) => preset.name == rack.name).firstOrNull ??
        from.firstOrNull;
    if (preset == null) return SoundName._(name: rack.name);
    final all = fxRackEntries(preset);
    return SoundName._(
      name: rack.name,
      preset: preset,
      // As it is loaded here, or as the older page added it, every pedal in.
      changed:
          _differs(chain, [
            for (final fx in all)
              if (fx.enabled) fx,
          ]) &&
          _differs(chain, all),
    );
  }

  /// The name, or null when the chain is not one sound.
  final String? name;

  /// Whether it is not as it was loaded.
  final bool changed;

  /// The ready-made sound it is, or null.
  final FxPreset? preset;

  /// The saved sound it is, or null.
  final FxUserPreset? saved;

  static bool _differs(List<TrackEffect> a, List<TrackEffect> b) {
    if (a.length != b.length) return true;
    for (final (i, one) in a.indexed) {
      final other = b[i];
      if (one.effectiveEnabled != other.effectiveEnabled ||
          one.module != other.module) {
        return true;
      }
      if (one is BuiltInEffect && other is BuiltInEffect) {
        if (one.type != other.type) return true;
        for (final (n, value) in one.params.indexed) {
          if ((value - other.params[n]).abs() > 0.0005) return true;
        }
      }
    }
    return false;
  }

  @override
  List<Object?> get props => [name, changed, preset, saved];
}

extension on TrackEffect {
  String? get presetIdOrNull => switch (this) {
    BuiltInEffect(:final presetId) => presetId,
    PluginEffect() => null,
  };
}

/// The kinds of pedal the shelf is sorted by.
enum PedalKind {
  /// Louder and rougher.
  drive(['Overdrive', 'Distortion', 'Amp', 'Degrade']),

  /// A room.
  reverb(['Reverb', 'Spring reverb', 'Ambience', 'Dub reverb']),

  /// Echoes.
  delay(['Delay', 'Dub delay', 'Echo']),

  /// What moves by itself.
  movement(['Chorus', 'Modulation', 'Tremolo', 'Pumper', 'Slicer', 'Doubler']),

  /// Higher or lower.
  pitch(['Octaver', 'Pitch shift', 'Harmonizer', 'Smart tune', 'Whammy']),

  /// Brighter or darker.
  tone(['Four-band EQ', 'Parametric EQ', 'Low-pass filter', 'Wah', 'Vinyl']),

  /// Evener, shorter or louder.
  control(['Compressor', 'High-pass gate', 'Transient', 'Volume']);

  new(this.pedals);

  /// Its pedals, by the name of their look.
  final List<String> pedals;
}
