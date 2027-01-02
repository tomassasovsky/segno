part of 'use_in_loop_cubit.dart';

/// How the `Use in loop` sheet times a file.
enum LoopTiming {
  /// The loop takes the file's tempo.
  fileTempo,

  /// The file is stretched to the loop's tempo.
  adapt,

  /// The file keeps its length and pitch.
  unchanged,
}

/// What the `Use in loop` sheet shows.
class UseInLoopState extends Equatable {
  /// Creates a [UseInLoopState].
  const new({
    required this.file,
    required this.bars,
    required this.timing,
    this.track,
    this.confirmed = false,
    this.emptyTracks = const [],
    this.bpm = 0,
    this.beatsPerBar = 4,
    this.beatUnit = 4,
    this.loopBars = 0,
    this.maxLoopSeconds,
    this.refusals = const {},
    this.fitsInBars,
  });

  /// The file's length.
  final TrackImportLength file;

  /// The bars counted in the file.
  final int bars;

  /// Whether the player said that [bars] is right.
  final bool confirmed;

  /// The chosen timing. It stays chosen when the rig refuses it.
  final LoopTiming timing;

  /// The chosen track's channel, or null.
  final int? track;

  /// Which tracks are empty, by channel.
  final List<bool> emptyTracks;

  /// The rig's tempo; 0 when it has none.
  final double bpm;

  /// Beats in a bar.
  final int beatsPerBar;

  /// What counts as a beat: 4 a quarter, 8 an eighth.
  final int beatUnit;

  /// The bars of the loop that the tracks share; 0 when there is none, or it
  /// has no bars.
  final int loopBars;

  /// The longest a loop can be; null while no audio device runs.
  final double? maxLoopSeconds;

  /// Why each timing cannot be used. One that can is not in it.
  final Map<LoopTiming, TrackImportRefusal> refusals;

  /// When the file is longer than the loop allows: how many bars it can be
  /// adapted to. Null when that would not help either.
  final int? fitsInBars;

  /// Whether no track holds audio.
  bool get rigEmpty => !emptyTracks.contains(false);

  /// Whether every track holds audio.
  bool get rigFull => !emptyTracks.contains(true);

  /// Whether an external MIDI clock sets the tempo.
  bool get clockOwned =>
      refusals[LoopTiming.unchanged] == TrackImportRefusal.externalClock;

  /// Whether the file itself is longer than any loop can be.
  bool get tooLong => switch (maxLoopSeconds) {
    final max? => file.seconds > max,
    null => false,
  };

  /// The tempo that [bars] gives the file.
  double get fileBpm => file.bpmFor(bars, beatsPerBar: beatsPerBar);

  /// How long the file is once it is adapted, in seconds.
  double get adaptedSeconds => bpm > 0 ? bars * beatsPerBar * 60 / bpm : 0;

  /// Why [timing] cannot be used now; null when it can.
  TrackImportRefusal? refusalOf(LoopTiming timing) =>
      tooLong ? TrackImportRefusal.overMaximum : refusals[timing];

  /// Whether another bar count could make [timing] usable.
  bool _barsHelp(LoopTiming timing) =>
      !tooLong &&
      switch ((timing, refusals[timing])) {
        (LoopTiming.fileTempo, TrackImportRefusal.tempoRange) => true,
        (
          LoopTiming.adapt,
          TrackImportRefusal.tooFar ||
              TrackImportRefusal.longerThanLoop ||
              TrackImportRefusal.overMaximum,
        ) =>
          true,
        _ => false,
      };

  /// Whether [timing] can be chosen: it can be used, or its bars, which are
  /// counted once it is chosen, could make it so.
  bool choosable(LoopTiming timing) =>
      refusalOf(timing) == null || _barsHelp(timing);

  /// The reason [timing]'s row gives. A bar count's waits until the timing is
  /// chosen.
  TrackImportRefusal? reasonOf(LoopTiming timing) =>
      timing != this.timing && _barsHelp(timing) ? null : refusalOf(timing);

  /// Whether the chosen timing needs the bars, which are not confirmed.
  bool get needsBars => timing != LoopTiming.unchanged && !confirmed;

  /// Whether `Load` can go.
  bool get ready => track != null && refusalOf(timing) == null && !needsBars;

  /// The chosen timing, as an import takes it.
  TrackImportTiming get importTiming => switch (timing) {
    LoopTiming.fileTempo => FileTempoTiming(bars: bars),
    LoopTiming.adapt => AdaptTiming(bars: bars),
    LoopTiming.unchanged => const UnchangedTiming(),
  };

  /// A copy with the player's choices changed.
  UseInLoopState copyWith({
    int? bars,
    bool? confirmed,
    LoopTiming? timing,
    int? track,
  }) => UseInLoopState(
    file: file,
    bars: bars ?? this.bars,
    confirmed: confirmed ?? this.confirmed,
    timing: timing ?? this.timing,
    track: track ?? this.track,
    emptyTracks: emptyTracks,
    bpm: bpm,
    beatsPerBar: beatsPerBar,
    beatUnit: beatUnit,
    loopBars: loopBars,
    maxLoopSeconds: maxLoopSeconds,
    refusals: refusals,
    fitsInBars: fitsInBars,
  );

  /// A copy with what the rig says now. [track] is the chosen one, or null
  /// when it is not empty any more.
  UseInLoopState withRig({
    required int? track,
    required List<bool> emptyTracks,
    required double bpm,
    required int beatsPerBar,
    required int beatUnit,
    required int loopBars,
    required double? maxLoopSeconds,
    required Map<LoopTiming, TrackImportRefusal> refusals,
    required int? fitsInBars,
  }) => UseInLoopState(
    file: file,
    bars: bars,
    confirmed: confirmed,
    timing: timing,
    track: track,
    emptyTracks: emptyTracks,
    bpm: bpm,
    beatsPerBar: beatsPerBar,
    beatUnit: beatUnit,
    loopBars: loopBars,
    maxLoopSeconds: maxLoopSeconds,
    refusals: refusals,
    fitsInBars: fitsInBars,
  );

  @override
  List<Object?> get props => [
    file,
    bars,
    confirmed,
    timing,
    track,
    emptyTracks,
    bpm,
    beatsPerBar,
    beatUnit,
    loopBars,
    maxLoopSeconds,
    refusals,
    fitsInBars,
  ];
}
