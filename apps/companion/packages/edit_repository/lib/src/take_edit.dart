import 'package:edit_repository/src/edit_source.dart';
import 'package:equatable/equatable.dart';

/// A take laid out as columns, one for each time round the loop, by tracks,
/// and what the player changed in it.
///
/// Every place and length is in the take's own frames, so an edit with no
/// change sounds as the take did, sample for sample.
class TakeEdit extends Equatable {
  /// Creates a [TakeEdit].
  const new({
    required this.source,
    required this.sampleRate,
    required this.tracks,
    required this.columns,
    this.bars = 1,
    this.beats = 4,
    this.beatChecked = false,
  });

  /// The take.
  final EditSource source;

  /// Frames per second.
  final int sampleRate;

  /// Its tracks: the loops, and then what was played live.
  final List<EditTrack> tracks;

  /// Its columns, in the order they sound. A take without a loop has one.
  final List<EditColumn> columns;

  /// How many bars one time round is read as.
  final int bars;

  /// The beats in a bar.
  final int beats;

  /// Whether the player looked at [bars] and [beats].
  final bool beatChecked;

  @override
  List<Object?> get props => [
    source,
    sampleRate,
    tracks,
    columns,
    bars,
    beats,
    beatChecked,
  ];
}

/// A track of a [TakeEdit], and how it is mixed for the whole song.
class EditTrack extends Equatable {
  /// Creates an [EditTrack].
  const new({
    required this.name,
    required this.lanes,
    this.channel,
    this.level = 1,
    this.pan = 0,
    this.late = 0,
    this.muted = false,
    this.alone = false,
  });

  /// Its name.
  final String name;

  /// What it is recorded in. They sound together.
  final List<EditLane> lanes;

  /// The looper track it was, from 0, or null for one that was played live.
  final int? channel;

  /// How loud it is: 1 is as it was recorded.
  final double level;

  /// Its place from -1 (left) to 1 (right). Each lane is beside it by its own
  /// [EditLane.pan].
  final double pan;

  /// How many frames later it sounds than it was played. Less than 0 is
  /// earlier.
  final int late;

  /// Whether it is muted.
  final bool muted;

  /// Whether only it is heard, with the others that are alone.
  final bool alone;

  @override
  List<Object?> get props => [
    name,
    lanes,
    channel,
    level,
    pan,
    late,
    muted,
    alone,
  ];
}

/// One recording of a track: a lane of a looper track, or an input that was
/// played live.
class EditLane extends Equatable {
  /// Creates an [EditLane].
  const new({required this.files, this.dry, this.pan = 0});

  /// Its files in the take's folder, one after the other in time.
  final List<String> files;

  /// Its dry stem in the take's folder, or null without one. It has what the
  /// lane played while it was muted, and is not always on this device.
  final String? dry;

  /// How far it is from its track's place, right of it when more than 0.
  final double pan;

  @override
  List<Object?> get props => [files, dry, pan];
}

/// One time round the loop.
class EditColumn extends Equatable {
  /// Creates an [EditColumn].
  const new({
    required this.part,
    required this.name,
    required this.length,
    required this.cells,
  });

  /// The part of the song it is in. Neighbours of one part are drawn as one.
  final int part;

  /// The name of that part.
  final String name;

  /// How long it is.
  final int length;

  /// What each track plays in it, in the order of [TakeEdit.tracks].
  final List<EditCell> cells;

  @override
  List<Object?> get props => [part, name, length, cells];
}

/// What one track plays in one column.
class EditCell extends Equatable {
  /// Creates an [EditCell].
  const new({
    required this.on,
    required this.from,
    this.gain = 1,
    this.fadeFrom = 1,
    this.fadeTo = 1,
    this.barMap,
    this.dry = false,
  });

  /// Whether it sounds.
  final bool on;

  /// The frame of the track's recording that its column starts with.
  final int from;

  /// How loud it is, on top of the track's level.
  final double gain;

  /// What a fade starts from, 0 to 1.
  final double fadeFrom;

  /// What a fade ends on, 0 to 1.
  final double fadeTo;

  /// Which bar of the cell sounds in each of its bars, from 0, and -1 for
  /// silence. Null while each bar is its own.
  final List<int>? barMap;

  /// Whether it sounds from the dry stems: it was muted when it was played, and
  /// the others have silence there.
  final bool dry;

  @override
  List<Object?> get props => [on, from, gain, fadeFrom, fadeTo, barMap, dry];
}
