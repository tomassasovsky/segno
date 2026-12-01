import 'package:audio_values/audio_values.dart';
import 'package:equatable/equatable.dart';

/// What a recording take's count shows (#1936), as the readout draws it: the
/// bar being recorded and the bars the take will have, or the whole seconds
/// a take with no bar grid has run, with the whole bars the beat analysis
/// estimates so far (`approxBars`, 0 with no estimate).
typedef ReadoutCaptureCount = ({
  int bar,
  int ofBars,
  int seconds,
  int approxBars,
});

/// The step of the save before a restart or shutdown that the readout's
/// Saving face shows, in the order the save runs them.
enum ReadoutSavingStep {
  /// The transport stops.
  stopPlayback,

  /// The settings flush.
  saveSettings,

  /// The session file is written.
  writeSession,

  /// Storage writes and ejects settle, and the installer is asked once more.
  finishOnDisk,
}

/// What a song-tempo change does to recorded tracks, as the readout's tempo
/// and signature controls follow it.
enum ReadoutTempoFollow {
  /// No recorded material: the tempo changes freely.
  free,

  /// A change retimes the recorded tracks that follow the tempo.
  retimes,

  /// Locked: the loop has no bar grid to follow.
  noGrid,

  /// Locked: no track follows the tempo.
  noFollower,

  /// Locked while a track records, overdubs, is armed, or a count-in runs.
  busy,
}

/// The selected track as the 7" display shows it (the accepted design): its
/// number, name, crown, state and the facts under the name.
class ReadoutTrack extends Equatable {
  /// Creates a [ReadoutTrack].
  const new({
    required this.channel,
    required this.name,
    required this.state,
    this.muted = false,
    this.primary = false,
    this.defaultName = false,
    this.bars = 0,
    this.captureBar = 0,
    this.captureOfBars = 0,
    this.captureSeconds = 0,
    this.captureApproxBars = 0,
  });

  /// Rebuilds a track from [map] as pushed across the window channel.
  factory fromMap(Map<Object?, Object?> map) => ReadoutTrack(
    channel: map['channel'] as int? ?? 0,
    name: map['name'] as String? ?? '',
    state: map['state'] as String? ?? 'empty',
    muted: map['muted'] as bool? ?? false,
    primary: map['primary'] as bool? ?? false,
    defaultName: map['defaultName'] as bool? ?? false,
    bars: map['bars'] as int? ?? 0,
    captureBar: map['captureBar'] as int? ?? 0,
    captureOfBars: map['captureOfBars'] as int? ?? 0,
    captureSeconds: map['captureSeconds'] as int? ?? 0,
    captureApproxBars: map['captureApproxBars'] as int? ?? 0,
  );

  /// The track's channel, `0`-based; the display shows `channel + 1`.
  final int channel;

  /// Display name — the STORED name, with [defaultName] saying whether it is
  /// the track's default identity so the readout can localize that itself.
  final String name;

  /// `TrackState.name` — carried as a token rather than the enum because the
  /// readout is a separate engine and the payload crosses the screen link.
  final String state;

  /// Muted right now.
  final bool muted;

  /// Wears the primary crown — the first completed recording.
  final bool primary;

  /// [name] is the track's default identity, nobody having renamed it.
  final bool defaultName;

  /// Whole bars across the track, `0` when nothing counts them.
  final int bars;

  /// While the track records, its take's count (#1936; see
  /// [ReadoutCaptureCount]):
  /// the bar being recorded, the bars toward the target, or the seconds a
  /// take with no bar grid has run. All `0` otherwise.
  final int captureBar;

  /// See [captureBar].
  final int captureOfBars;

  /// See [captureBar].
  final int captureSeconds;

  /// See [captureBar]: the whole bars the beat analysis estimates so far.
  final int captureApproxBars;

  /// The take's count while the track records (#1936), else null.
  ReadoutCaptureCount? get captureCount => state == TrackState.recording.name
      ? (
          bar: captureBar,
          ofBars: captureOfBars,
          seconds: captureSeconds,
          approxBars: captureApproxBars,
        )
      : null;

  /// Channel-encodable form.
  Map<String, Object?> toMap() => {
    'channel': channel,
    'name': name,
    'state': state,
    'muted': muted,
    'primary': primary,
    'defaultName': defaultName,
    'bars': bars,
    'captureBar': captureBar,
    'captureOfBars': captureOfBars,
    'captureSeconds': captureSeconds,
    'captureApproxBars': captureApproxBars,
  };

  @override
  List<Object?> get props => [
    channel,
    name,
    state,
    muted,
    primary,
    defaultName,
    bars,
    captureBar,
    captureOfBars,
    captureSeconds,
    captureApproxBars,
  ];
}

