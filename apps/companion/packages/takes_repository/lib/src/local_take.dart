import 'package:equatable/equatable.dart';

/// What this device knows of a take: its files, when it has them, and what the
/// player did with it here. The recording itself is never changed.
class LocalTake extends Equatable {
  /// Creates a [LocalTake].
  const new({
    required this.id,
    this.folder,
    this.trim,
    this.balance = const TakeBalance(),
    this.kept = false,
  });

  /// Its id on the console.
  final String id;

  /// Its files, or null when none of them is here whole: a take can have a star
  /// and be only on the console.
  final TakeFolder? folder;

  /// The stretch to play and to send, or null for all of it.
  final TakeStretch? trim;

  /// How loud its tracks and inputs are.
  final TakeBalance balance;

  /// Whether it has the player's star.
  final bool kept;

  @override
  List<Object?> get props => [id, folder, trim, balance, kept];
}

/// The files of a take on this device, and what they say of it.
class TakeFolder extends Equatable {
  /// Creates a [TakeFolder].
  const new({
    required this.path,
    required this.files,
    required this.name,
    required this.at,
    required this.sampleRate,
    required this.frames,
    this.dry = const {},
  });

  /// Where it is.
  final String path;

  /// Which files are in it, whole.
  final TakeFiles files;

  /// The name the take had when it came.
  final String name;

  /// When it was recorded, or null when the console did not know.
  final DateTime? at;

  /// Frames per second.
  final int sampleRate;

  /// How long it is.
  final int frames;

  /// The channels of the tracks whose dry stems are here too, or come again
  /// with every track.
  final Set<int> dry;

  @override
  List<Object?> get props => [path, files, name, at, sampleRate, frames, dry];
}

/// Which files of a take to have.
enum TakeFiles {
  /// What came out of the console: enough to listen and to trim.
  mix,

  /// Every track and every heard input on its own too, to balance and to edit
  /// it.
  everyTrack,
}

/// A stretch of a take, in its own frames.
class TakeStretch extends Equatable {
  /// Creates a [TakeStretch].
  const new({required this.from, required this.to});

  /// The first frame in it.
  final int from;

  /// The first frame after it.
  final int to;

  @override
  List<Object?> get props => [from, to];
}

/// How loud the tracks and the inputs of a take are against each other: 1 is as
/// it was played, and so is one that is not in here.
class TakeBalance extends Equatable {
  /// Creates a [TakeBalance].
  const new({this.tracks = const {}, this.inputs = const {}});

  /// The gain of each looper track, by its channel.
  final Map<int, double> tracks;

  /// The gain of each input, by its id: what was played beside the loops.
  final Map<int, double> inputs;

  /// Whether nothing is to be louder or quieter than it was played.
  bool get isAsPlayed =>
      tracks.values.every((gain) => gain == 1) &&
      inputs.values.every((gain) => gain == 1);

  @override
  List<Object?> get props => [tracks, inputs];
}
