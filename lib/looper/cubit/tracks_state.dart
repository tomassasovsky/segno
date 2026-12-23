part of 'tracks_cubit.dart';

/// State for [TracksCubit]: the per-track names.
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

  /// The names the player gave, by channel: those that are not the default.
  Map<int, String> get given => {
    for (final (channel, name) in names.indexed)
      if (name != storedDefaultTrackName(channel)) channel: name,
  };

  @override
  List<Object?> get props => [names];
}
