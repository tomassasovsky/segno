import 'package:audio_values/audio_values.dart';
import 'package:equatable/equatable.dart';
import 'package:readout_repository/src/models/readout_views.dart';
import 'package:readout_repository/src/models/waveform_frame.dart';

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
  /// The performance being recorded stops and is saved.
  finishRecording,

  /// The transport stops.
  stopPlayback,

  /// The settings flush.
  saveSettings,

  /// The session file is written.
  writeSession,

  /// The recording's stems are written.
  renderStems,

  /// Storage writes and ejects settle, and the installer is asked once more.
  finishOnDisk,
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
    this.beats = 0,
    this.captureBar = 0,
    this.captureOfBars = 0,
    this.captureSeconds = 0,
    this.captureApproxBars = 0,
    this.progress = 0,
    this.wait = '',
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
    beats: map['beats'] as int? ?? 0,
    captureBar: map['captureBar'] as int? ?? 0,
    captureOfBars: map['captureOfBars'] as int? ?? 0,
    captureSeconds: map['captureSeconds'] as int? ?? 0,
    captureApproxBars: map['captureApproxBars'] as int? ?? 0,
    progress: (map['progress'] as num? ?? 0).toDouble(),
    wait: map['wait'] as String? ?? '',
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

  /// Whole bars across the track, `0` when nothing counts them or its beats
  /// do not make whole bars ([beats]).
  final int bars;

  /// Whole beats across the track, `0` when nothing counts them.
  final int beats;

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

  /// Where the track's loop is, `0..1`, to the hundredth: the Tracks view's
  /// bar under each track (SEG-237).
  final double progress;

  /// `TrackWait.name` while the track waits to start or stop (SEG-201), else
  /// empty.
  final String wait;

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
    'beats': beats,
    'captureBar': captureBar,
    'captureOfBars': captureOfBars,
    'captureSeconds': captureSeconds,
    'captureApproxBars': captureApproxBars,
    'progress': progress,
    'wait': wait,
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
    beats,
    captureBar,
    captureOfBars,
    captureSeconds,
    captureApproxBars,
    progress,
    wait,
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
    this.tsNum = 4,
    this.mode = 'record',
    this.activeBank = 0,
    this.goodbye = ReadoutGoodbye.none,
    this.savingStep,
    this.savingProgress = 0,
    this.brightness = 1,
    this.dimmed = false,
    this.visibleArea = (left: 0, top: 0, right: 0, bottom: 0),
    this.tracks = const [],
    this.beat = 0,
    this.loopBar = 0,
    this.loopBars = 0,
    this.loopBeats = 0,
    this.countInBeatsLeft = 0,
    this.song = false,
    this.songNow = -1,
    this.songNext = -1,
    this.songBarsLeft = 0,
    this.songBeatsLeft = 0,
    this.waitBeatsLeft = 0,
    this.views = const ReadoutViews(),
    this.tuner,
    this.pedals,
    this.levels,
  });

  /// Rebuilds a readout from [map] as pushed across the window channel.
  factory fromMap(Map<Object?, Object?> map) {
    final selected = map['selected'];
    return PerformanceReadout(
      selected: selected is Map<Object?, Object?>
          ? ReadoutTrack.fromMap(selected)
          : null,
      tsNum: map['tsNum'] as int? ?? 4,
      mode: map['mode'] as String? ?? 'record',
      activeBank: map['activeBank'] as int? ?? 0,
      goodbye: _goodbyeOf(map['goodbye']),
      savingStep: _stepOf(map['savingStep']),
      savingProgress: (map['savingProgress'] as num? ?? 0).toDouble(),
      brightness: (map['brightness'] as num? ?? 1).toDouble(),
      dimmed: map['dimmed'] == true,
      visibleArea: _areaOf(map['visibleArea']),
      tracks: switch (map['tracks']) {
        final List<Object?> tracks => [
          for (final track in tracks)
            if (track is Map<Object?, Object?>) ReadoutTrack.fromMap(track),
        ],
        _ => const [],
      },
      beat: map['beat'] as int? ?? 0,
      loopBar: map['loopBar'] as int? ?? 0,
      loopBars: map['loopBars'] as int? ?? 0,
      loopBeats: map['loopBeats'] as int? ?? 0,
      countInBeatsLeft: map['countInBeatsLeft'] as int? ?? 0,
      song: map['song'] == true,
      songNow: map['songNow'] as int? ?? -1,
      songNext: map['songNext'] as int? ?? -1,
      songBarsLeft: map['songBarsLeft'] as int? ?? 0,
      songBeatsLeft: map['songBeatsLeft'] as int? ?? 0,
      waitBeatsLeft: map['waitBeatsLeft'] as int? ?? 0,
      views: ReadoutViews.fromMap(map['views']),
      tuner: ReadoutTuner.fromMap(map['tuner']),
      pedals: ReadoutPedals.fromMap(map['pedals']),
      levels: ReadoutLevels.fromMap(map['levels']),
    );
  }

  /// The cursor's track — what the small display follows. `null` only when
  /// the rig reports no tracks (a stopped engine).
  final ReadoutTrack? selected;

  /// Time-signature numerator.
  final int tsNum;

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

  /// The console is idle-dimmed: the touch that wakes it must press
  /// nothing on the readout.
  final bool dimmed;

  /// What the console's metal covers of the readout's panel: the readout
  /// draws inside the rest.
  final ReadoutVisibleArea visibleArea;

  /// Every track, in channel order (SEG-237): the Tracks and Song views.
  final List<ReadoutTrack> tracks;

  /// The beat in the bar, `0`-based (`TransportState.currentBeat`).
  final int beat;

  /// The bar of the loop that plays, `1`-based, or `0` with no bar grid.
  final int loopBar;

  /// Whole bars in the loop, or `0` with no bar grid or with beats that do
  /// not make whole bars ([loopBeats]).
  final int loopBars;

  /// Beats in the loop, or `0` with no bar grid. Its last bar is short when
  /// they do not make whole bars.
  final int loopBeats;

  /// The beats a running count-in has left, `0` with none.
  final int countInBeatsLeft;

  /// The looper is in Song mode: the tracks are its sections.
  final bool song;

  /// The Song section that sounds, or `-1`.
  final int songNow;

  /// The Song section waiting for the sounding one's end, or `-1`.
  final int songNext;

  /// Bars the sounding section has left, counting the one that plays and a
  /// short last one.
  final int songBarsLeft;

  /// Beats until the waiting section starts, `0` with none waiting.
  final int songBeatsLeft;

  /// Beats until the selected track starts on the loop's top or stops at its
  /// own end (SEG-201), `0` while it waits for neither.
  final int waitBeatsLeft;

  /// Whether the waiting Song section starts within the bar.
  bool get sectionDue =>
      song && songNext >= 0 && songBeatsLeft > 0 && songBeatsLeft <= tsNum;

  /// Whether the selected track starts or stops within the bar.
  bool get waitDue => waitBeatsLeft > 0 && waitBeatsLeft <= tsNum;

  /// The views the readout swipes through, and the one it starts on.
  final ReadoutViews views;

  /// The tuner's reading while the foot mode is Tuner and it hears a note.
  final ReadoutTuner? tuner;

  /// What each pedal does in the foot mode that is on; null in Tuner mode,
  /// which the tuner takes over.
  final ReadoutPedals? pedals;

  /// The inputs' and outputs' meters, while the Levels view is on.
  final ReadoutLevels? levels;

  /// Channel-encodable form.
  Map<String, Object?> toMap() => {
    'selected': selected?.toMap(),
    'tsNum': tsNum,
    'mode': mode,
    'activeBank': activeBank,
    'goodbye': goodbye.name,
    'savingStep': savingStep?.name,
    'savingProgress': savingProgress,
    'brightness': brightness,
    'dimmed': dimmed,
    'visibleArea': [
      visibleArea.left,
      visibleArea.top,
      visibleArea.right,
      visibleArea.bottom,
    ],
    'tracks': [for (final track in tracks) track.toMap()],
    'beat': beat,
    'loopBar': loopBar,
    'loopBars': loopBars,
    'loopBeats': loopBeats,
    'countInBeatsLeft': countInBeatsLeft,
    'song': song,
    'songNow': songNow,
    'songNext': songNext,
    'songBarsLeft': songBarsLeft,
    'songBeatsLeft': songBeatsLeft,
    'waitBeatsLeft': waitBeatsLeft,
    'views': views.toMap(),
    'tuner': tuner?.toMap(),
    'pedals': pedals?.toMap(),
    'levels': levels?.toMap(),
  };

  @override
  List<Object?> get props => [
    selected,
    tsNum,
    mode,
    activeBank,
    goodbye,
    savingStep,
    savingProgress,
    brightness,
    dimmed,
    visibleArea,
    tracks,
    beat,
    loopBar,
    loopBars,
    loopBeats,
    countInBeatsLeft,
    song,
    songNow,
    songNext,
    songBarsLeft,
    songBeatsLeft,
    waitBeatsLeft,
    views,
    tuner,
    pedals,
    levels,
  ];
}

ReadoutVisibleArea _areaOf(Object? raw) => switch (raw) {
  [final int left, final int top, final int right, final int bottom] => (
    left: left,
    top: top,
    right: right,
    bottom: bottom,
  ),
  _ => (left: 0, top: 0, right: 0, bottom: 0),
};

ReadoutGoodbye _goodbyeOf(Object? raw) =>
    ReadoutGoodbye.values.asNameMap()[raw] ?? ReadoutGoodbye.none;

ReadoutSavingStep? _stepOf(Object? raw) =>
    ReadoutSavingStep.values.asNameMap()[raw];
