part of 'state_value.dart';

/// The whole rig.
final class RigInfo extends StateValue {
  /// Creates a [RigInfo].
  const new({
    required this.running,
    required this.starting,
    required this.mode,
    required this.takeArmed,
    required this.busy,
    required this.trackCount,
  });

  /// Reads a [RigInfo].
  factory fromJson(Map<String, Object?> json) => RigInfo(
    running: json.read('running'),
    starting: json.read('starting'),
    mode: json.readEnum('mode', LooperMode.values),
    takeArmed: json.read('takeArmed'),
    busy: json.read('busy'),
    trackCount: json.read('trackCount'),
  );

  /// Whether the audio runs.
  final bool running;

  /// Whether the audio is starting.
  final bool starting;

  /// How the tracks depend on each other.
  final LooperMode mode;

  /// Whether the console records a take of the whole set.
  final bool takeArmed;

  /// Whether a session is loading.
  final bool busy;

  /// How many tracks there are.
  final int trackCount;

  @override
  Map<String, Object?> toJson() => {
    'running': running,
    'starting': starting,
    'mode': mode.name,
    'takeArmed': takeArmed,
    'busy': busy,
    'trackCount': trackCount,
  };

  @override
  List<Object?> get props => [
    running,
    starting,
    mode,
    takeArmed,
    busy,
    trackCount,
  ];
}

/// Playing, and what it is counted in.
final class TransportInfo extends StateValue {
  /// Creates a [TransportInfo].
  const new({
    required this.playing,
    required this.canPlay,
    required this.canStop,
    required this.bpm,
    required this.numerator,
    required this.denominator,
    required this.loopBars,
    required this.countingIn,
    required this.tempoLocked,
    required this.externalClock,
    required this.signatureLocked,
    this.loopBpm,
    this.canHalve = false,
    this.canDouble = false,
  });

  /// Reads a [TransportInfo].
  factory fromJson(Map<String, Object?> json) => TransportInfo(
    playing: json.read('playing'),
    canPlay: json.read('canPlay'),
    canStop: json.read('canStop'),
    bpm: json.readDouble('bpm'),
    loopBpm: json.readDoubleOrNull('loopBpm'),
    numerator: json.read('num'),
    denominator: json.read('den'),
    loopBars: json.read('loopBars'),
    countingIn: json.read('countingIn'),
    tempoLocked: json.read('tempoLocked'),
    externalClock: json.read('externalClock'),
    signatureLocked: json.read('signatureLocked'),
    canHalve: json.readOrNull('canHalve') ?? false,
    canDouble: json.readOrNull('canDouble') ?? false,
  );

  /// Whether any track runs or records, or a count-in or a launch waits.
  final bool playing;

  /// Whether Play would start something.
  final bool canPlay;

  /// Whether Stop would end something. It leaves a first take alone.
  final bool canStop;

  /// The tempo, or 0 when there is none.
  final double bpm;

  /// The tempo the shared loop really has, when it is not quite [bpm].
  final double? loopBpm;

  /// The beats in a bar.
  final int numerator;

  /// The note that a beat is.
  final int denominator;

  /// The bars of the shared loop, or 0 when nothing counts them.
  final int loopBars;

  /// Whether a count-in runs.
  final bool countingIn;

  /// Whether the tempo cannot change now.
  final bool tempoLocked;

  /// Whether another device sets the tempo.
  final bool externalClock;

  /// Whether the time signature cannot change now.
  final bool signatureLocked;

  /// Whether the loop can be read as half its bars.
  final bool canHalve;

  /// Whether the loop can be read as twice its bars.
  final bool canDouble;

  @override
  Map<String, Object?> toJson() => {
    'playing': playing,
    'canPlay': canPlay,
    'canStop': canStop,
    'bpm': bpm,
    'loopBpm': ?loopBpm,
    'num': numerator,
    'den': denominator,
    'loopBars': loopBars,
    'countingIn': countingIn,
    'tempoLocked': tempoLocked,
    'externalClock': externalClock,
    'signatureLocked': signatureLocked,
    'canHalve': canHalve,
    'canDouble': canDouble,
  };

  @override
  List<Object?> get props => [
    playing,
    canPlay,
    canStop,
    bpm,
    loopBpm,
    numerator,
    denominator,
    loopBars,
    countingIn,
    tempoLocked,
    externalClock,
    signatureLocked,
    canHalve,
    canDouble,
  ];
}

/// The click, and when a record press takes effect.
final class ClickInfo extends StateValue {
  /// Creates a [ClickInfo].
  const new({required this.mode, required this.gain, required this.timing});

  /// Reads a [ClickInfo].
  factory fromJson(Map<String, Object?> json) => ClickInfo(
    mode: json.readEnum('mode', ClickMode.values),
    gain: json.readDouble('gain'),
    timing: json.readEnum('timing', RecordTiming.values),
  );

  /// When the click is heard.
  final ClickMode mode;

  /// Its linear gain, 0 to 2.
  final double gain;

  /// When a record press over a loop takes effect.
  final RecordTiming timing;

  @override
  Map<String, Object?> toJson() => {
    'mode': mode.name,
    'gain': gain,
    'timing': timing.name,
  };

