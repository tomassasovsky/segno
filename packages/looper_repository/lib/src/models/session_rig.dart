import 'package:audio_values/audio_values.dart';
import 'package:looper_repository/src/models/fx_chain_envelope.dart';
import 'package:looper_repository/src/models/input_monitor.dart';
import 'package:looper_repository/src/models/input_setup.dart';
import 'package:looper_repository/src/models/output_setup.dart';
import 'package:looper_repository/src/models/track_effect.dart';
import 'package:meta/meta.dart';

/// One lane's restored audio, routing, and mix inside a [SessionRigTrack].
///
/// Carries the lane's ordered audio [layers] and the track's [history] that
/// names them, plus its routing/mix. [liveIndex] (== [undoCount]) selects the
/// currently playing buffer.
@immutable
class SessionRigLane {
  /// Creates a [SessionRigLane].
  const new({
    required this.lane,
    required this.layers,
    required this.volume,
    required this.muted,
    required this.outputMask,
    required this.inputChannel,
    this.pan = 0,
    this.balance = 1,
    this.recordedInput = -1,
    this.history = TrackHistory.none,
    this.heard = const [],
  });

  /// The lane's recorded image (slice 3): where its input sat when the take
  /// started, before the track's own pan (`Lane.imagePan`).
  final double pan;

  /// The gain the input pair's balance gave the lane's side when the take
  /// started, `0..1` (`Lane.balance`); [volume] is the level.
  final double balance;

  /// The hardware input the lane's take was captured from
  /// (`Lane.recordedInput`); `-1` when unknown.
  final int recordedInput;

  /// Lane index within the track.
  final int lane;

  /// The lane's mono audio images, oldest undo → live → newest redo: one per
  /// [history] entry except redo-side Peel markers, plus the live image
  /// ([TrackHistory.imageCount]).
  final List<RecordedAudio> layers;

  /// Each of [layers]' heard image (#1713), interleaved stereo and in the
  /// same order, null for an image without one; empty as a whole for a
  /// lane with none. An image restored without one plays clean through the
  /// lane's chain.
  final List<RecordedAudio?> heard;

  /// The heard image of the image at [ordinal], null when it has none.
  RecordedAudio? heardAt(int ordinal) =>
      ordinal < heard.length ? heard[ordinal] : null;

  /// Playback gain in `0..LE_MAX_GAIN` (2.0, +6.02 dB headroom above unity).
  final double volume;

  /// Whether the lane is muted.
  final bool muted;

  /// Bitmask of output channels this lane plays to (bit c => output c).
  final int outputMask;

  /// Hardware input channel this lane records (`-1` = none).
  final int inputChannel;

  /// The track's audio history in image-ordinal order (#1164), shared by
  /// every lane of the track.
  final TrackHistory history;

  /// Number of leading [history] entries (and [layers]) on the undo side.
  int get undoCount => history.undoCount;

  /// Number of trailing [history] entries on the redo side.
  int get redoCount => history.redoCount;

  /// Index into [layers] of the live (currently playing) buffer.
  int get liveIndex => undoCount;

  /// The lane's live (currently playing) recording.
  RecordedAudio get live => layers[liveIndex];
}

/// One track's restored lanes inside a [SessionRig].
@immutable
class SessionRigTrack {
  /// Creates a [SessionRigTrack].
  const new({
    required this.channel,
    required this.fadeAmount,
    required this.lanes,
    required this.reversed,
    this.spanFrames = 0,
    this.anchorLap = 0,
    this.transposeSemitones = 0,
  });

  /// Track channel index.
  final int channel;

  /// Saved coefficient, installed stationary before Session commit.
  final double fadeAmount;

  /// Saved playback direction, installed before Session commit (#1162).
  final bool reversed;

  /// The master length the take was laid down against when that is not the
  /// rig's recorded one (#1179); 0 on the recorded master. Imported with the
  /// take, so it reads at its own ratio.
  final int spanFrames;

  /// The lap the take was played on (#854): imported with the take, so the
  /// commit places it there against the others rather than on lap 0.
  final int anchorLap;

  /// The saved pitch in semitones, installed before Session commit (#1179).
  final int transposeSemitones;

  /// The track's lanes, each with its own audio, routing, and mix. Lane 0 is
  /// first — it is the primary import that resets the track's undo state.
  final List<SessionRigLane> lanes;

