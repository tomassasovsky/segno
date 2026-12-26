part of 'mix_cubit.dart';

/// The tracks of the console, by their channel.
class const MixState({
  /// The time that the loops are on. It is asked in each frame, so it is no
  /// value of its own here.
  required final ConsoleClock clock,
  final List<MixTrack> tracks = const [],
}) extends Equatable {
  /// Whether there are tracks, and all of them are empty.
  bool get hasNoLoops =>
      tracks.isNotEmpty &&
      tracks.every((track) => track.status == MixTrackStatus.empty);

  @override
  List<Object?> get props => [clock, tracks];
}

/// One track.
class const MixTrack({
  required final String name,
  required final MixTrackStatus status,

  /// Its linear gain, 0 to 2.
  required final double gain,

  /// From -1, left, to 1, right.
  required final double pan,

  /// Whether nothing of it is heard: the player muted it, or everything was
  /// stopped.
  required final bool isSilent,

  /// The names of the inputs it records.
  final List<String> inputs = const [],

  /// Its pedals.
  final List<LookInfo> looks = const [],

  /// Where its loop is, on the time of [MixState.clock]. Null without one.
  final LoopAnchor? loop,

  /// The loudest points of its loop. Null while there is no picture of it.
  final Uint8List? picture,
}) extends Equatable {
  /// Where the fader is, 0 to 1, as on the console.
  double get travel => mixerTravelFor(gain);

  /// Whether its loop is heard moving.
  bool get isMoving => !isSilent && (loop?.running ?? false);

  /// Whether the player can mute it, or bring it in. A mute would end what it
  /// records.
  bool get canToggle => switch (status) {
    MixTrackStatus.on || MixTrackStatus.muted => true,
    MixTrackStatus.empty || MixTrackStatus.recording => false,
  };

  @override
  List<Object?> get props => [
    name,
    status,
    gain,
    pan,
    isSilent,
    inputs,
    looks,
    loop,
    picture,
  ];
}

/// What a track does.
enum MixTrackStatus {
  /// Nothing is recorded on it.
  empty,

  /// It records, or overdubs.
  recording,

  /// It sounds, or does as soon as the music plays.
  on,

  /// The player muted it.
  muted,
}
