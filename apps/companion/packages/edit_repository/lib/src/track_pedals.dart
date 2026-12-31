import 'package:equatable/equatable.dart';

/// The pedals of one chain of a track, in order, by the name of the chain:
/// `loop:0:0` for what a lane of it recorded, `track:0` for the whole track.
typedef PedalChains = Map<String, List<EditPedal>>;

/// The pedals that a player put on a track in place of those it was recorded
/// with.
class TrackPedals extends Equatable {
  /// Creates [TrackPedals].
  const new({required this.chains, this.sound, this.before = const []});

  /// The pedals of every chain of the track.
  final PedalChains chains;

  /// What the track sounds like through [chains], or null until the console has
  /// said it.
  final RemadeSound? sound;

  /// What the track sounded like before, the last one first. Each place of it
  /// sounds as the first of these that is here, for as long as [sound] is not.
  /// Where none is, it sounds as it was played.
  final List<RemadeSound> before;

  /// What the track sounded like up to now, for pedals that come after these.
  List<RemadeSound> get sounded => [?sound, ...before];

  /// Whether these are the pedals in [chains].
  bool areIn(PedalChains chains) =>
      TrackPedals(chains: this.chains) == TrackPedals(chains: chains);

  @override
  List<Object?> get props => [chains, sound, before];
}

/// A pedal of a changed track. What it does not say is as the take has it.
class EditPedal extends Equatable {
  /// Creates an [EditPedal].
  const new(this.slot, {this.look, this.on, this.values = const {}});

  /// Its id in the chain.
  final String slot;

  /// How a pedal that was added looks, which says what it is. Null for one of
  /// the take.
  final String? look;

  /// Whether it is on for the whole track, or null when the player left its
  /// switch alone.
  final bool? on;

  /// Where the controls stand that the player set, 0 to 1, by their index.
  final Map<int, double> values;

  @override
  List<Object?> get props => [slot, look, on, values];
}

/// The names of what a track sounds like through other pedals. The console
/// makes both, and the same pedals have the same names.
class RemadeSound extends Equatable {
  /// Creates a [RemadeSound].
  const new({required this.played, required this.unmuted});

  /// The track as it was played.
  final String played;

  /// The same without its mutes, for squares that are brought in.
  final String unmuted;

  @override
  List<Object?> get props => [played, unmuted];
}