  /// The track with [history] and its images only: those from image [first] on.
  SessionRigTrack withSteps(TrackHistory history, {required int first}) =>
      SessionRigTrack(
        channel: channel,
        fadeAmount: fadeAmount,
        reversed: reversed,
        spanFrames: spanFrames,
        anchorLap: anchorLap,
        transposeSemitones: transposeSemitones,
        lanes: [
          for (final lane in lanes)
            SessionRigLane(
              lane: lane.lane,
              layers: lane.layers.sublist(first, first + history.imageCount),
              heard: [
                if (lane.heard.isNotEmpty)
                  for (var i = 0; i < history.imageCount; i++)
                    lane.heardAt(first + i),
              ],
              volume: lane.volume,
              muted: lane.muted,
              outputMask: lane.outputMask,
              inputChannel: lane.inputChannel,
              pan: lane.pan,
              balance: lane.balance,
              recordedInput: lane.recordedInput,
              history: history,
            ),
        ],
      );
}

/// One hardware input's live-monitor configuration inside a [SessionRig] —
/// the Input stage of the four-stage FX model.
@immutable
class SessionRigMonitor {
  /// Creates a [SessionRigMonitor].
  const new({
    required this.input,
    required this.mode,
    required this.outputMask,
    required this.volume,
    required this.muted,
    required this.effects,
    this.chainEnabled = true,
  });

  /// Hardware input index.
  final int input;

  /// What the session asks this input's monitor to do.
  final MonitorMode mode;

  /// Bitmask of output channels the monitor plays to.
  final int outputMask;

  /// Monitor output gain from silence to unity (0–100%).
  final double volume;

  /// Whether the monitor is muted.
  final bool muted;

  /// The monitor's effect chain (empty = the clean/dry path).
  final List<TrackEffect> effects;

  /// Whether the monitor's WHOLE chain is engaged (R15). `true` for a
  /// v4-or-earlier manifest — migration defaults every level to enabled.
  final bool chainEnabled;
}

/// The outputs a monitor plays to until it is given others.
const int kDefaultMonitorOutputMask = 0x3;

/// Everything a saved session defines, expressed in looper-domain types.
///
/// The bloc layer builds this from a decoded session manifest and hands it to
/// `LooperRepository.applySession` — the ONE session-apply path — so the
/// repositories stay decoupled (a repository never imports a repository).
/// Chains the rig does NOT define are explicitly reset on apply: a legacy
/// manifest with no chains loads as "all chains cleared", never "whatever was
/// lying around".
///
/// Every one of the four FX stages travels here as a decoded
/// [FxChainEnvelope] — entries plus the chain-enabled flag plus (for the Loop
/// stage) inheritance provenance — because those flags live INSIDE the
/// manifest's opaque chain string, not in manifest fields of their own (R15).
/// The Input stage is the exception in shape only: a monitor already carries
/// routing/mix, so its chain rides [SessionRigMonitor.effects] +
/// [SessionRigMonitor.chainEnabled] rather than a nested envelope.
///
/// A transient apply-time DTO (built once from a decoded bundle, consumed once
/// by `LooperRepository.applySession`); it is immutable but carries no value
/// equality by design — it is never compared, only applied.
@immutable
class SessionRig {
  /// Creates a [SessionRig].
  const new({
    this.baseLengthFrames = 0,
    this.tracks = const [],
    this.laneChains = const {},
    this.trackChains = const {},
    this.outputChains = const {},
    this.allTracksChain = const FxChainEnvelope(),
    this.monitors = const [],
    this.looperMode = LooperMode.multi,
    this.primaryTrack = -1,
    this.rhythmTracks = const {0},
    this.recordTiming = RecordTiming.immediately,
    this.overdubDecay = 0,
    this.defaultOneShot = false,
    this.defaultLengthPresetBars = 0,
    this.trackRecordTimingOverrides = const {},
    this.trackOverdubDecayOverrides = const {},
    this.trackOneShotOverrides = const {},
    this.trackLengthPresetOverrides = const {},
    this.loopBars = 0,
    this.loopBeats,
    this.tempoBpm = 0,
    this.tempoSource = TempoSource.none,
    this.tsNum = 4,
    this.tsDen = 4,
    this.syncTempo = true,
    this.quantizeDiv = GridDivision.off,
    this.clickMode = ClickMode.off,
    this.clickMask = 0,
    this.clickVolume = 1,
    this.countInBars = 0,
    this.recDub = false,
    this.autoRecord = false,
    this.inputPans = const {},
    this.laneInputs = const {},
    this.laneOutputs = const {},
    this.laneCounts = const {},
    this.trackLevels = const {},
    this.trackPans = const {},
    this.outputSetup = const OutputSetup(),
    this.recordedTempoBpm = 0,
    this.recordedLengthFrames = 0,
    this.defaultFollowTempo = true,
    this.trackFollowTempoOverrides = const {},
    this.defaultPitchMode = PitchMode.unchanged,
    this.trackPitchModeOverrides = const {},
    this.defaultLoopQuantize = LoopQuantize.off,
    this.trackLoopQuantizeOverrides = const {},
    this.trackMonitorThrough = const {},
    this.speed = SpeedFactor.normal,
    this.transposeBypass = false,
    this.loopQuantizeBypass = false,
  });

