import 'package:equatable/equatable.dart';
import 'package:take_player_client/src/voice_plan.dart';

/// Plays stretches of audio files on one clock, so that those planned for one
/// moment start on one sample.
///
/// The clock is at zero after [stopAll] and starts with the first voice. That
/// one can be planned for zero: the player gives itself the time it needs. A
/// later one is planned at least 100 ms ahead of [position]. The clock then
/// runs until [stopAll], also when no voice is left, so whoever planned the
/// last one sees it end.
abstract interface class TakePlayer {
  /// Opens the file at [path]. A second call for it gives the same source,
  /// until [close] or until another file is there: that is opened anew, and
  /// the voices of the one before it end.
  ///
  /// The player runs at the rate of the files it has open. One of another rate
  /// closes those before it.
  ///
  /// Throws: a [TakePlayerException] when it cannot be played.
  Future<PlayerSource> load(String path);

  /// Plays [source] as [plan] says. One source can have many voices at once.
  ///
  /// Plan some seconds ahead and not a whole song: there is room for 64
  /// voices, planned ones too, and one file that is played over and over has a
  /// voice for each time.
  ///
  /// A voice that is planned too late starts as soon as it can, as far into its
  /// plan as the clock is by then, so it stays with the others. One of a closed
  /// file is not heard.
  void schedule(PlayerSource source, VoicePlan plan);

  /// Ends what sounds at the moment [at] of the clock and takes back what was
  /// planned from then on. New voices can be planned from [at], so a change
  /// while it plays leaves no gap. It is at least 100 ms ahead of [position].
  ///
  /// The old voices fade in the 20 ms from [at] on. New ones that rise in the
  /// same time fill that, so what did not change stays as loud as it was.
  void endAt(Duration at);

  /// Makes the caller the one that plays: ends every voice, as [stopAll] does,
  /// and tells the caller before it by its [onLost], unless that is the same.
  /// Both would read one clock and end each other's voices otherwise.
  Future<void> claim(void Function() onLost);

  /// Ends every voice, planned ones too, with a short fade. The sources stay
  /// open: the next voice waits for no file.
  Future<void> stopAll();

  /// Ends the voices of [source] and closes its file.
  Future<void> close(PlayerSource source);

  /// What is heard now, on the clock, in every frame of the screen while it
  /// runs.
  Stream<Duration> get position;
}

/// A file that a [TakePlayer] opened.
class PlayerSource extends Equatable {
  /// Creates a [PlayerSource].
  const new({required this.path, required this.length});

  /// Where the file is.
  final String path;

  /// How long it plays.
  final Duration length;

  @override
  List<Object?> get props => [path, length];
}

/// A file could not be opened, or this device plays nothing.
class TakePlayerException implements Exception {
  /// Creates a [TakePlayerException] about the file at [path].
  const new(this.path);

  /// Where the file is.
  final String path;

  @override
  String toString() => 'TakePlayerException: $path';
}