/// The length and record timing the next take uses, as the readout's Loop
/// panel shows and edits them (#1654): the defaults for all tracks, and the
/// selected track's own values when it has them, which stay main-screen
/// edits.
class ReadoutLoopSettings extends Equatable {
  /// Creates a [ReadoutLoopSettings].
  const new({
    this.lengthBars = 0,
    this.trackLengthBars,
    this.timing = RecordTiming.immediately,
    this.trackTiming,
    this.captureLocked = false,
    this.ready = false,
  });

  /// Rebuilds the settings from [map] as pushed across the window channel;
  /// anything missing or garbled reads as the defaults, not ready.
  factory fromMap(Object? map) {
    if (map is! Map<Object?, Object?>) return const ReadoutLoopSettings();
    final timings = RecordTiming.values.asNameMap();
    final lengthBars = map['lengthBars'];
    final trackLengthBars = map['trackLengthBars'];
    final timing = timings[map['timing']];
    final captureLocked = map['captureLocked'];
    final ready = map['ready'];
    return ReadoutLoopSettings(
      lengthBars: lengthBars is int ? lengthBars : 0,
      trackLengthBars: trackLengthBars is int ? trackLengthBars : null,
      timing: timing ?? RecordTiming.immediately,
      trackTiming: timings[map['trackTiming']],
      captureLocked: captureLocked is bool && captureLocked,
      // A garbled timing is not a confirmed one.
      ready: ready is bool && ready && timing != null,
    );
  }

  /// The default length of the next take in bars, `0` for Auto.
  final int lengthBars;

  /// The selected track's own length, when it has one that applies.
  final int? trackLengthBars;

  /// The default record timing.
  final RecordTiming timing;

  /// The selected track's own record timing, when it has one.
  final RecordTiming? trackTiming;

  /// A take is recording or overdubbing, which holds both until it ends.
  final bool captureLocked;

  /// Both settings have loaded and can take an edit.
  final bool ready;

  /// Whether the length and record timing can be changed now.
  bool get editable => ready && !captureLocked;

  /// Channel-encodable form.
  Map<String, Object?> toMap() => {
    'lengthBars': lengthBars,
    'trackLengthBars': trackLengthBars,
    'timing': timing.name,
    'trackTiming': trackTiming?.name,
    'captureLocked': captureLocked,
    'ready': ready,
  };

  @override
  List<Object?> get props => [
    lengthBars,
    trackLengthBars,
    timing,
    trackTiming,
    captureLocked,
    ready,
  ];
}

/// Which power face the 7" shows over its readout (pen 32).
enum ReadoutGoodbye {
  /// The live readout, no face.
  none,

  /// A slow save before a restart or shutdown, with its current step.
  saving,

  /// The console is off: the check ring and "Safe to switch off".
  safeToSwitchOff,

  /// The console is restarting into an update: a progress ring and
  /// "Restarting".
  restarting,

  /// A plain restart: the bare Plymouth field, on its way to the boot splash.
  blank,
}

/// Everything the 7" screen shows besides the waveform.
///
/// A value type on purpose: the main window pushes this only when it *changes*
/// (see `ReadoutRepository.pushReadout`), rather than riding the waveform's
/// per-frame timer, so `==` is what keeps the channel quiet while a loop plays
/// unchanged.
///
/// Both windows use the same build and payload schema. Missing fields receive
/// neutral defaults; unknown fields are ignored. This does not translate older
/// readout schemas or promise compatibility between different app versions.
class PerformanceReadout extends Equatable {
  /// Creates a [PerformanceReadout].
  const new({
    this.selected,
    this.tempoBpm = 0,
    this.hasTempo = false,
    this.canHalveBars = false,
    this.canDoubleBars = false,
    this.tsNum = 4,
    this.tsDen = 4,
    this.mode = 'record',
    this.activeBank = 0,
    this.goodbye = ReadoutGoodbye.none,
    this.savingStep,
    this.savingProgress = 0,
    this.brightness = 1,
    this.tempoFollow = ReadoutTempoFollow.free,
    this.clockOwnsTempo = false,
    this.loop = const ReadoutLoopSettings(),
    this.dimmed = false,
  });