  /// The tempo the takes were laid down at and the master length it
  /// measured (#1179); 0/0 when the takes are at [tempoBpm] on
  /// [baseLengthFrames]. A recall commits at this pair and retimes to
  /// [tempoBpm].
  final double recordedTempoBpm;

  /// See [recordedTempoBpm].
  final int recordedLengthFrames;

  /// The Follow tempo default every track inherits (#1179).
  final bool defaultFollowTempo;

  /// Explicit Follow tempo choices; missing tracks inherit.
  final Map<int, bool> trackFollowTempoOverrides;

  /// The Pitch default every following track inherits (#1179).
  final PitchMode defaultPitchMode;

  /// Explicit Pitch choices; missing tracks inherit.
  final Map<int, PitchMode> trackPitchModeOverrides;

  /// The Quantize setting every track inherits (SEG-306).
  final LoopQuantize defaultLoopQuantize;

  /// Explicit Quantize settings; missing tracks inherit.
  final Map<int, LoopQuantize> trackLoopQuantizeOverrides;

  /// When each track's effects are heard on the inputs it records (SEG-125);
  /// a track absent here is off.
  final Map<int, MonitorThrough> trackMonitorThrough;

  /// The speed the takes play at, set once they are in (#1179).
  final SpeedFactor speed;

  /// Whether every track plays at its recorded pitch, the saved ones kept.
  final bool transposeBypass;

  /// Whether every track plays as recorded, its Quantize setting kept
  /// (SEG-306).
  final bool loopQuantizeBypass;

  /// Whether the takes sit on a retimed master: the recall commits them at
  /// the recorded pair and retimes to [tempoBpm]. Never in Free or Song,
  /// which have no shared master to retime ([ownClocks]); a pair a take
  /// left there from before a mode switch is not applied (SEG-108).
  bool get retimed =>
      !ownClocks &&
      tracks.isNotEmpty &&
      recordedLengthFrames > 0 &&
      recordedTempoBpm > 0;

  /// Whether every take runs on its own clock (Free and Song): no shared
  /// loop, so the recall commits each take at its own length (SEG-108).
  bool get ownClocks =>
      looperMode == LooperMode.free || looperMode == LooperMode.song;

  /// Whole-track gain intent, including tracks without recorded audio.
  final Map<int, double> trackLevels;

  /// Track pan intent, including tracks without recorded audio.
  final Map<int, double> trackPans;

  /// Default recording timing, shared by tracks with no override.
  final RecordTiming recordTiming;

  /// Default decay percentage.
  final int overdubDecay;

  /// Default playback: Once when true, Loop when false.
  final bool defaultOneShot;

  /// Default length for future recordings: zero is Auto, otherwise bars.
  final int defaultLengthPresetBars;

  /// Explicit timing overrides, independent of whether a track has audio.
  final Map<int, RecordTiming> trackRecordTimingOverrides;

  /// Explicit decay overrides; missing entries inherit the default.
  final Map<int, int> trackOverdubDecayOverrides;

  /// Explicit playback overrides; custom false values are retained.
  final Map<int, bool> trackOneShotOverrides;

  /// Future recording length presets, independent of recorded audio.
  final Map<int, int> trackLengthPresetOverrides;

  /// Saved musical tempo; zero means no tempo was established.
  final double tempoBpm;

  /// Exact musical grid span; zero means no established grid, or one that
  /// is not whole bars ([loopBeats]).
  final int loopBars;

  /// Exact musical grid span in beats (denominator notes), or null when the
  /// source carries only [loopBars] (#1168).
  final int? loopBeats;

