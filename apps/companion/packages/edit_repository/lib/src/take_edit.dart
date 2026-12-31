import 'package:edit_repository/src/edit_source.dart';
import 'package:edit_repository/src/track_pedals.dart';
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
    required this.frames,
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

  /// The length of each recording of the take. It is not that of the edit: see
  /// [length].
  final int frames;

  /// Its tracks: the loops, and then what was played live.
  final List<EditTrack> tracks;

  /// Its columns, in the order they sound. A take without a loop has one.
  final List<EditColumn> columns;

  /// How many bars one time round is read as.
  final int bars;

  /// The beats in a bar.
  final int beats;

  /// Whether [bars] and [beats] are known: the console had a tempo, or the
  /// player looked at them.
  final bool beatChecked;

  /// How long it plays.
  int get length => columns.fold(0, (sum, column) => sum + column.length);

  /// The frame at which the column at [column] begins, or the end of the edit
  /// for the first one past the last.
  int startOf(int column) =>
      columns.take(column).fold(0, (sum, column) => sum + column.length);

  /// This edit with other values.
  TakeEdit copyWith({
    List<EditTrack>? tracks,
    List<EditColumn>? columns,
    int? bars,
    int? beats,
    bool? beatChecked,
  }) => TakeEdit(
    source: source,
    sampleRate: sampleRate,
    frames: frames,
    tracks: tracks ?? this.tracks,
    columns: columns ?? this.columns,
    bars: bars ?? this.bars,
    beats: beats ?? this.beats,
    beatChecked: beatChecked ?? this.beatChecked,
  );

  @override
  List<Object?> get props => [
    source,
    sampleRate,
    frames,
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
    this.heard,
    this.channel,
    this.input,
    this.pedals,
    this.level = 1,
    this.pan = 0,
    this.remadePan = 0,
    this.late = 0,
    this.muted = false,
    this.alone = false,
  });

  /// Its name.
  final String name;

  /// What it is recorded in. They sound together.
  final List<EditLane> lanes;

  /// The file with all [lanes] as they were heard, when the track had pedals of
  /// its own: they are in no lane. It has the places of the lanes in it, and is
  /// null for a track without such pedals.
  final String? heard;

  /// The looper track it was, from 0, or null for one that was played live.
  final int? channel;

  /// The input it was, for one that was played live and that the console can
  /// make again with other pedals. Null for any other.
  final int? input;

  /// The pedals that the player put on it, or null for those it was recorded
  /// with.
  final TrackPedals? pedals;

  /// How loud it is: 1 is as it was recorded.
  final double level;

  /// Its place from -1 (left) to 1 (right). Each lane is beside it by its own
  /// [EditLane.pan].
  final double pan;

  /// Where a remade sound of it is beside [pan], as the [EditLane.pan] of a
  /// lane. The places of its lanes are in that sound when they are apart.
  final double remadePan;

  /// How many frames later it sounds than it was played. Less than 0 is
  /// earlier.
  final int late;

  /// Whether it is muted.
  final bool muted;

  /// Whether only it is heard, with the others that are alone.
  final bool alone;

  /// Whether it was played live. A loop comes round again, and this does not.
  bool get isLive => channel == null;

  /// What the console calls it, or null when its pedals cannot be changed.
  String? get place => switch ((channel, input)) {
    (final channel?, _) => 'track:$channel',
    (_, final input?) => 'input:$input',
    _ => null,
  };

  /// What it sounds from, together: [heard], or its lanes without that. For a
  /// cell that is dry it is the [EditLane.dry] of the lanes.
  List<EditLane> get wet => switch (heard) {
    final heard? => [
      EditLane(files: [heard]),
    ],
    null => lanes,
  };

  /// This track with other values.
  EditTrack copyWith({
    double? level,
    double? pan,
    int? late,
    bool? muted,
    bool? alone,
  }) => _with(
    pedals: pedals,
    level: level,
    pan: pan,
    late: late,
    muted: muted,
    alone: alone,
  );

  /// This track with [pedals].
  EditTrack withPedals(TrackPedals? pedals) => _with(pedals: pedals);

  EditTrack _with({
    required TrackPedals? pedals,
    double? level,
    double? pan,
    int? late,
    bool? muted,
    bool? alone,
  }) => EditTrack(
    name: name,
    lanes: lanes,
    heard: heard,
    channel: channel,
    input: input,
    pedals: pedals,
    level: level ?? this.level,
    pan: pan ?? this.pan,
    remadePan: remadePan,
    late: late ?? this.late,
    muted: muted ?? this.muted,
    alone: alone ?? this.alone,
  );

  @override
  List<Object?> get props => [
    name,
    lanes,
    heard,
    channel,
    input,
    pedals,
    level,
    pan,
    remadePan,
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

/// One time round the loop, or a stretch of the take outside of it: before the
/// first loop, after the last one, and while everything was stopped.
class EditColumn extends Equatable {
  /// Creates an [EditColumn].
  const new({
    required this.part,
    required this.name,
    required this.start,
    required this.length,
    required this.cells,
    this.roundLength,
  });

  /// The part of the song it is in. Neighbours of one part are drawn as one.
  final int part;

  /// The name of that part: a letter until the player gives it one, and empty
  /// where no loop was playing.
  final String name;

  /// The frame of the take that it begins with.
  final int start;

  /// How long it is.
  final int length;

  /// How long one time round is, or null for a stretch without bars. It is more
  /// than [length] when a stop cut the loop.
  final int? roundLength;

  /// What each track plays in it, in the order of [TakeEdit.tracks].
  final List<EditCell> cells;

  /// This column with other values.
  EditColumn copyWith({int? part, String? name, List<EditCell>? cells}) =>
      EditColumn(
        part: part ?? this.part,
        name: name ?? this.name,
        start: start,
        length: length,
        roundLength: roundLength,
        cells: cells ?? this.cells,
      );

  @override
  List<Object?> get props => [part, name, start, length, roundLength, cells];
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
    this.ringing = false,
  });

  /// The bar of a [barMap] that does not sound.
  static const int silentBar = -1;

  /// Whether it sounds.
  final bool on;

  /// The frame of the track's recording that its column starts with. For one
  /// that is not [on], it is what sounds when it is brought in.
  final int from;

  /// How loud it is, on top of the track's level.
  final double gain;

  /// What a fade starts from, 0 to 1.
  final double fadeFrom;

  /// What a fade ends on, 0 to 1.
  final double fadeTo;

  /// Which bar of the cell sounds in each of its bars, from 0, and [silentBar]
  /// for silence. Null while each bar is its own.
  final List<int>? barMap;

  /// Whether it sounds from the dry stems: it was muted when it was played, and
  /// the others have silence there.
  final bool dry;

  /// Whether what rings on from the column before it is heard while it is not
  /// [on], as it was when it was played: the end of a loop, or an echo.
  final bool ringing;

  /// Whether it gets louder from its start to its end.
  bool get fadesIn => fadeFrom < fadeTo;

  /// Whether it gets softer from its start to its end.
  bool get fadesOut => fadeFrom > fadeTo;

  /// This cell with other values.
  EditCell copyWith({
    bool? on,
    double? gain,
    double? fadeFrom,
    double? fadeTo,
    bool? ringing,
  }) => EditCell(
    on: on ?? this.on,
    from: from,
    gain: gain ?? this.gain,
    fadeFrom: fadeFrom ?? this.fadeFrom,
    fadeTo: fadeTo ?? this.fadeTo,
    barMap: barMap,
    dry: dry,
    ringing: ringing ?? this.ringing,
  );

  /// This cell with the bars of [barMap].
  EditCell withBars(List<int>? barMap) => EditCell(
    on: on,
    from: from,
    gain: gain,
    fadeFrom: fadeFrom,
    fadeTo: fadeTo,
    barMap: barMap,
    dry: dry,
    ringing: ringing,
  );

  @override
  List<Object?> get props => [
    on,
    from,
    gain,
    fadeFrom,
    fadeTo,
    barMap,
    dry,
    ringing,
  ];
}