  @override
  List<Object?> get props => [mode, gain, timing];
}

/// One pedal of the small pictures under a track or an input.
class LookInfo extends WireValue {
  /// Creates a [LookInfo].
  const new({required this.look, required this.on});

  /// Reads a [LookInfo].
  factory fromJson(Map<String, Object?> json) =>
      LookInfo(look: json.read('look'), on: json.read('on'));

  /// The name of its drawing.
  final String look;

  /// Whether it is heard: its own switch, its rack's and its chain's.
  final bool on;

  @override
  Map<String, Object?> toJson() => {'look': look, 'on': on};

  @override
  List<Object?> get props => [look, on];
}

/// One track.
final class TrackInfo extends StateValue {
  /// Creates a [TrackInfo].
  const new({
    required this.name,
    required this.state,
    required this.gain,
    required this.pan,
    required this.muted,
    required this.parked,
    required this.inputs,
    required this.locked,
    required this.looks,
  });

  /// Reads a [TrackInfo].
  factory fromJson(Map<String, Object?> json) => TrackInfo(
    name: json.read('name'),
    state: json.readEnum('state', TrackState.values),
    gain: json.readDouble('gain'),
    pan: json.readDouble('pan'),
    muted: json.read('muted'),
    parked: json.read('parked'),
    inputs: json.readList('inputs'),
    locked: json.read('locked'),
    looks: json.readObjects('looks', LookInfo.fromJson),
  );

  /// Its name.
  final String name;

  /// What it does now.
  final TrackState state;

  /// Its linear gain, 0 to 2.
  final double gain;

  /// Its pan, -1 to 1.
  final double pan;

  /// Whether it is silent.
  final bool muted;

  /// Whether Stop silenced it, and not the player.
  final bool parked;

  /// The inputs it records, by their id.
  final List<int> inputs;

  /// Whether [inputs] cannot change now.
  final bool locked;

  /// Its pedals.
  final List<LookInfo> looks;

  /// Whether the player silenced it. Stop silences the tracks as well, and Play
  /// brings those back.
  bool get isMutedByPlayer => muted && !parked;

  /// Whether the player can mute it, or bring it in. A mute would end what it
  /// records.
  bool get canMute => switch (state) {
    TrackState.playing || TrackState.stopped => true,
    TrackState.empty || TrackState.recording || TrackState.overdubbing => false,
  };

  @override
  Map<String, Object?> toJson() => {
    'name': name,
    'state': state.name,
    'gain': gain,
    'pan': pan,
    'muted': muted,
    'parked': parked,
    'inputs': inputs,
    'locked': locked,
    'looks': _jsonOf(looks),
  };

  @override
  List<Object?> get props => [
    name,
    state,
    gain,
    pan,
    muted,
    parked,
    inputs,
    locked,
    looks,
  ];
}

/// What plays into an input.
enum InputSource {
  /// A voice or a microphone.
  mic,

  /// A guitar or a bass.
  guitar,

  /// A piano, an organ or a keyboard.
  keys,

  /// A synth.
  synth,

  /// A drum or a drum kit's mic.
  drum,

  /// A drum machine, a sampler or its pads.
  pads,

  /// Nothing its name tells.
  unknown,

  /// One of the console's own instruments.
  instrument,
}

/// Whether an input is heard while it is played.
enum InputHeard {
  /// Never. It records all the same.
  off,

  /// While a track it feeds is armed or records.
  auto,

  /// Always.
  on,
}

/// One input, or a stereo pair under its left one.
final class InputInfo extends StateValue {
  /// Creates an [InputInfo].
  const new({
    required this.name,
    required this.source,
    required this.pair,
    required this.gain,
    required this.pan,
    required this.muted,
    required this.heard,
    required this.looks,
  });

  /// Reads an [InputInfo].
  factory fromJson(Map<String, Object?> json) => InputInfo(
    name: json.read('name'),
    source: json.readEnum('kind', InputSource.values),
    pair: json.read('pair'),
    gain: json.readDouble('gain'),
    pan: json.readDouble('pan'),
    muted: json.read('muted'),
    heard: json.readEnum('heard', InputHeard.values),
    looks: json.readObjects('looks', LookInfo.fromJson),
  );

  /// Its name.
  final String name;

  /// What plays into it, for its picture.
  final InputSource source;

  /// Whether it is a stereo pair. [pan] is then its balance.
  final bool pair;

  /// Its linear gain, 0 to 1.
  final double gain;

  /// Its pan, -1 to 1.
  final double pan;

  /// Whether its live sound is silent. It records all the same.
  final bool muted;

  /// Whether it is heard while it is played.
  final InputHeard heard;

  /// Its pedals.
  final List<LookInfo> looks;

  @override
  Map<String, Object?> toJson() => {
    'name': name,
    'kind': source.name,
    'pair': pair,
    'gain': gain,
    'pan': pan,
    'muted': muted,
    'heard': heard.name,
    'looks': _jsonOf(looks),
  };

  @override
  List<Object?> get props => [
    name,
    source,
    pair,
    gain,
    pan,
    muted,
    heard,
    looks,
  ];
}
