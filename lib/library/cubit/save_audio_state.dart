part of 'save_audio_cubit.dart';

/// Why nothing can be saved, or why the last save wrote nothing.
enum SaveAudioProblem {
  /// The tracks have no common cycle, so a length has to be chosen.
  noCommonCycle,

  /// The file would be too long, or the save does not fit in memory.
  tooLong,

  /// A chosen track was edited while it was being read.
  tracksChanged,

  /// A track is recording, or another operation holds the rig or the file.
  busy,

  /// The audio device is not running.
  noDevice,

  /// Internal storage has too little room.
  noSpace,

  /// A file has the name.
  nameTaken,

  /// Any other failure.
  failed;

  /// The problem behind [result], which is not a success.
  factory of(EngineResult result) => switch (result) {
    EngineResult.noCommonCycle => noCommonCycle,
    EngineResult.capacity => tooLong,
    EngineResult.tracksChanged => tracksChanged,
    EngineResult.notReady || EngineResult.alreadyRunning => busy,
    EngineResult.notRunning => noDevice,
    _ => failed,
  };
}

/// The Save audio sheet's state: what is chosen, what the engine says about
/// it, and the save that runs.
class SaveAudioState extends Equatable {
  /// Creates a [SaveAudioState].
  const new({
    required this.name,
    this.taken = const {},
    this.trackCount = 0,
    this.recorded = const {},
    this.capturing = const {},
    this.transposed = const {},
    this.atOtherSpeed = false,
    this.hasGrid = false,
    this.chosen = const {},
    this.render = const SelectedRender(sources: {}),
    this.verdict,
    this.plan,
    this.longestBars,
    this.percent,
    this.problem,
    this.savedPath,
  });

  /// The file's name, without `.wav`.
  final String name;

  /// The names in use, in lower case.
  final Set<String> taken;

  /// How many tracks the rig has.
  final int trackCount;

  /// The tracks holding a take.
  final Set<int> recorded;

  /// The tracks recording or overdubbing.
  final Set<int> capturing;

  /// The tracks heard at another pitch, which the file does not include.
  final Set<int> transposed;

  /// Whether Speed is not at normal, which the file does not include.
  final bool atOtherSpeed;

  /// Whether a length can be chosen in bars: there is a tempo.
  final bool hasGrid;

  /// The tracks the player chose, whether or not they can be saved now.
  final Set<int> chosen;

  /// What is saved: the chosen tracks that can be, and the options.
  final SelectedRender render;

  /// The engine's verdict on [render]; null with no track to save.
  final EngineResult? verdict;

  /// The plan of an accepted [render].
  final SelectedRenderPlan? plan;

  /// The longest track's own length in bars, read when [render] has no plan
  /// and no length was chosen.
  final double? longestBars;

  /// The save's progress, 0 to 100; null while none runs.
  final int? percent;

  /// Why the last save wrote nothing.
  final SaveAudioProblem? problem;

  /// The file just saved.
  final String? savedPath;

  /// Whether a save runs.
  bool get saving => percent != null;

  /// The tracks that can be saved now.
  Set<int> get available => recorded.difference(capturing);

  /// Whether every track that can be saved is chosen.
  bool get allChosen => available.isNotEmpty && chosen.containsAll(available);

  /// Whether the save can start.
  bool get ready => !saving && plan != null;

  /// Why it cannot, or why the last one wrote nothing.
  SaveAudioProblem? get shownProblem => switch (verdict) {
    final verdict? when !verdict.isOk => SaveAudioProblem.of(verdict),
    _ => problem,
  };

  /// Whether a file has [name], in whatever case.
  bool isTaken(String name) =>
      taken.contains(savedAudioFileName(name).toLowerCase());

  /// The length one bar shorter; null when there is none.
  int? get shorter => _stepped(-1);

  /// The length one bar longer; null when there is none.
  int? get longer => _stepped(1);

  int? _stepped(int by) {
    if (!hasGrid || render.sources.isEmpty) return null;
    final length = render.lengthBars;
    // The engine holds a chosen length to its own limit.
    final now = plan?.bars ?? length;
    if (now == null) {
      final longest = longestBars;
      return longest == null ? null : math.max(1, (longest - 0.01).ceil());
    }
    // Already too long: only shorter helps.
    if (by > 0 &&
        (verdict == EngineResult.capacity ||
            length != null && now + 0.01 < length)) {
      return null;
    }
    final next = by > 0 ? (now + 0.01).floor() + 1 : (now - 0.01).ceil() - 1;
    return next < 1 ? null : next;
  }

  /// Returns a copy for the next emit. [percent] and [problem] keep their
  /// value unless given, and are cleared by a function that answers null.
  SaveAudioState copyWith({
    String? name,
    Set<String>? taken,
    Set<int>? chosen,
    SelectedRender? render,
    int? Function()? percent,
    SaveAudioProblem? Function()? problem,
    String? savedPath,
  }) => SaveAudioState(
    name: name ?? this.name,
    taken: taken ?? this.taken,
    trackCount: trackCount,
    recorded: recorded,
    capturing: capturing,
    transposed: transposed,
    atOtherSpeed: atOtherSpeed,
    hasGrid: hasGrid,
    chosen: chosen ?? this.chosen,
    render: render ?? this.render,
    verdict: verdict,
    plan: plan,
    longestBars: longestBars,
    percent: percent == null ? this.percent : percent(),
    problem: problem == null ? this.problem : problem(),
    savedPath: savedPath ?? this.savedPath,
  );

  @override
  List<Object?> get props => [
    name,
    taken,
    trackCount,
    recorded,
    capturing,
    transposed,
    atOtherSpeed,
    hasGrid,
    chosen,
    render,
    verdict,
    plan,
    longestBars,
    percent,
    problem,
    savedPath,
  ];
}

/// [name] as a saved file's name: safe on the console and on a USB drive,
/// not hidden, and at most 60 characters.
String savedAudioFileName(String name) {
  final shown = name.trim().replaceFirst(RegExp(r'^\.+'), '');
  return driveSafeName(String.fromCharCodes(shown.runes.take(60)));
}

/// [name] as a file name, with the first number from 2 that no name in
/// [taken] (in lower case) has when it is taken itself.
String freeSavedAudioName(String name, Set<String> taken) {
  final base = savedAudioFileName(name);
  var free = base;
  for (var n = 2; taken.contains(free.toLowerCase()); n++) {
    free = '$base $n';
  }
  return free;
}
