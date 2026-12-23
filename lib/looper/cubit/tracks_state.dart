part of 'tracks_cubit.dart';

/// State for [TracksCubit]: the per-track names.
///
/// The track cursor, active bank, and record/mute mode are control state
/// owned by `ControlOverlayCubit` — one cursor for every surface, so the
/// keyboard, the tiles, and the pedal can never target different tracks.
class TracksState extends Equatable {
  /// Creates a [TracksState].
  const new({required this.names, this.console = const {}});

  /// Tracks per bank.
  static const int tracksPerBank = 4;

  /// The number of banks.
  static const int bankCountMax = 2;

  /// Per-track display names, indexed by channel.
  final List<String> names;

  /// The names this console gave its tracks before sessions carried them, by
  /// channel. A session saved back then opens with these.
  final Map<int, String> console;

  /// The names on the tracks of a session that carries [session], by channel;
  /// null when it was saved before sessions carried names.
  List<String> namesIn(Map<int, String>? session) => [
    for (var channel = 0; channel < names.length; channel++)
      (session ?? console)[channel] ?? storedDefaultTrackName(channel),
  ];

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
  List<Object?> get props => [names, console];
}
