part of 'tracks_cubit.dart';

/// State for [TracksCubit]: the persisted per-track names.
///
/// The track cursor, active bank, and record/mute mode are control state
/// owned by `ControlOverlayCubit` — one cursor for every surface, so the
/// keyboard, the tiles, and the pedal can never target different tracks.
class TracksState extends Equatable {
  /// Creates a [TracksState].
  const new({required this.names});

  /// Tracks per bank.
  static const int tracksPerBank = 4;

  /// The number of banks.
  static const int bankCountMax = 2;

  /// Per-track display names, indexed by channel.
  final List<String> names;

  /// The display name for [channel], or a fallback.
  String nameOf(int channel) => channel >= 0 && channel < names.length
      ? names[channel]
      : storedDefaultTrackName(channel);

  /// Returns a copy with the given overrides.
  TracksState copyWith({List<String>? names}) =>
      TracksState(names: names ?? this.names);

  @override
  List<Object?> get props => [names];
}