  /// Rebuilds a readout from [map] as pushed across the window channel.
  factory fromMap(Map<Object?, Object?> map) {
    final selected = map['selected'];
    final tempoBpm = (map['tempoBpm'] as num? ?? 0).toDouble();
    return PerformanceReadout(
      selected: selected is Map<Object?, Object?>
          ? ReadoutTrack.fromMap(selected)
          : null,
      tempoBpm: tempoBpm,
      // An older main window never sends `hasTempo`; its own readout treated
      // "tempo > 0" as having one, so the fallback preserves that reading.
      hasTempo: map['hasTempo'] as bool? ?? tempoBpm > 0,
      canHalveBars: map['canHalveBars'] as bool? ?? false,
      canDoubleBars: map['canDoubleBars'] as bool? ?? false,
      tsNum: map['tsNum'] as int? ?? 4,
      tsDen: map['tsDen'] as int? ?? 4,
      mode: map['mode'] as String? ?? 'record',
      activeBank: map['activeBank'] as int? ?? 0,
      goodbye: _goodbyeOf(map['goodbye']),
      savingStep: _stepOf(map['savingStep']),
      savingProgress: (map['savingProgress'] as num? ?? 0).toDouble(),
      brightness: (map['brightness'] as num? ?? 1).toDouble(),
      // An unknown token reads as busy, locked, as the engine's own
      // projection does: never claim a change is free when it may not be.
      tempoFollow: switch (map['tempoFollow']) {
        null => ReadoutTempoFollow.free,
        final Object token =>
          ReadoutTempoFollow.values.asNameMap()[token] ??
              ReadoutTempoFollow.busy,
      },
      clockOwnsTempo: map['clockOwnsTempo'] == true,
      loop: ReadoutLoopSettings.fromMap(map['loop']),
      dimmed: map['dimmed'] == true,
    );
  }

  /// The cursor's track — what the small display follows. `null` only when
  /// the rig reports no tracks (a stopped engine).
  final ReadoutTrack? selected;

  /// Live tempo.
  final double tempoBpm;

  /// Whether a tempo grid exists at all (`TempoSource != none`). The readout
  /// shows `—` for the bpm figure on the tempo-free path rather than stating
  /// `0` over a grid that does not exist.
  final bool hasTempo;

  /// Whether ÷2 would read the loop as half its bars now (#1936, D4).
  final bool canHalveBars;

  /// Whether ×2 would read the loop as twice its bars now (#1936, D4).
  final bool canDoubleBars;

  /// Time-signature numerator.
  final int tsNum;

  /// Time-signature denominator.
  final int tsDen;

  /// `InteractionMode.token` — what a track press means right now, shown as
  /// the current function in the footer.
  final String mode;

  /// `ControlState.activeBank` — which A/B pedal bank the footswitches
  /// address, shown beside the function. In Sessions, which pages its own
  /// list, the page of the face in view (#1910).
  final int activeBank;

  /// The power face. A missing key reads as none.
  final ReadoutGoodbye goodbye;

  /// The save's current step under [ReadoutGoodbye.saving]; null otherwise.
  final ReadoutSavingStep? savingStep;

  /// The share of the save's steps finished, `0..1`, under
  /// [ReadoutGoodbye.saving].
  final double savingProgress;

  /// The software dim over the Track display window, `0..1` (`1` = none):
  /// its panel's brightness and idle dim when the panel cannot dim itself.
  final double brightness;

  /// What a tempo change does now (`LooperState.tempoFollow`): whether the
  /// readout's tempo and signature controls are free, retime the loops, or
  /// are locked and why.
  final ReadoutTempoFollow tempoFollow;

  /// An external MIDI clock sets the tempo, so the readout cannot.
  final bool clockOwnsTempo;

  /// The length and record timing of the next take.
  final ReadoutLoopSettings loop;

  /// The console is idle-dimmed: the touch that wakes it must press
  /// nothing on the readout.
  final bool dimmed;

  /// Channel-encodable form.
  Map<String, Object?> toMap() => {
    'selected': selected?.toMap(),
    'tempoBpm': tempoBpm,
    'hasTempo': hasTempo,
    'canHalveBars': canHalveBars,
    'canDoubleBars': canDoubleBars,
    'tsNum': tsNum,
    'tsDen': tsDen,
    'mode': mode,
    'activeBank': activeBank,
    'goodbye': goodbye.name,
    'savingStep': savingStep?.name,
    'savingProgress': savingProgress,
    'brightness': brightness,
    'tempoFollow': tempoFollow.name,
    'clockOwnsTempo': clockOwnsTempo,
    'loop': loop.toMap(),
    'dimmed': dimmed,
  };

  @override
  List<Object?> get props => [
    selected,
    tempoBpm,
    hasTempo,
    canHalveBars,
    canDoubleBars,
    tsNum,
    tsDen,
    mode,
    activeBank,
    goodbye,
    savingStep,
    savingProgress,
    brightness,
    tempoFollow,
    clockOwnsTempo,
    loop,
    dimmed,
  ];
}

ReadoutGoodbye _goodbyeOf(Object? raw) =>
    ReadoutGoodbye.values.asNameMap()[raw] ?? ReadoutGoodbye.none;

ReadoutSavingStep? _stepOf(Object? raw) =>
    ReadoutSavingStep.values.asNameMap()[raw];