  /// The grid the engine restores, in beats: [loopBeats], else [loopBars]
  /// whole bars of [tsNum] beats.
  int get gridBeats => loopBeats ?? loopBars * tsNum;

  /// Origin of the saved musical tempo.
  final TempoSource tempoSource;

  /// Time-signature numerator.
  final int tsNum;

  /// Time-signature denominator.
  final int tsDen;

  /// Whether recorded loops follow the musical grid.
  final bool syncTempo;

  /// Grid subdivision retained even when quantization is disabled.
  final GridDivision quantizeDiv;

  /// Click playback condition.
  final ClickMode clickMode;

  /// Click destination channel mask.
  final int clickMask;

  /// Click gain.
  final double clickVolume;

  /// Count-in bars; exclusive with sound-activated start.
  final int countInBars;

  /// Whether completing a take enters overdub.
  final bool recDub;

  /// Whether an armed take waits for sound.
  final bool autoRecord;

  /// The pan of each mono input: where its live monitor sits, and its next
  /// take. Trims and pairs describe what is plugged in, so they are the
  /// console's and no session carries them (SEG-204).
  final Map<int, double> inputPans;

  /// Content-independent future source assignments, including empty tracks.
  final Map<(int, int), int> laneInputs;

  /// Content-independent playback routes, including future lane slots.
  final Map<(int, int), int> laneOutputs;

  /// Active source lane counts, including tracks without captured PCM.
  final Map<int, int> laneCounts;

  /// The output setup the session was saved with (slice 3b): every
  /// destination's level, mute, Stereo/Mono and balance. Restored on apply.
  final OutputSetup outputSetup;

  /// The base (master) loop length in frames; `0` for an empty session.
  final int baseLengthFrames;

  /// The tracks holding audio, with their restored mix.
  final List<SessionRigTrack> tracks;

  /// Every Loop-stage (per-lane) chain the session defines, keyed by
  /// `(channel, lane)`. Chains exist independently of audio, so keys may
  /// reference tracks with no [tracks] entry.
  final Map<(int, int), FxChainEnvelope> laneChains;

  /// Every Track-stage (per-track stereo bus) chain the session defines, keyed
  /// by track channel. Empty for a v4-or-earlier manifest, which could not
  /// describe this stage — and an absent channel is RESET on apply, not left
  /// carrying the previous session's bus chain (R17).
  final Map<int, FxChainEnvelope> trackChains;

  /// Every output destination's post-sum chain the session defines, keyed by
  /// bus (slice 3f). An absent destination is RESET on apply rather than left
  /// carrying the previous session's chain, like [trackChains].
  final Map<int, FxChainEnvelope> outputChains;

  /// The session's single All tracks recorded-mix chain (slice 3e); the empty
  /// enabled envelope when it defines none (every v7-or-earlier manifest).
  final FxChainEnvelope allTracksChain;

  /// The per-input live monitors (Input stage) the session defines.
  final List<SessionRigMonitor> monitors;

  /// The session's looper mode (schema v4, B5c). Restored unconditionally on
  /// apply, like [baseLengthFrames] — a session with no tracks still carries a
  /// mode choice.
  final LooperMode looperMode;

  /// The session's crowned primary track (D18), or `-1` when the session
  /// saved none. Pushed as the explicit crown on apply; a session without one
  /// gets the engine's own crown (its lowest recorded track) once the import
  /// commits.
  final int primaryTrack;

  /// Band's rhythm tracks (SEG-203).
  final Set<int> rhythmTracks;

  /// [monitors] on a console with the pairs of [consoleInputs], as
  /// [monitorsInPairs] has them. The session may have been saved without the
  /// pair.
  List<SessionRigMonitor> monitorsFor(InputSetup consoleInputs) => [
    for (final monitor in monitorsInPairs({
      for (final monitor in monitors)
        monitor.input: InputMonitor(
          input: monitor.input,
          mode: monitor.mode,
          outputMask: monitor.outputMask,
          volume: monitor.volume,
          muted: monitor.muted,
          effects: monitor.effects,
          chainEnabled: monitor.chainEnabled,
        ),
    }, consoleInputs.pairs.keys).values)
      SessionRigMonitor(
        input: monitor.input,
        mode: monitor.mode,
        outputMask: monitor.outputMask,
        volume: monitor.volume,
        muted: monitor.muted,
        effects: monitor.effects,
        chainEnabled: monitor.chainEnabled,
      ),
  ];
}
