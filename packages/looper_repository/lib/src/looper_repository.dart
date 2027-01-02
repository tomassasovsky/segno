import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audio_values/audio_values.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/src/clock_outputs.dart';
import 'package:looper_repository/src/engine_contract.dart';
import 'package:looper_repository/src/models/audio_apply_result.dart';
import 'package:looper_repository/src/models/audio_config.dart';
import 'package:looper_repository/src/models/bounce.dart';
import 'package:looper_repository/src/models/callback_window.dart';
import 'package:looper_repository/src/models/clock_sync.dart';
import 'package:looper_repository/src/models/engine_reopened.dart';
import 'package:looper_repository/src/models/engine_status.dart';
import 'package:looper_repository/src/models/fx_address.dart';
import 'package:looper_repository/src/models/fx_chain_envelope.dart';
import 'package:looper_repository/src/models/fx_chain_group.dart';
import 'package:looper_repository/src/models/fx_cost.dart';
import 'package:looper_repository/src/models/fx_module_build.dart';
import 'package:looper_repository/src/models/fx_reach.dart';
import 'package:looper_repository/src/models/fx_slot_ids.dart';
import 'package:looper_repository/src/models/input_monitor.dart';
import 'package:looper_repository/src/models/input_setup.dart';
import 'package:looper_repository/src/models/interface_inputs.dart';
import 'package:looper_repository/src/models/lane.dart';
import 'package:looper_repository/src/models/latency_result.dart';
import 'package:looper_repository/src/models/live_source.dart';
import 'package:looper_repository/src/models/loop_note.dart';
import 'package:looper_repository/src/models/looper_mode_mismatch.dart';
import 'package:looper_repository/src/models/looper_state.dart';
import 'package:looper_repository/src/models/looper_values.dart';
import 'package:looper_repository/src/models/meter_levels.dart';
import 'package:looper_repository/src/models/mix_settings_snapshot.dart';
import 'package:looper_repository/src/models/output_setup.dart';
import 'package:looper_repository/src/models/playhead.dart';
import 'package:looper_repository/src/models/plugin_descriptor.dart'
    show PluginDescriptor, PluginParamInfo, pluginParamInfoFromEngine;
import 'package:looper_repository/src/models/selected_render.dart';
import 'package:looper_repository/src/models/session_rig.dart';
import 'package:looper_repository/src/models/track.dart';
import 'package:looper_repository/src/models/track_effect.dart';
import 'package:looper_repository/src/models/track_import.dart';
import 'package:looper_repository/src/models/transport_state.dart';
import 'package:looper_repository/src/models/tuner_reading.dart';
import 'package:looper_repository/src/plugin_catalog.dart';
import 'package:looper_repository/src/render_job.dart';
import 'package:looper_repository/src/session_fit.dart';
import 'package:looper_repository/src/settings_receipt.dart';
import 'package:meta/meta.dart';
import 'package:segno_engine/segno_engine.dart'
    hide
        AudioDevice,
        BuiltInEffect,
        CallbackWindowStats,
        ClickMode,
        ClockLossPolicy,
        ClockState,
        EngineConfig,
        EngineResult,
        FadeImage,
        FxChannelInput,
        FxChannelOutput,
        FxChannels,
        FxParamCurve,
        FxParamInfo,
        FxParamUnit,
        FxPlacement,
        GridDivision,
        HistoryEntry,
        HistoryKind,
        LaneCacheState,
        LatencyState,
        LengthEdit,
        LoopQuantize,
        LoopQuantizeNote,
        LoopQuantizeState,
        LoopbackInfo,
        LoopbackKind,
        LooperMode,
        LooperModeGate,
        MonitorThrough,
        PendingLaunchAction,
        PitchMode,
        PluginDescriptor,
        PluginEffect,
        PluginParamInfo,
        PluginRef,
        RecordStartEditKind,
        RecordTiming,
        ReopenOutcome,
        SpeedFactor,
        TempoFollowState,
        TempoSource,
        TrackEffect,
        TrackEffectType,
        TrackHistory,
        TrackState,
        TrackStop,
        TrackWait,
        TransposePitch,
        encodeTrackEffects,
        fxPreCount,
        kInputTrimStepDb,
        kInstrumentSourceBase,
        kMaxChannels,
        kMaxClockOffsetMs,
        kMaxInputTrimDb,
        kMaxLanes,
        kMaxOutputBuses,
        kMaxSources,
        kMaxTracks,
        kMinInputTrimDb,
        kTrackEffectMax;
import 'package:segno_engine/segno_engine.dart'
    as engine
    show ClockState, EngineResult, TrackState;

part 'looper_bounce.dart';
part 'looper_import.dart';

/// The history action the player requested.
enum RecoveryAction {
  /// Recover the previous edit.
  undo,

  /// Reapply the last undone edit.
  redo,
}

/// A recovery refused before changing the current session.
class RecoveryRefusal {
  /// Creates a refusal for the requested [action].
  const new({required this.action, required this.result});

  /// The requested direction through history.
  final RecoveryAction action;

  /// Whether the recording does not fit, an earlier command is pending, or a
  /// newer edit on another track of a Bounce has to be undone first.
  final EngineResult result;
}

class _TimingIntent {
  new(
    this.defaultTiming,
    this.rememberedDivision,
    Map<int, RecordTiming> overrides,
  ) : overrides = Map.unmodifiable(overrides);
  final RecordTiming defaultTiming;
  final GridDivision rememberedDivision;
  final Map<int, RecordTiming> overrides;
}

class _LengthIntent {
  new(this.defaultBars, Map<int, int> overrides, this.mode)
    : overrides = Map.unmodifiable(overrides);
  final int defaultBars;
  final Map<int, int> overrides;
  final LooperMode mode;

  _LengthIntent withMode(LooperMode next) =>
      _LengthIntent(defaultBars, overrides, next);
}

/// The Click stage's linear gain ceiling; unity is half of its travel.
const double kMaxClickGain = 2;

/// Where the rig's history stood at the last undoable clear (#1707): the
/// newest edit then filed on any track ([TrackSnapshot.historySeq]), the
/// tracks that were empty or recording a first take, and the tracks a Clear
/// all was refused on.
typedef _ClearMark = ({int seq, Set<int> empty, Set<int> refused});

/// A free first take that closed on its own beat (SEG-226): the track, and
/// whether the first Undo returns the take as it was pressed.
typedef TakeSnap = ({int channel, bool undoKeepsPress});

/// Owns the [AudioEngine] and is the single source of looper truth.
///
/// Polls the engine snapshot on a ticker, projects it into a [LooperState], and
/// publishes distinct states on [looperState]. Looper commands are forwarded to
/// the engine. The bloc layer depends on this repository, never on the engine.
class LooperRepository {
  /// Creates a [LooperRepository] driving [_engine].
  ///
  /// [_ticker] drives snapshot polling; when omitted a periodic stream at
  /// [_pollInterval] (~60 Hz) is used. Injecting a ticker makes tests
  /// deterministic. [_engineSnapshots] receives every snapshot the poll
  /// reads, for the owners of other engine state (the instruments, #1197), so
  /// the engine is read once per poll; the composition root wires it, and
  /// [dispose] closes it. It receives snapshots only while [looperState] is
  /// listened to, as the poll runs then. [midiOutputs] lists the open MIDI
  /// outputs [setClockOutputs] sends on; without it nothing is sent.
  /// [_decoder] reads the files [importIntoTrack] loads.
  new({
    required this._engine,
    this._decoder,
    this._ticker,
    this._engineSnapshots,
    this._pollInterval = const Duration(milliseconds: 16),
    this._reconnectTicker,
    this._reconnectInterval = const Duration(seconds: 1),
    this._renderPollInterval = const Duration(milliseconds: 16),
    this._renderFreezeTimeout = const Duration(seconds: 2),
    OpenMidiOutputs? midiOutputs,
  }) {
    if (midiOutputs != null) {
      _clockOutputs = ClockOutputs(engine: _engine, open: midiOutputs);
    }
    _controller = StreamController<LooperState>.broadcast(
      onListen: _startPolling,
      onCancel: _stopPolling,
    );
  }

  final AudioEngine _engine;
  final AudioDecoder? _decoder;
  final Stream<void>? _ticker;
  Duration _pollInterval;
  final Duration _renderPollInterval;
  final Duration _renderFreezeTimeout;

  /// The shared-recipe render this repository started last (#1202).
  RenderJob? _renderJob;

  /// The tracks of the Bounce, or Bounce Undo or Redo, on its way to the
  /// engine: the destination first, then the sources it clears. Until the
  /// engine answers they take no edit, Record press or history step.
  Set<int> get _bounceTracks => _bounceHeld;
  set _bounceTracks(Set<int> tracks) {
    _bounceHeld = tracks;
    if (tracks.isNotEmpty) {
      _bounceDone ??= Completer<void>();
    } else {
      _bounceDone?.complete();
      _bounceDone = null;
    }
  }

  Set<int> _bounceHeld = const {};

  /// Completes when those tracks are let go.
  Completer<void>? _bounceDone;

  /// Whether the Bounce holding [_bounceTracks] is with the engine.
  bool _bounceSent = false;

  /// The render whose result is on its way in, for its owner to cancel.
  RenderJob? _bounceJob;

  /// What the player did to those tracks meanwhile, for when it has ended.
  final List<void Function()> _afterBounce = [];

  /// The mutes among them, by track and lane.
  final Map<(int, int), bool> _mutesAfterBounce = {};

  /// Waits for a Bounce on its way in, but no longer than one may take: a
  /// device that stopped answering never lets it go.
  Future<void> settleBounce() =>
      _bounceDone?.future.timeout(_bounceTimeout, onTimeout: () {}) ??
      Future.syncValue(null);

  /// What each destination held before its Bounces and imports, newest last,
  /// and what it held before their Undos: the part the engine does not give
  /// back.
  final Map<int, List<_BounceStep>> _bounceUndo = {};
  final Map<int, List<_BounceStep>> _bounceRedo = {};

  /// The Bounces in place and the undone ones, each newest last.
  final List<BounceRecord> _bouncesIn = [];
  final List<BounceRecord> _bouncesOut = [];

  void _forgetBounces() {
    _bounceUndo.clear();
    _bounceRedo.clear();
    _bouncesIn.clear();
    _bouncesOut.clear();
  }

  /// Counts the tracks Bounces, and Bounce Redos, have cleared as sources.
  int get bounceRevision => _bounceRevision;
  int _bounceRevision = 0;

  /// [bounceRevision] as a Bounce last cleared each track.
  final Map<int, int> _bounceCleared = {};

  /// Whether a Record press on track [channel], begun when [bounceRevision]
  /// was [pressedAt], comes too late: a Bounce has cleared the track since,
  /// and the take would start over what the Undo gives back. Reported on
  /// [recordRefusals].
  bool refuseRecordAfterBounce(int channel, {required int pressedAt}) {
    if ((_bounceCleared[channel] ?? 0) <= pressedAt) return false;
    // The newest press is the one that counts, a refused one included.
    _waitingRecord = null;
    _refusalNotices++;
    if (!_recordRefusals.isClosed) _recordRefusals.add(channel);
    return true;
  }

  /// How long a Bounce may take to go in: it waits up to 8 seconds for the
  /// effect tails of the track it replaces.
  static const _bounceTimeout = Duration(seconds: 10);

  final StreamSink<EngineSnapshot>? _engineSnapshots;

  final _meterLevels = StreamController<MeterLevels>.broadcast();
  MeterLevels _meters = const MeterLevels();

  /// The engine's live levels, published on the poll whenever they change
  /// (#1301). Kept out of [looperState]: levels move on every poll while any
  /// signal flows, an input's noise floor included, and inside the state they
  /// rebuilt every surface 60 times a second at idle. Only meters follow this.
  /// Emits only while [looperState] is listened to, as the poll runs then.
  Stream<MeterLevels> get meterLevels => _meterLevels.stream;

  /// The levels from the most recent poll.
  MeterLevels get meters => _meters;

  final _playheads = StreamController<Playhead>.broadcast();
  Playhead _playhead = const Playhead();

  /// Each track's playhead, published on the poll whenever it moves (#1563).
  /// Kept out of [looperState] for the reason levels are: a playing track's
  /// position moves on every poll, and inside the state it re-ran every
  /// listener of the state at the poll rate for as long as a loop played.
  /// Only what draws a playhead follows this. Emits only while [looperState]
  /// is listened to, as the poll runs then.
  Stream<Playhead> get playheads => _playheads.stream;

  /// The playhead from the most recent poll, or read from the engine while
  /// nothing polls, the way [lastState] is.
  Playhead get playhead =>
      _isPolling ? _playhead : _playheadOf(_engine.snapshot());

  Playhead _playheadOf(EngineSnapshot s) {
    // A session import keeps the public tracks empty until it commits.
    final importing = _importTracks;
    return Playhead(
      loop: importing == null && s.masterLengthFrames > 0
          ? s.masterPositionFrames / s.masterLengthFrames
          : 0,
      tracks: [
        if (importing != null)
          for (final _ in importing) 0
        else
          for (final track in s.tracks) _progressOf(track, s),
      ],
      captures: [
        if (importing != null)
          for (final _ in importing) TakeCapture.none
        else
          for (final track in s.tracks) _captureOf(track, s),
      ],
      tempoEstimateBpm: s.tempoEstimateBpm,
      tempoConfidence: s.tempoConfidence,
      tempoEstimateTrack: s.tempoEstimateTrack,
    );
  }

  void _publishPlayhead(EngineSnapshot s) {
    final next = _playheadOf(s);
    if (next == _playhead) return;
    _playhead = next;
    _playheads.add(next);
  }

  /// [track]'s position as a share of its length ([Playhead.tracks]).
  ///
  /// A take over a running master loop reads the loop's position: the
  /// engine writes it at the master's phase (its write head is the master
  /// position plus whole laps), so a take begun mid-loop shows where the
  /// loop is rather than counting from its press. With no target (Sync,
  /// Band) it can run past one loop: it is then its place in 2, 4 or 8 loops,
  /// the span its waveform has (SEG-202). Free and Song keep no
  /// master, so their takes, and a first take defining the loop, read the
  /// share of the take's target, `0` with none (#1936).
  static double _progressOf(TrackSnapshot track, EngineSnapshot s) {
    if (track.state == engine.TrackState.recording) {
      final capture = _captureOf(track, s);
      final span = capture.spanFrames;
      return span > 0 ? (capture.placeFrames % span) / span : capture.progress;
    }
    return track.lengthFrames > 0
        ? (track.positionFrames / track.lengthFrames).clamp(0.0, 1.0)
        : 0;
  }

  /// [track]'s take in flight ([Playhead.captures]).
  static TakeCapture _captureOf(TrackSnapshot track, EngineSnapshot s) =>
      track.state == engine.TrackState.recording
      ? TakeCapture(
          frames: track.captureFrames,
          targetFrames: track.captureTargetFrames,
          vizPoints: track.captureVizPoints,
          loopFrames: s.masterLengthFrames,
          placeFrames: s.masterLengthFrames > 0 ? track.positionFrames : 0,
        )
      : TakeCapture.none;

  void _publishMeters(EngineSnapshot s) {
    final next = MeterLevels(
      outputPeak: s.outputPeak,
      inputPeaks: s.inputPeaks,
      monitorPeaks: s.monitorPeaks,
      outputPeaks: s.outputPeaks,
      tracks: [
        for (final track in s.tracks)
          TrackLevels(
            peak: track.peak,
            peakL: track.peakL,
            peakR: track.peakR,
            input: _trackInputPeak(track, s.inputPeaks),
          ),
      ],
    );
    if (next == _meters) return;
    _meters = next;
    _meterLevels.add(next);
  }

  /// The loudest input [track]'s lanes record from, after each input's trim
  /// (#1936). [inputPeaks] are the raw peaks the engine reports; the capture
  /// multiplies each input by its trim before it reaches a lane, so the level
  /// shown is the level recorded.
  double _trackInputPeak(TrackSnapshot track, List<double> inputPeaks) {
    var loudest = 0.0;
    for (final lane in track.lanes) {
      final input = lane.inputChannel;
      if (input < 0 || input >= inputPeaks.length) continue;
      final level =
          inputPeaks[input] * inputTrimGainOfDb(_inputSetup.trimDbOf(input));
      if (level > loudest) loudest = level;
    }
    return loudest;
  }

  /// Fired when the repository changes a lane's chain or resets a remembered
  /// true mute on its own initiative. The bloc persists the resulting lane
  /// envelope, including mute, so a take's state survives a restart.
  ///
  /// UI-driven structural chain edits do NOT fire this: the bloc already
  /// persists those at the edit, and the bloc is the single settings writer for
  /// chains, so double-writing is avoided. One listener (the looper bloc); a
  /// later subscriber replaces it.
  void Function(int channel, int lane)? onLaneChainChanged;

  /// Fired when a Bounce, or its Undo or Redo, changed a track's own chain,
  /// for the same listener and the same reason as [onLaneChainChanged].
  void Function(int channel)? onTrackChainChanged;

  /// Fired when a Bounce, or its Undo or Redo, gave its track another level,
  /// pan, lanes and routes. The owner of the saved mix saves it, and rebuilds
  /// an edit it made from the mix before.
  void Function(int channel)? onMixAdopted;

  /// The plugin scan catalog over this repository's engine (lazily created so
  /// the scan thread only spins up when something asks for plugins). The
  /// `appVersion` cache key is a placeholder until part 7 persists the cache.
  late final PluginCatalog pluginCatalog = PluginCatalog(
    engine: _engine,
    appVersion: '0.0.0',
  );
  final Stream<void>? _reconnectTicker;
  final Duration _reconnectInterval;
  late final StreamController<LooperState> _controller;

  /// Broadcasts the input whose monitor-owned state a caller just changed.
  final StreamController<int> _monitorChanges =
      StreamController<int>.broadcast();

  /// Broadcasts the input whose monitor chain just took a PARAMETER write,
  /// throttled to [monitorParamAnnounceInterval] — see [monitorParamChanges].
  final StreamController<int> _monitorParamChanges =
      StreamController<int>.broadcast();

  /// A later device start has replayed its accepted FX recipes to the callback.
  /// Settings writers use only their own pending edit targets when it fires.
  final StreamController<({int mixGeneration, int sessionRevision})>
  _fxReplayConfirmed = StreamController.broadcast();

  /// Never emitted by the first start: a cold boot must read its saved chains
  /// before it can write any of them back.
  Stream<({int mixGeneration, int sessionRevision})> get fxReplayConfirmed =>
      _fxReplayConfirmed.stream;

  /// Per-input open throttle windows for [_monitorParamChanged]: while an
  /// input's timer runs, further param writes only mark it dirty.
  final Map<int, Timer> _paramAnnounceWindows = {};

  /// Inputs written again inside their open window; each gets one trailing
  /// announce when the window closes, so a sweep's LAST value always lands.
  final Set<int> _paramAnnounceDirty = {};
  StreamSubscription<void>? _tickerSub;
  Timer? _pollTimer;
  LooperState? _last;

  // Native session import stages PCM/history while tracks remain EMPTY. Keep
  // the cleared public vector until callback commit or acknowledged cleanup.
  List<Track>? _importTracks;
  int? _applyingSessionRevision;

  bool get _sessionAudioReserved =>
      _applyingSessionRevision != null ||
      _importTracks != null ||
      _sessionBootStartBlocked;

  /// Whether a transport press is refused right now: a Session holds the
  /// audio ([_sessionAudioReserved]), the device still warms up (#1533),
  /// when a take would be recorded with the warm-up buffer's offset and
  /// heard only once the player's own config opens, or the record offset of
  /// what just opened is still owed (#1541).
  bool get _transportReserved =>
      _sessionAudioReserved || _warmUpTarget != null || _offsetOwed;

  /// The config the device last opened: during a warm-up, the warm-up
  /// variant of [_warmUpTarget].
  EngineConfig? _lastEngineConfig;

  /// The player's config while the device runs its warm-up variant
  /// ([EngineConfig.warmUp], #1533), or `null` when what runs is the
  /// player's own. While set, the engine's master gain is held at 0 (every
  /// output silent; the remembered [_masterGain] is untouched) and the
  /// transport is closed ([_transportReserved]). Set by a warm start
  /// ([startEngine] with `warmUp`) and by every reconnect; cleared by any
  /// other successful open, by [finishWarmUp] and by [stopEngine].
  EngineConfig? _warmUpTarget;

  /// The record offset of what just opened is owed (#1541): after the
  /// warm-up switch ([finishWarmUp]), after an [applyAudioConfig] that
  /// opened a config, and after a [startEngine] with `warmUp` that needed
  /// none. The opened device, rate and buffer may have no saved offset yet,
  /// which the audio setup then measures. Until [setRecordOffset] sets it,
  /// the transport is closed and the master gain held at 0, as during a
  /// warm-up ([EngineStatus.recordOffsetOwed]).
  bool _offsetOwed = false;

  /// The player's config a warm-up switch was refused (#1533). A returning
  /// interface warms up for it again instead of reopening the warm-up config
  /// that ran in its place; any other open forgets it.
  EngineConfig? _refusedTarget;

  /// The last reconnect's verdict on the recorded loops, projected onto
  /// [EngineStatus.reopen]. `null` from a deliberate [startEngine] on, and
  /// from the moment a NEW device loss is observed: a verdict belongs to the
  /// reopen that produced it, never to a later return the engine handles by
  /// itself (a reroute or interruption the backend absorbs without a reopen).
  EngineReopened? _lastReopen;

  /// The last reopen's rig replay was refused and rolled back through
  /// [stopEngine], so no device return will ever show its verdict. The next
  /// successful [startEngine] carries it instead of clearing it, so the
  /// player is still told what happened to the loops (rule 3: no silent
  /// changes). One start only; the one after clears as usual.
  bool _reopenVerdictPending = false;

  /// Whether the user intends the engine to be running (set on a successful
  /// [startEngine], cleared on [stopEngine]). The reconnect supervisor only
  /// recovers a device the user did not deliberately stop.
  bool _intendRunning = false;

  /// Single-flight scan behind both recoveries: started the first time a
  /// restored chain surfaces a plugin that cannot be resolved — unavailable
  /// on a lane or a monitor ([_recoverUnavailablePlugins]), unnamed on a bus
  /// ([_recoverUnavailablePlugins]) — then reused so the plugin dirs are
  /// scanned at most once per session.
  ///
  /// The bus recovery runs whether or not the engine is running, so this can
  /// first be set with it stopped. Scanning does not touch the device.
  Future<List<PluginDescriptor>>? _restoredPluginScan;

  /// The accepted quantize-recording state, re-applied to the engine on every
  /// successful (re)start so it survives device changes and reconnects.
  bool get _quantize => _timing.live.defaultTiming.quantize;

  /// Accepted per-track record timing overrides (absent => follow the
  /// default). Re-applied on every successful (re)start.
  Map<int, RecordTiming> get _trackRecordTiming => _timing.live.overrides;

  /// The default overdub decay in percent and the per-track overrides
  /// (absent => follow the default). Remembered and re-applied on every
  /// successful (re)start; the engine takes them as feedback coefficients
  /// ([feedbackOfDecay]).
  int _overdubDecay = 0;
  final Map<int, int> _trackOverdubDecay = {};
  int _restartOverdubDecay = 0;
  final Map<int, int> _restartTrackOverdubDecay = {};

  /// Durable default and override membership to replay after device
  /// replacement.
  ({int defaultPercent, Map<int, int> trackOverrides}) get decayRestartIntent =>
      (
        defaultPercent: _restartOverdubDecay,
        trackOverrides: Map.unmodifiable(_restartTrackOverdubDecay),
      );

  /// Projects authored Released values without changing current audible decay.
  void setDecayRestartIntent({
    required int defaultPercent,
    required Map<int, int> trackOverrides,
  }) {
    if (defaultPercent < 0 ||
        defaultPercent > 100 ||
        trackOverrides.entries.any(
          (e) => e.key < 0 || e.key >= 8 || e.value < 0 || e.value > 100,
        )) {
      throw ArgumentError('Invalid durable decay intent');
    }
    _restartOverdubDecay = defaultPercent;
    _restartTrackOverdubDecay
      ..clear()
      ..addAll(trackOverrides);
  }

  late final _oneShot = SettingsReceipt<_OneShotIntent>(
    _OneShotIntent(const {}, defaultValue: false),
    send: _sendOneShot,
    running: () => _intendRunning,
    publish: () => _reproject(forcePublication: true),
  );

  /// An uncertain receipt owes its Released vector until Retry or restart.
  bool get oneShotRecoveryRequired => _oneShot.recoveryRequired;

  /// Durable membership for engine restart and named session capture.
  ({bool defaultOneShot, Map<int, bool> trackOverrides})
  get oneShotRestartIntent => (
    defaultOneShot: _oneShot.restart.defaultValue,
    trackOverrides: _oneShot.restart.overrides,
  );

  /// Playback refusals and autonomous restart uncertainty.
  Stream<EngineResult> get oneShotFailures => _oneShot.failures;

  /// Follow tempo and Pitch (#1179 Audio & tempo follow): Loop settings
  /// with the inherit grammar, a default every track inherits and per-track
  /// overrides, each a callback-confirmed vector like One Shot.
  late final _followTempo = SettingsReceipt<_InheritIntent<bool>>(
    _InheritIntent(const {}, defaultValue: false),
    send: (intent) => _sendInherit(
      intent,
      published: (s) =>
          (s.followTempo, [for (final t in s.tracks) t.followTempoOverride]),
      post: (channel, value) =>
          _engine.setFollowTempo(channel: channel, follow: value),
    ),
    running: () => _intendRunning,
    publish: () => _reproject(forcePublication: true),
  );
  late final _pitchMode = SettingsReceipt<_InheritIntent<PitchMode>>(
    _InheritIntent(const {}, defaultValue: PitchMode.unchanged),
    send: (intent) => _sendInherit(
      intent,
      published: (s) => (
        s.pitchMode.toRepo,
        [for (final t in s.tracks) t.pitchModeOverride?.toRepo],
      ),
      post: (channel, value) =>
          _engine.setPitchMode(channel: channel, mode: value?.toEngine),
    ),
    running: () => _intendRunning,
    publish: () => _reproject(forcePublication: true),
  );

  /// Quantize (SEG-306), with the same grammar.
  late final _loopQuantize = SettingsReceipt<_InheritIntent<LoopQuantize>>(
    _InheritIntent(const {}, defaultValue: LoopQuantize.off),
    send: (intent) => _sendInherit(
      intent,
      published: (s) => (
        s.loopQuantize.toRepo,
        [for (final t in s.tracks) t.loopQuantizeOverride?.toRepo],
      ),
      post: (channel, value) =>
          _engine.setLoopQuantize(channel: channel, value: value?.toEngine),
    ),
    running: () => _intendRunning,
    publish: () => _reproject(forcePublication: true),
  );

  /// The global rec/dub and auto-record (sound-activated) flags. Both
  /// re-applied on every (re)start.
  bool _recDub = false;

  /// Whether a free first take's close snaps to its own beat (SEG-226).
  /// Re-applied on every (re)start.
  bool _takeSnap = false;
  late final _recordStart =
      SettingsReceipt<({int countInBars, bool soundStart})>(
        (countInBars: 0, soundStart: false),
        send: _sendRecordStart,
        running: () => _intendRunning,
        publish: () => _reproject(forcePublication: true),
      );
  // The native edit kind of the request being sent; replays restore.
  RecordStartEditKind _recordStartEdit = RecordStartEditKind.restore;
  final _recordingInputRequired = StreamController<int>.broadcast();

  // Counts every refusal this repository announces on its own (a needed
  // recording input, a reversed track, a lost press, an owed mix), so a
  // caller that would otherwise say "unavailable" can tell it was said.
  int _refusalNotices = 0;

  /// The Record press that waits for [_makeWaitingRecord]: behind a command
  /// that empties its track, or for one more try of a take the engine refused
  /// ([_WaitingRecord.refused]). One track records at a time, so the newest
  /// press is the one that counts.
  _WaitingRecord? _waitingRecord;

  /// The waiting press [_makeWaitingRecord] makes now.
  _WaitingRecord? _dueRecord;
  final _recordRefusals = StreamController<int>.broadcast();
  final _memoryRefusals = StreamController<int>.broadcast();
  final _overdubRefusals = StreamController<int>.broadcast();
  final _speedRecordRefusals = StreamController<int>.broadcast();
  final _transposeRecordRefusals = StreamController<int>.broadcast();
  final _fxTakePrinted = StreamController<int>.broadcast();
  final _lengthHistoryRefusals = StreamController<int>.broadcast();
  final _lengthHistoryRefusalCounts = <int, int>{};
  final _tapTempoRefusals = StreamController<EngineResult>.broadcast();
  int? _tapTempoRefusalCount;
  final _outputFaults = StreamController<List<int>>.broadcast();
  final _outputFaultCounts = <int, int>{};
  final _takeSnaps = StreamController<TakeSnap>.broadcast();
  final _takeSnapCounts = <int, ({int snaps, int undos})>{};

  /// The desired global master output gain (`0..1`), re-applied to the engine
  /// on every successful (re)start so it survives device changes and
  /// reconnects. Unity (`1.0`) until set.
  double _masterGain = 1;

  /// The desired master peak-limiter state, re-applied to the engine on every
  /// successful (re)start (a fresh start resets the limiter to off). `final`
  /// only because nothing writes the limiter yet — it is the state the engine
  /// is actually driven with, not a constant callers may assume; see
  /// [limiterEnabled] for why it is cached at all.
  final bool _limiterEnabled = true;
  final double _limiterCeiling = 0.99;

  /// The record-latency compensation offset (frames), last set explicitly or
  /// captured from an engine measurement. Remembered and re-applied on every
  /// (re)start so a device change / reconnect keeps the round-trip compensation
  /// — a fresh start resets the engine's offset to 0. Zero (no compensation)
  /// until set or measured.
  int _recordOffset = 0;

  /// The cable measurement in flight, if any ([measureLatency]).
  _LatencyWait? _latencyWait;

  /// The last request id [measureLatency] posted.
  int _latencyRequest = 0;

  /// A request cancelled or timed out while the engine may already have
  /// resolved it: a DONE that still arrives under it is undone, so a
  /// measurement the caller gave up on never moves the offset.
  int? _abandonedLatency;

  /// The device the engine opened at the last reopen, refused or not, so a
  /// reopen refused to keep the loops can name the rate it would have run.
  int _lastOpenedRate = 0;

  /// The tuner's armed input, or `-1` when disarmed. Re-applied on every
  /// (re)start so an arm survives a reconnect under an open Tuner face; `-1`
  /// is the resting value, since the face disarms on its way out, so nothing
  /// resumes analysing behind a face nobody is looking at.
  int _tunerInput = -1;

  /// The inputs the tuner silences while armed (bit `c` = input `c`), `0`
  /// otherwise — the engine's rule, mirrored so a restart can re-send it
  /// after the arm it belongs to (#1229).
  int _tunerMuteMask = 0;

  /// Musical settings retained across device restarts and restored sessions.
  /// Explicit edits and session recall update the desired tempo. A poll that
  /// finds the engine's own tempo moved (a tap, a derived tempo that came or
  /// went) takes it over, so a reopen puts back the tempo the loops know
  /// (SEG-278); stopping the engine captures its final one.
  /// Live session saves use the engine's settled snapshot as one clock record.
  double _tempoBpm = 0;
  TempoSource _tempoSource = TempoSource.none;

  /// The tempo and source the last poll read from the engine. An edit the
  /// engine has not applied, as while the device is away, leaves them alone.
  (double, TempoSource) _polledTempo = (0, TempoSource.none);
  int _tsNum = 4;
  int _tsDen = 4;
  bool _syncTempo = true;
  GridDivision get _quantizeDiv => _timing.live.rememberedDivision;
  late final _clickMode = SettingsReceipt<ClickMode>(
    ClickMode.off,
    send: _sendClickMode,
    running: () => _intendRunning,
    publish: () => _reproject(forcePublication: true),
  );
  int _clickMask = 0;
  late final _clickVolume = SettingsReceipt<double>(
    1,
    send: _sendClickVolume,
    running: () => _intendRunning,
    publish: () => _reproject(forcePublication: true),
  );

  // ---- MIDI clock (#1228) ----

  late final _clock = SettingsReceipt<ClockSettings>(
    const ClockSettings(),
    send: _sendClock,
    running: () => _intendRunning,
    publish: () => _reproject(forcePublication: true),
    accepted: (_) => _clockUnconfirmed = false,
  );

  /// The engine may hold other clock settings than `_clock.live`: a request
  /// was dropped before its answer, or a start's was not taken.
  bool _clockUnconfirmed = false;
  ClockOutputs? _clockOutputs;
  final _sessionTempoSkipped = StreamController<double>.broadcast();

  /// The clock settings in force, or that the next start applies. Segno's own
  /// clock runs for the time a Session is loaded, so this is not what the
  /// engine reports then (`TransportState.clock`).
  ClockSettings get clockSettings => _clock.restart;

  /// Refusals the engine answered after [setClockSettings] returned.
  Stream<EngineResult> get clockSettingsFailures => _clock.failures;

  /// The tempo of each Session opened while its loops follow a MIDI clock:
  /// they play at the clock's tempo, not at this one.
  Stream<double> get sessionTempoSkipped => _sessionTempoSkipped.stream;

  /// Selects who sets the tempo. Running, the engine answers through
  /// [settleClockSettings]; stopped, the next start applies it.
  /// [EngineResult.syncLocked] when it changes the source while a track
  /// records, overdubs or is armed, or a count-in runs;
  /// [EngineResult.notReady] while a Session loads or an earlier request is
  /// unanswered.
  EngineResult setClockSettings(ClockSettings settings) {
    if (_applyingSessionRevision != null) return EngineResult.notReady;
    if (_clock.settled && _clock.recoveryRequired) {
      // Never answered, as while the device is away: this one replaces it.
      final owed = _clock.restart;
      _clock
        ..reset()
        ..adopt(_clock.live, restart: owed);
      _clockUnconfirmed = true;
    }
    final result = _clock.request(settings);
    _reproject();
    return result.isOk && _clock.settled ? _clock.lastResult : result;
  }

  /// Awaits the engine's answer to [setClockSettings].
  Future<EngineResult> settleClockSettings() => _clock.settle();

  /// Sets what each MIDI output is sent, by device id. An output that is not
  /// open is sent it once it opens. At most [kMaxClockOutputs] at once.
  void setClockOutputs(Map<String, ClockOutput> outputs) =>
      _clockOutputs?.set(outputs);

  ({EngineResult result, ReceiptCheck? check}) _sendClock(
    ClockSettings settings,
  ) {
    if (!settings.isExternal) _rememberClockTempo(_engine.snapshot());
    final sent = _engine.setClockSync(settings.toEngine);
    return (
      result: sent.result.toRepo,
      check: () {
        final clock = _engine.snapshot().clockSync;
        if (clock.receipt != sent.request) return null;
        final result = engineResultOfCode(clock.result);
        return (
          verdict: result.isOk
              ? ReceiptVerdict.accepted
              : ReceiptVerdict.refused,
          result: result,
        );
      },
    );
  }

  /// The tempo the loops have from the clock is the one a later start or
  /// reopen restores, as a manual one: an older one would relabel them.
  void _rememberClockTempo(EngineSnapshot snapshot) {
    if (snapshot.tempoSource.toRepo != TempoSource.external) return;
    _tempoBpm = snapshot.tempoBpm;
    _tempoSource = TempoSource.manual;
  }

  /// Puts back the player's source after a Session load ran on Segno's own
  /// clock, and asks again for one the engine never answered. The poll calls
  /// it too, so a request that could not be made then is made later.
  void _restoreClock() {
    if (!_intendRunning ||
        _applyingSessionRevision != null ||
        !_clock.settled) {
      return;
    }
    if (_clock.recoveryRequired) {
      if (_engine.commandsSettled) _clock.recover();
    } else if (_clockUnconfirmed || _clock.live != _clock.restart) {
      _clock.request(_clock.restart);
    }
  }

  bool _sessionBootStartBlocked = false;

  /// Whether a loaded rig still owes its complete boot settings image.
  bool get sessionBootRecoveryRequired => _sessionBootStartBlocked;

  /// Prevents restart while session boot persistence or recovery is pending.
  void blockStartForSessionBoot() => _sessionBootStartBlocked = true;

  /// Releases the session boot fence only after its image and bindings commit.
  void clearSessionBootStartBlock() => _sessionBootStartBlocked = false;

  /// The five-mode axis (B2a, D4). Remembered and re-applied on every
  /// successful (re)start, exactly like the tempo grid settings above: the
  /// native engine seeds it once in `le_engine_create` and never resets it in
  /// `le_engine_configure`, so this field only matters for re-establishing
  /// state on a genuinely fresh engine instance. Unlike [_tempoBpm], `multi`
  /// (the zero value) IS pushed on every (re)start — there is no "unset"
  /// sentinel to special-case, mirroring [_syncTempo] / [_quantizeDiv].
  /// Never reset on [clear]: the plan specifies no engine-side "revert to
  /// Multi" event, so the mode simply persists across a clear-all the same
  /// way it persists across a device restart.
  LooperMode get _looperMode => _length.live.mode;

  /// An explicit crown ([crownPrimary]) requested while the engine was not
  /// running, held until the next start pushes it; `null` when nothing is
  /// pending. The ENGINE owns the crown itself (it crowns the first completed
  /// take and clears the crown when the session empties), so unlike
  /// [_looperMode] nothing is re-applied on a later restart: a restart empties
  /// the rig, and an empty rig has no crown.
  int? _pendingCrown;

  Set<int> _rhythmTracks = const {0};

  /// Future-recording length: absent track overrides inherit the default;
  /// explicit zero is Custom Auto. Multi shares the default while retaining
  /// independent-mode overrides without applying them.
  int get _defaultLengthPreset => _length.live.defaultBars;
  Map<int, int> get _trackLengthPreset => _length.live.overrides;

  /// Whether an uncertain length receipt owes its vector until Retry or a
  /// restart lands it.
  bool get lengthRecoveryRequired => _length.recoveryRequired;

  /// Durable presets for restart and session capture, projected to Released.
  ({int defaultBars, Map<int, int> trackOverrides, LooperMode mode})
  get lengthRestartIntent => (
    defaultBars: _length.restart.defaultBars,
    trackOverrides: _length.restart.overrides,
    mode: _length.restart.mode,
  );

  /// Whether a take is capturing: a running engine with a track recording or
  /// overdubbing. A stopped engine's last snapshot never locks a setting.
  /// Armed and counting-in tracks do not lock.
  bool get captureLocked =>
      _intendRunning &&
      _engine.snapshot().tracks.any(
        (track) =>
            track.state == engine.TrackState.recording ||
            track.state == engine.TrackState.overdubbing,
      );

  /// Capture locks Record length; see [captureLocked].
  bool get recordLengthCaptureLocked => captureLocked;

  static int _clampPresetBars(int bars) => bars.clamp(0, 64);

  int _effectiveLengthPreset(int channel) => _looperMode == LooperMode.multi
      ? _defaultLengthPreset
      : _trackLengthPreset[channel] ?? _defaultLengthPreset;

  List<int> _lengthPresetsFor(
    LooperMode mode, {
    int? defaultBars,
    Map<int, int>? overrides,
  }) {
    final inherited = defaultBars ?? _defaultLengthPreset;
    final custom = overrides ?? _trackLengthPreset;
    return [
      for (var channel = 0; channel < 8; channel++)
        if (mode == LooperMode.multi)
          inherited
        else
          custom[channel] ?? inherited,
    ];
  }

  late final _mix =
      SettingsReceipt<_MixIntent>(
          _mixIntent(),
          send: _sendMix,
          running: () => _intendRunning,
          publish: () => _reproject(forcePublication: true),
          accepted: _acceptMix,
        )
        // Receipt refusals and uncertainty join the admission refusals.
        ..failures.listen(_mixFailure);

  /// Whether the next mix command replays every control, not only changes.
  bool _mixReplay = false;
  int _mixRevision = 0;
  int _mixGeneration = 0;

  /// Changes at every engine lifetime and session replacement boundary.
  /// Unlike sessionRevision, this also fences stop, reconnect and disposal.
  int get mixGeneration => _mixGeneration;

  bool _mixRecoveryStartBlocked = false;

  /// Prevents any device-control path from restarting audio while the saved
  /// mix's exact checkpoint still needs recovery.
  void blockStartForMixRecovery() => _mixRecoveryStartBlocked = true;

  /// Releases the start fence only after the checkpoint was restored.
  void clearMixRecoveryStartBlock() => _mixRecoveryStartBlocked = false;

  /// Detached confirmed controls, without the immutable recorded image.
  MixSettingsSnapshot get mixSettingsSnapshot => MixSettingsSnapshot(
    trackPans: _trackPan,
    trackLevels: _trackVolume,
    laneLevels: _laneVolume,
    monitorLevels: _monitorVolume,
    inputSetup: _inputSetup,
    outputSetup: _outputSetup,
    trackSolos: _trackSolo,
    laneInputs: _laneInput,
    laneOutputs: _laneOutput,
    laneCounts: _laneCount,
  );

  /// Validates a detached candidate before durable storage is touched.
  ///
  /// An edit may not leave a track recording one input of a pair. With
  /// [restoring] (a saved setup coming back) that is accepted: the pair and
  /// the track's inputs were saved apart, and neither may be lost.
  EngineResult validateMixSettings(
    MixSettingsSnapshot value, {
    bool restoring = false,
  }) {
    if (!value.isValid) return EngineResult.invalid;
    for (var channel = 0; channel < 8; channel++) {
      final count = value.laneCounts[channel] ?? 1;
      final sourceChanged =
          count != laneCount(channel) ||
          List.generate(kMaxLanes, (lane) => lane).any(
            (lane) =>
                (value.laneInputs[(channel, lane)] ?? lane) !=
                (_laneInput[(channel, lane)] ?? lane),
          );
      if (sourceChanged && recordingInputsLocked(channel)) {
        return EngineResult.invalid;
      }
      if (restoring) continue;
      final live = mixSettingsSnapshot;
      for (final lower in value.inputSetup.pairs.keys) {
        // A track may hold one side already: a take keeps its inputs.
        final side = value.loneSideOf(channel, lower);
        if (side != null &&
            !(_inputSetup.pairs.containsKey(lower) &&
                live.loneSideOf(channel, lower) == side)) {
          return EngineResult.invalid;
        }
      }
    }
    for (final lower in {
      ...value.inputSetup.pairs.keys,
      ..._inputSetup.pairs.keys,
    }) {
      if (value.inputSetup.pairs.containsKey(lower) !=
              _inputSetup.pairs.containsKey(lower) &&
          (_inputPairLocked(lower) || _inputPairLocked(lower + 1))) {
        return EngineResult.invalid;
      }
    }
    return EngineResult.ok;
  }

  /// Publishes all live controls in one bounded native command. Recorded
  /// source images are retained from the current confirmed repository.
  /// [restoring] is [validateMixSettings]'s.
  EngineResult applyMixSettings(
    MixSettingsSnapshot value, {
    bool restoring = false,
  }) {
    final valid = validateMixSettings(value, restoring: restoring);
    if (!valid.isOk) return _mixFailure(valid);
    return _requestMix(_mixIntentOf(value));
  }

  _MixIntent _mixIntentOf(MixSettingsSnapshot value) {
    final next = _mixIntent()
      ..input = value.inputSetup
      ..output = value.outputSetup;
    next.inputs
      ..clear()
      ..addAll(value.laneInputs);
    next.routes
      ..clear()
      ..addAll(value.laneOutputs);
    next.counts
      ..clear()
      ..addAll(value.laneCounts);
    for (var channel = 0; channel < 8; channel++) {
      final before = laneCount(channel);
      final after = next.counts[channel] ?? 1;
      if (before == after) continue;
      final first = before < after ? before : after;
      next.images.removeWhere((key, _) => key.$1 == channel && key.$2 >= first);
      next.balances.removeWhere(
        (key, _) => key.$1 == channel && key.$2 >= first,
      );
    }
    next.pans
      ..clear()
      ..addAll(value.trackPans);
    next.trackLevels
      ..clear()
      ..addAll(value.trackLevels);
    next.levels
      ..clear()
      ..addAll(value.laneLevels);
    next.monitorLevels
      ..clear()
      ..addAll(value.monitorLevels);
    next.solos
      ..clear()
      ..addAll(value.trackSolos);
    return next;
  }

  final _mixSettingsFailures = StreamController<EngineResult>.broadcast();
  final Map<int, _PendingImage> _pendingImages = {};
  int _imageRevision = 0;

  /// Refused edits and publication failures. Cancellation is quiet.
  Stream<EngineResult> get mixSettingsFailures => _mixSettingsFailures.stream;

  final _mixChanges = StreamController<void>.broadcast();

  /// Announces every accepted mix edit, so a listener re-reads what it
  /// shows ([trackPans], [inputSetup]) from the getters.
  Stream<void> get mixChanges => _mixChanges.stream;

  /// Whether the last accepted edit has a published result.
  bool get mixSettingsSettled => _mix.settled;

  /// Whether applying [value] has to wait for a Bounce ([settleBounce]): it
  /// changes the mix of a track one is on its way to, which it may replace.
  bool mixWaitsForBounce(MixSettingsSnapshot value) =>
      _bounceTracks.isNotEmpty && _changesBounced(_mixIntentOf(value));

  /// An uncertain mix receipt owes its vector until Retry or a restart lands
  /// it. Audio keeps running.
  bool get mixRecoveryRequired => _mix.recoveryRequired;

  /// Retry: running, re-sends the owed vector in full; stopped, stages it.
  /// Never stops audio.
  EngineResult recoverMixSettings() {
    // Retry sends every track's mix: after a Bounce, the one it replaced.
    if (_bounceTracks.isNotEmpty) return _mixFailure(EngineResult.notReady);
    _mixReplay = true;
    final result = _mix.recover();
    _mixReplay = false;
    _reproject();
    return result;
  }

  EngineResult _mixFailure(EngineResult result) {
    if (!_mixSettingsFailures.isClosed) {
      _refusalNotices++;
      _mixSettingsFailures.add(result);
    }
    return result;
  }

  _MixIntent _mixIntent() => _MixIntent(
    pans: _trackPan,
    trackLevels: _trackVolume,
    solos: _trackSolo,
    levels: _laneVolume,
    images: _laneBasePan,
    balances: _laneBalance,
    monitorLevels: _monitorVolume,
    input: _inputSetup,
    output: _outputSetup,
    inputs: _laneInput,
    routes: _laneOutput,
    counts: _laneCount,
  );

  void _acceptMix(_MixIntent value) {
    final changedMonitors = <int>{
      for (final input in {..._monitorVolume.keys, ...value.monitorLevels.keys})
        if ((_monitorVolume[input] ?? 1) != (value.monitorLevels[input] ?? 1))
          input,
    };
    _trackPan
      ..clear()
      ..addAll(value.pans);
    _trackSolo
      ..clear()
      ..addAll(value.solos);
    _trackVolume
      ..clear()
      ..addAll(value.trackLevels);
    _laneVolume
      ..clear()
      ..addAll(value.levels);
    _laneBasePan
      ..clear()
      ..addAll(value.images);
    _laneBalance
      ..clear()
      ..addAll(value.balances);
    // A lane the accepted lane count drops takes its take's source with it,
    // as it takes its image: regrown, it has never recorded.
    _laneSource.removeWhere((key, _) => key.$2 >= (value.counts[key.$1] ?? 1));
    _monitorVolume
      ..clear()
      ..addAll(value.monitorLevels);
    _inputSetup = value.input;
    _followPairs(value.input);
    _outputSetup = value.output;
    _laneInput
      ..clear()
      ..addAll(value.inputs);
    _laneOutput
      ..clear()
      ..addAll(value.routes);
    _laneCount
      ..clear()
      ..addAll(value.counts);
    changedMonitors.forEach(_monitorChanged);
    if (!_mixChanges.isClosed) _mixChanges.add(null);
  }

  /// Has the right input of each pair in [lefts] heard live as the left one is
  /// ([monitorsInPairs]), apart from its level, which goes with the mix
  /// ([MixSettingsSnapshot.withPairLevels]).
  void hearAsPairs(Iterable<int> lefts) {
    final own = allMonitors();
    final paired = monitorsInPairs(own, lefts);
    for (final left in lefts) {
      final heard = paired[left + 1];
      if (heard == null || heard == own[left + 1]) continue;
      // Silence before enabling; unmute only after the destination is ready.
      if (heard.muted) setMonitorMute(input: heard.input, muted: true);
      setMonitorOutput(input: heard.input, mask: heard.outputMask);
      setMonitorInputMode(input: heard.input, mode: heard.mode);
      if (!heard.muted) setMonitorMute(input: heard.input, muted: false);
    }
  }

  EngineMixSettings _mixPayload(_MixIntent next, {bool replay = false}) {
    final old = _mixIntent();
    final lanes = <(int, int), StereoMix>{};
    final images = <(int, int), StereoMix>{};
    final monitors = <int, StereoMix>{};
    final trims = <int, double>{};
    final solos = <int, bool>{};
    final trackLevels = <int, double>{};
    final inputRoutes = <(int, int), int>{};
    final outputRoutes = <(int, int), int>{};
    final counts = <int, int>{};
    final sourceTracks = <int>{};
    final changedPairs = {...old.input.pairs.keys, ...next.input.pairs.keys}
        .where(
          (lower) =>
              old.input.pairs.containsKey(lower) !=
              next.input.pairs.containsKey(lower),
        )
        .toSet();
    final count = _engine.snapshot().tracks.length;
    for (var ch = 0; ch < count; ch++) {
      if (replay || (next.trackLevels[ch] ?? 1) != (old.trackLevels[ch] ?? 1)) {
        trackLevels[ch] = next.trackLevels[ch] ?? 1;
      }
      final nextCount = next.counts[ch] ?? 1;
      if (replay || nextCount != (old.counts[ch] ?? 1)) counts[ch] = nextCount;
      for (var lane = 0; lane < kMaxLanes; lane++) {
        final key = (ch, lane);
        final input = next.inputs[key] ?? lane;
        if (replay || input != (old.inputs[key] ?? lane)) {
          inputRoutes[key] = input;
        }
        if (replay || (next.routes[key] ?? 3) != (old.routes[key] ?? 3)) {
          outputRoutes[key] = next.routes[key] ?? 3;
        }
        if (lane < nextCount &&
            changedPairs.any((lower) => input == lower || input == lower + 1)) {
          sourceTracks.add(ch);
        }
        final value = next.laneMix(key);
        if (replay || value != old.laneMix(key)) lanes[key] = value;
        final source = next.laneImage(key);
        if (replay || source != old.laneImage(key)) images[key] = source;
      }
      if (replay || (next.solos[ch] ?? false) != (old.solos[ch] ?? false)) {
        solos[ch] = next.solos[ch] ?? false;
      }
    }
    // Every source has a live monitor (#1197); trim is physical only.
    for (var input = 0; input < kMaxSources; input++) {
      final value = next.monitorMix(input);
      if (replay || value != old.monitorMix(input)) monitors[input] = value;
      if (input >= kMaxChannels) continue;
      if (replay || next.input.trimDbOf(input) != old.input.trimDbOf(input)) {
        trims[input] = inputTrimGainOfDb(next.input.trimDbOf(input));
      }
    }
    final outputs = <int, OutputMix>{};
    for (var bus = 0; bus < kMaxOutputBuses; bus++) {
      final value = next.output.of(bus);
      if (replay || value != old.output.of(bus)) {
        outputs[bus] = (
          level: value.level,
          muted: value.muted,
          mono: value.mono,
          balance: value.balance,
        );
      }
    }
    _mixRevision = (_mixRevision + 1) & 0xffffffff;
    if (_mixRevision == 0) _mixRevision = 1;
    return EngineMixSettings(
      revision: _mixRevision,
      trackLevels: trackLevels,
      lanes: lanes,
      images: images,
      monitors: monitors,
      trims: trims,
      solos: solos,
      outputs: outputs,
      laneInputs: inputRoutes,
      laneOutputs: outputRoutes,
      laneCounts: counts,
      sourceTracks: sourceTracks,
    );
  }

  EngineResult _requestMix(_MixIntent next, {bool replay = false}) {
    if (!next.input.isValid || !next.output.isValid) {
      return _mixFailure(EngineResult.invalid);
    }
    // The engine takes only what changed, so an edit of another track, an
    // input or an output passes a Bounce on its way in. One of the Bounce's
    // own tracks would land on what it replaced, or on the result.
    if (!replay && _bounceTracks.isNotEmpty && _changesBounced(next)) {
      return _mixFailure(EngineResult.notReady);
    }
    _imageEmptyLanes(next);
    _mixReplay = replay;
    final result = _mix.request(next);
    _mixReplay = false;
    if (!result.isOk) return _mixFailure(result);
    _reproject();
    return _mix.settled ? _mix.lastResult : result;
  }

  ({EngineResult result, ReceiptCheck? check}) _sendMix(_MixIntent next) {
    final payload = _mixPayload(next, replay: _mixReplay);
    final result = _engine.setMix(payload);
    return (
      result: result.toRepo,
      // The callback publishes the revision it applied; another revision
      // means the engine refused this one and kept the prior controls.
      check: () {
        if (!_engine.commandsSettled) return null;
        return _engine.snapshot().mixRevision == payload.revision
            ? (verdict: ReceiptVerdict.accepted, result: EngineResult.ok)
            : (verdict: ReceiptVerdict.refused, result: EngineResult.invalid);
      },
    );
  }

  /// Retires every pending settings receipt before replacing engine ownership.
  /// Published capture images are reconciled before their old lifetime ends.
  void _retireEngineLifetime() {
    // A Bounce the callback applied before it stopped is in the rig that
    // comes back: remember it before anything is replayed. One it never
    // applied changed nothing.
    for (final request in _receiptEffects.keys.toList()) {
      if (_drainReceipt(request)) continue;
      _receiptEffects.remove(request)?.call(EngineResult.notReady);
    }
    _bounceTracks = const {};
    _bounceSent = false;
    _afterBounce.clear();
    _mutesAfterBounce.clear();
    // Session replacement also retires callers without reconfiguring native
    // storage. Keep their IDs until a later poll/admission consumes the result
    // (or INVALID after configure), rather than leaking native receipt slots.
    for (final entry in _pendingReceipts.entries) {
      entry.value?.complete(EngineResult.notReady);
      _pendingReceipts[entry.key] = null;
    }
    // The engine may still apply a clock request dropped here: its value
    // stands, and is asked for again.
    final clock = _clock.pendingRestart;
    if (clock != null) {
      _clock.adopt(_clock.live, restart: clock);
      _clockUnconfirmed = true;
    }
    for (final receipt in <SettingsReceipt<Object>>[
      _clickMode,
      _clickVolume,
      _recordStart,
      _oneShot,
      _followTempo,
      _pitchMode,
      _loopQuantize,
      _timing,
      _length,
      _mix,
      _clock,
    ]) {
      receipt.cancel();
    }
    _mixGeneration++;
    if (_pendingImages.isNotEmpty) _snapshotAndSettleImages();
    _pendingImages.clear();
    // The next read is a new baseline: a fault met before the reopen is not
    // the new device's.
    _outputFaultCounts.clear();
    // A waiting Record press belongs to this lifetime: never start a take on
    // a restarted engine or a loaded session for it.
    _waitingRecord = null;
  }

  /// Waits for callback publication independently of UI polling. A timeout
  /// leaves the vector owed ([mixRecoveryRequired]) and audio running.
  Future<EngineResult> settleMixSettings({
    Duration pollInterval = const Duration(milliseconds: 10),
    int attempts = 50,
  }) => _mix.settle(pollInterval: pollInterval, attempts: attempts);

  /// Whether every admitted structural recipe is callback-confirmed.
  /// Reading readiness never submits queued Clear/Undo work; explicit
  /// settlement and repository polling advance those operations.
  bool get fxRecipesSettled =>
      _historyFx.isEmpty &&
      _chainOwed.isEmpty &&
      _fxPending.entries.every((entry) {
        final key = entry.key;
        return _engine.fxRecipeRevision(
              owner: key.$1,
              channel: key.$2,
              lane: key.$3,
            ) ==
            entry.value;
      });

  void _requestHistoryFx(
    int channel,
    int lane, {
    required List<TrackEffect> effects,
    required bool enabled,
    required List<int> inheritedFrom,
    required bool restoring,
  }) {
    _historyFx[(channel, lane)] = (
      effects: List<TrackEffect>.of(effects),
      enabled: enabled,
      inheritedFrom: List<int>.of(inheritedFrom),
      restoring: restoring,
    );
    _drainHistoryFx();
  }

  /// The latest Clear/Undo intent for each lane wins after any older callback
  /// recipe. This uses the same target fence as an ordinary structural edit.
  void _drainHistoryFx() {
    for (final key in _historyFx.keys.toList()) {
      // A lane notification can synchronously drain another queued lane.
      final desired = _historyFx[key];
      if (desired == null || _fxTargetPending(FxOwner.lane, key.$1, key.$2)) {
        continue;
      }
      final result = setLaneEffects(
        channel: key.$1,
        lane: key.$2,
        effects: desired.effects,
        chainEnabled: desired.enabled,
        allowUnavailable: true,
      );
      if (!result.isOk) continue;
      _historyFx.remove(key);
      setLaneChainMeta(
        channel: key.$1,
        lane: key.$2,
        inheritedFrom: desired.inheritedFrom,
      );
      if (!desired.restoring) onLaneChainChanged?.call(key.$1, key.$2);
    }
  }

  void _stageClearUndoFx(int channel) {
    if (!_restoreFxStaged.add(channel)) return;
    final snapshot = _clearRestore[channel];
    if (snapshot == null) return;
    for (final entry in snapshot.entries) {
      _requestHistoryFx(
        channel,
        entry.key,
        effects: entry.value.effects,
        enabled: entry.value.chainEnabled,
        inheritedFrom: entry.value.inheritedFrom,
        restoring: true,
      );
    }
  }

  void _cancelStagedClearUndoFx(int channel) {
    if (!_restoreFxStaged.remove(channel)) return;
    final snapshot = _clearRestore[channel];
    if (snapshot == null) return;
    for (final lane in snapshot.keys) {
      _requestHistoryFx(
        channel,
        lane,
        effects: const [],
        enabled: true,
        inheritedFrom: const [],
        restoring: false,
      );
    }
  }

  /// A stopped callback cannot publish a queued history recipe. Keep the
  /// latest accepted Clear in the remembered rig before the next device opens.
  /// A staged Undo does not count: its audible restore was never admitted.
  Set<(int, int)> _foldHistoryFxAtQuiescence() {
    final keys = <(int, int)>{..._historyFx.keys};
    for (final channel in _restoreFxStaged) {
      for (final lane in _clearRestore[channel]?.keys ?? const <int>[]) {
        keys.add((channel, lane));
      }
    }
    keys.forEach(_foldHistoryFxKey);
    _historyFx.clear();
    _restoreFxStaged.clear();
    _pendingClearUndo.clear();
    _pendingClearGroupUndo = const {};
    _forgetBounces();
    return keys;
  }

  /// The same fold, confined to [channels]: the tracks a partially retained
  /// reopen dropped (#1140). Their native history is gone, so their queued
  /// Clear/Undo recipes fold into the remembered rig and their pending
  /// Clear/Undo bookkeeping is forgotten; every other track keeps its queued
  /// recipes for [_drainHistoryFx] to republish after the replay.
  Set<(int, int)> _foldHistoryFxForChannels(Set<int> channels) {
    final keys = <(int, int)>{
      for (final key in _historyFx.keys)
        if (channels.contains(key.$1)) key,
    };
    for (final channel in channels) {
      if (!_restoreFxStaged.contains(channel)) continue;
      for (final lane in _clearRestore[channel]?.keys ?? const <int>[]) {
        keys.add((channel, lane));
      }
    }
    for (final key in keys) {
      _foldHistoryFxKey(key);
      _historyFx.remove(key);
    }
    for (final channel in channels) {
      _bounceUndo.remove(channel);
      _bounceRedo.remove(channel);
      _bouncesIn.removeWhere((bounce) => bounce.destination == channel);
      _bouncesOut.removeWhere((bounce) => bounce.destination == channel);
      _restoreFxStaged.remove(channel);
      _pendingClearUndo.remove(channel);
      if (_pendingClearGroupUndo.contains(channel)) {
        _pendingClearGroupUndo = const {};
      }
    }
    return keys;
  }

  /// Folds one lane's queued history recipe into the remembered rig: a staged
  /// restore drops the lane's chain outright (its audible restore was never
  /// admitted), an accepted Clear keeps its latest effects, flag and lineage.
  void _foldHistoryFxKey((int, int) key) {
    final desired = _historyFx[key];
    if (_restoreFxStaged.contains(key.$1) || desired?.restoring == true) {
      _laneEffects.remove(key);
      _laneChainEnabled.remove(key);
      _laneChainMeta.remove(key);
    } else if (desired != null) {
      if (desired.effects.isEmpty) {
        _laneEffects.remove(key);
      } else {
        _laneEffects[key] = desired.effects;
      }
      if (desired.enabled) {
        _laneChainEnabled.remove(key);
      } else {
        _laneChainEnabled[key] = false;
      }
      if (desired.inheritedFrom.isEmpty) {
        _laneChainMeta.remove(key);
      } else {
        _laneChainMeta[key] = desired.inheritedFrom;
      }
    }
  }

  bool _clearUndoFxReady(int channel) {
    _drainHistoryFx();
    final snapshot = _clearRestore[channel];
    if (snapshot == null) return true;
    for (final lane in snapshot.keys) {
      if (_historyFx.containsKey((channel, lane)) ||
          _fxTargetPending(FxOwner.lane, channel, lane)) {
        return false;
      }
    }
    return true;
  }

  bool _fxTargetPending(FxOwner owner, int channel, int lane) {
    final key = (owner, channel, lane);
    final revision = _fxPending[key];
    if (revision == null) return false;
    if (_engine.fxRecipeRevision(owner: owner, channel: channel, lane: lane) ==
        revision) {
      _fxPending.remove(key);
      return false;
    }
    return true;
  }

  /// Waits for exact recipe revisions before a boot or rig load is published.
  /// Editor persistence may opt to keep waiting past the bounded boot deadline:
  /// an accepted recipe can apply after a temporarily stalled callback. The
  /// same captured engine/session lifetime fences every poll, and [cancelled]
  /// lets a disposed editor release its waiter without publishing stale data.
  Future<EngineResult> settleFxRecipes({
    Duration pollInterval = const Duration(milliseconds: 8),
    int attempts = 64,
    bool waitForCallback = false,
    bool Function()? cancelled,
  }) async {
    if (!_intendRunning) {
      return _fxPending.isEmpty ? EngineResult.ok : EngineResult.notReady;
    }
    final generation = _mixGeneration;
    final sessionRevision = _sessionRevision;
    for (var i = 0; waitForCallback || i < attempts; i++) {
      if (generation != _mixGeneration ||
          sessionRevision != _sessionRevision ||
          !_intendRunning ||
          (cancelled?.call() ?? false)) {
        return EngineResult.notReady;
      }
      _drainHistoryFx();
      _pushOwedChains();
      // Read first, as the callback may apply the last recipe in between.
      final idle = _engine.commandsSettled;
      if (fxRecipesSettled) return EngineResult.ok;
      if (idle) return EngineResult.invalid;
      await Future<void>.delayed(pollInterval);
    }
    if (generation != _mixGeneration ||
        sessionRevision != _sessionRevision ||
        !_intendRunning) {
      return EngineResult.notReady;
    }
    _drainHistoryFx();
    _pushOwedChains();
    if (fxRecipesSettled) return EngineResult.ok;
    return EngineResult.notReady;
  }

  /// Replaces saved track-pan and input-setup intent in one transaction.
  EngineResult setMixSettings({
    required Map<int, double> trackPans,
    required InputSetup inputSetup,
    OutputSetup? outputSetup,
    Map<(int, int), double> laneLevels = const {},
    Map<int, double> monitorLevels = const {},
    Map<int, double> trackLevels = const {},
  }) => applyMixSettings(
    mixSettingsSnapshot.copyWith(
      trackPans: trackPans,
      trackLevels: {..._trackVolume, ...trackLevels},
      inputSetup: inputSetup,
      outputSetup: outputSetup,
      laneLevels: {..._laneVolume, ...laneLevels},
      monitorLevels: {..._monitorVolume, ...monitorLevels},
    ),
  );

  /// Reports each track whose engine counter of Undo/Redo taps on a length
  /// edit that did nothing rose since the last snapshot (#1168): refused by
  /// the callback after it was posted, or queued behind an overdub and
  /// stopped at the edit. A refusal returned to the tap is reported on
  /// [recoveryRefusals] instead, never on both. The first read is the
  /// baseline, and a lower count (a new engine) only resets it.
  void _noticeLengthHistoryRefusals(EngineSnapshot snapshot) {
    for (var ch = 0; ch < snapshot.tracks.length; ch++) {
      final count = snapshot.tracks[ch].lengthHistoryRefusals;
      final seen = _lengthHistoryRefusalCounts[ch];
      _lengthHistoryRefusalCounts[ch] = count;
      if (seen != null && count > seen && !_lengthHistoryRefusals.isClosed) {
        _lengthHistoryRefusals.add(ch);
      }
    }
  }

  /// Reports a tapped tempo the callback refused after the tap was posted: its
  /// count rose since the last snapshot. The first read is the baseline, and a
  /// lower count (a new engine) only resets it.
  void _noticeTapTempoRefusals(EngineSnapshot snapshot) {
    final count = snapshot.tapTempoRefusals;
    final seen = _tapTempoRefusalCount;
    _tapTempoRefusalCount = count;
    if (seen != null && count > seen && !_tapTempoRefusals.isClosed) {
      _tapTempoRefusals.add(EngineResult.capacity);
    }
  }

  /// Reports the outputs whose engine count of damaged signals rose since the
  /// last snapshot, together (SEG-73). The first read of an engine lifetime is
  /// the baseline, and a lower count only resets it.
  void _noticeOutputFaults(EngineSnapshot snapshot) {
    final risen = <int>[];
    for (final (bus, count) in snapshot.outputFaultCounts.indexed) {
      final seen = _outputFaultCounts[bus];
      _outputFaultCounts[bus] = count;
      if (seen != null && count > seen) risen.add(bus);
    }
    if (risen.isNotEmpty && !_outputFaults.isClosed) _outputFaults.add(risen);
  }

  /// Reports each track whose engine count of free first takes that closed
  /// on their own beat rose since the last snapshot (SEG-226). The first
  /// read is the baseline, and a lower count (a new engine) only resets it.
  ///
  /// Any other snapshot may have settled the count since the last poll, so
  /// this one says what is still true: nothing about a track cleared since,
  /// and no Undo that another track's take has dropped.
  void _noticeTakeSnaps(EngineSnapshot snapshot) {
    for (var ch = 0; ch < snapshot.tracks.length; ch++) {
      final track = snapshot.tracks[ch];
      final seen = _takeSnapCounts[ch];
      _takeSnapCounts[ch] = (
        snaps: track.takeSnaps,
        undos: track.takeSnapUndos,
      );
      if (seen != null &&
          track.takeSnaps > seen.snaps &&
          track.lengthFrames > 0 &&
          !_takeSnaps.isClosed) {
        _takeSnaps.add((
          channel: ch,
          undoKeepsPress:
              track.takeSnapUndos > seen.undos && track.undoDepth > 0,
        ));
      }
    }
  }

  EngineSnapshot _snapshotAndSettleImages() {
    // A session's restore reads snapshots between its chains, and sends each
    // pair its own once: a copy sent from here would be in flight then.
    if (!_fxRestoring) _pushOwedChains();
    _retryFxHolds();
    // A settled fence may retire an absent image only from a later snapshot.
    // Reading it afterwards can mistake an in-flight join for a cancellation.
    final commandsSettled = _engine.commandsSettled;
    final snapshot = _engine.snapshot();
    _fxEngineDraining = _fxDrainingIds(snapshot.fxDraining);
    _noteFxSwitchOffs(snapshot);
    _noticeLengthHistoryRefusals(snapshot);
    _noticeTapTempoRefusals(snapshot);
    _noticeTakeSnaps(snapshot);
    _noticeOutputFaults(snapshot);
    final heardBefore = _laneHeard;
    _laneHeard = _heardLanesOf(snapshot);
    // A take that came back with its image (an Undo of a Clear, a recall)
    // charges nothing again, so what its return held comes back (#1713).
    if (_fxHeld.isNotEmpty && _laneHeard.difference(heardBefore).isNotEmpty) {
      _admitRig(release: true);
    }
    for (final entry in _pendingImages.entries.toList()) {
      final ch = entry.key;
      if (ch >= snapshot.tracks.length) continue;
      final track = snapshot.tracks[ch];
      if (track.imageRevision == entry.value.revision) {
        final pending = entry.value;
        _laneBasePan.addAll(entry.value.images);
        _laneBalance.addAll(entry.value.balances);
        _laneSource.addAll(entry.value.sources);
        // A published take changes only source metadata. A concurrently
        // accepted fader edit still owns its independent live level/offset.
        _mix.pending?.images.addAll(entry.value.images);
        _mix.pending?.balances.addAll(entry.value.balances);
        if (pending.clearOnCommit) {
          if (_pendingClearUndo.remove(ch)) _clearRestore.remove(ch);
          if (_pendingClearGroupUndo.contains(ch)) {
            _pendingClearGroupUndo = const {};
          }
        }
        _forgetLaneMutes(ch);
        // A fresh take's lanes recorded dry hold no image: what an earlier
        // take was printed with is not theirs.
        if (pending.clearOnCommit) {
          _lanePrinted.removeWhere(
            (key, _) => key.$1 == ch && !pending.inherited.containsKey(key.$2),
          );
        }
        for (final inherited in pending.inherited.entries) {
          final lane = inherited.key;
          final effects = inherited.value;
          final key = (ch, lane);
          _fxHeld.remove(FxAddress(stage: FxStage.loop, index: ch, lane: lane));
          // The take brought its chain without a recipe revision, over one
          // edited while the track counted in.
          _fxPending.remove((FxOwner.lane, ch, lane));
          // The take plays what it was heard as while the lane keeps the
          // chain it was recorded through.
          if (effects.isEmpty) {
            _lanePrinted.remove(key);
            _laneEffects.remove(key);
            _laneChainMeta.remove(key);
          } else {
            _lanePrinted[key] = effects;
            _laneEffects[key] = effects;
            _laneChainMeta[key] = List<int>.unmodifiable([
              pending.inheritedInputs[lane],
            ]);
          }
          _laneChainEnabled.remove(key);
          _laneSlots.removeWhere((slot, _) => slot.$1 == ch && slot.$2 == lane);
          final handles = pending.inheritedHandles[lane] ?? const {};
          _fxSlots[(FxOwner.lane, ch, lane)] = handles;
          for (var index = 0; index < effects.length; index++) {
            final id = effects[index].slotId;
            final handle = id == null ? null : handles[id];
            if (handle != null) _laneSlots[(ch, lane, index)] = handle;
          }
          onLaneChainChanged?.call(ch, lane);
        }
        // Landed, its lanes are weighed as they now are, not as pending
        // ([_takeChargesPending]). A take the engine could not give an
        // image runs its chain live (#1713). When that does not fit, its own
        // chains are switched off, as a chain the rig cannot run is (R2),
        // never another track's. One playing its image runs only the Post
        // entries the press found room for, and is never switched off.
        _pendingImages.remove(ch);
        _holdUnheardTake(ch, pending);
        // Said once the take holds its image: a take with none plays its
        // chain live, and one cancelled never lands.
        if (pending.printed.any((lane) => _laneHeard.contains((ch, lane)))) {
          _fxTakePrinted.add(ch);
        }
        _reproject();
      } else if (commandsSettled &&
          !track.pending &&
          track.pendingLaunch == null) {
        _pendingImages.remove(ch);
      }
    }
    _syncLaneSources();
    return snapshot;
  }

  void _holdUnheardTake(int channel, _PendingImage pending) {
    final rate = _fxRate;
    final period = _fxPeriod;
    final budget = fxBudgetNs(rate, period: period);
    for (final MapEntry(key: lane, value: effects)
        in pending.inherited.entries) {
      // A lane playing its image is never switched off (#1713): the press
      // printed whatever of its Post entries did not fit.
      if (effects.isEmpty || _laneHeard.contains((channel, lane))) continue;
      // The tracks' effects heard on their inputs give way first (SEG-125).
      if (_fxLoadAt(rate, period, through: const {}) <= budget) return;
      final at = FxAddress(stage: FxStage.loop, index: channel, lane: lane);
      _fxHeld.add(at);
      _pushChainSwitch(at, on: false);
      if (!_fxHoldNotice.contains(at)) _fxHoldNotice = [..._fxHoldNotice, at];
    }
  }

  static Set<(int, int)> _heardLanesOf(EngineSnapshot snapshot) => {
    for (var t = 0; t < snapshot.tracks.length; t++)
      for (var l = 0; l < snapshot.tracks[t].lanes.length; l++)
        if (snapshot.tracks[t].lanes[l].heard) (t, l),
  };

  /// What lane [key] plays (#1713): its heard image while its chain is the
  /// one its take was recorded through, or while that chain is switched off
  /// for not fitting (R2: an edited take falls back to its image, never to
  /// dry); its clean take through its chain once the chain was edited.
  LaneSource _laneSourceOf((int, int) key) {
    // A chain the player switched off plays dry, held or not.
    final on = _laneChainEnabled[key] ?? true;
    final held = _fxHeld.contains(
      FxAddress(stage: FxStage.loop, index: key.$1, lane: key.$2),
    );
    return (on && held) || _printMatches(key, _laneEffects[key] ?? const [])
        ? LaneSource.heard
        : LaneSource.clean;
  }

  /// Whether [chain] on lane [key], with the lane's chain switch, is the
  /// chain its take was recorded through. Compared as the chains persist, so
  /// transient state (a plugin's parameter list, a loading flag) does not
  /// count as an edit.
  bool _printMatches((int, int) key, List<TrackEffect> chain, {bool? chainOn}) {
    final printed = _lanePrinted[key] ?? const <TrackEffect>[];
    if (!(chainOn ?? _laneChainEnabled[key] ?? true)) return false;
    return identical(chain, printed) ||
        _preWireOf(chain) == _preWireOf(printed);
  }

  /// [chain]'s Pre run as it persists, kept per chain instance: chains are
  /// replaced, never changed in place, so each is encoded once. The image is
  /// what the Pre run made (#1741): the Post entries run live over it, so
  /// an edit of one is not a re-amp.
  String _preWireOf(List<TrackEffect> chain) => _chainWire[chain] ??=
      encodeTrackEffects(chain.sublist(0, fxPreCount(chain)));
  final Expando<String> _chainWire = Expando();

  /// Gives the engine every lane's source ([_laneSourceOf]) that changed
  /// since it was last sent. A lane without a heard image plays its clean
  /// take whatever its source says, so only the lanes holding one are sent.
  void _syncLaneSources() {
    if (!_intendRunning) return;
    for (final key in _laneHeard) {
      var source = _laneSourceOf(key);
      if (_laneSourceSent[key] == source) continue;
      // A re-amp the Effects page did not weigh (a parameter from the bloc,
      // a control's press) that does not fit is held, as R2 holds a chain:
      // the take plays its image, without its Post entries while the chain
      // is off. The standing notice names it, as it names every chain R2
      // holds: nothing is switched off unsaid. A chain the player switched
      // off plays dry and charges what an off chain does, so it is never
      // held here.
      if (source == LaneSource.clean &&
          (_laneChainEnabled[key] ?? true) &&
          // The tracks' effects heard on their inputs give way first
          // (SEG-125).
          fxRoomAt(_fxRate, _fxPeriod) < 0) {
        final at = FxAddress(stage: FxStage.loop, index: key.$1, lane: key.$2);
        _fxHeld.add(at);
        _pushChainSwitch(at, on: false);
        if (!_fxHoldNotice.contains(at)) _fxHoldNotice = [..._fxHoldNotice, at];
        source = _laneSourceOf(key);
        if (_laneSourceSent[key] == source) continue;
      }
      final result = _engine.setLaneSource(
        channel: key.$1,
        lane: key.$2,
        source: source,
      );
      if (result.isOk) _laneSourceSent[key] = source;
    }
  }

  late final _timing = SettingsReceipt<_TimingIntent>(
    _TimingIntent(RecordTiming.immediately, GridDivision.off, const {}),
    send: _sendTiming,
    running: () => _intendRunning,
    publish: () => _reproject(forcePublication: true),
  );

  /// Which fields the next timing command edits; a full vector is `0x1ff`.
  int _timingEditMask = 0x1ff;

  /// Callback refusal or uncertainty from both explicit edits and reconnects.
  Stream<EngineResult> get recordTimingFailures => _timing.failures;

  /// No timing vector is awaiting its complete callback receipt.
  bool get recordTimingSettingsSettled => _timing.settled;

  /// An uncertain receipt owes its Released vector until Retry or restart.
  bool get recordTimingRecoveryRequired => _timing.recoveryRequired;

  /// Capture locks Record timing; see [captureLocked].
  bool get recordTimingCaptureLocked => captureLocked;

  /// Released restart intent, independent of a temporary live Held value.
  ({
    RecordTiming defaultTiming,
    GridDivision rememberedDivision,
    Map<int, RecordTiming> trackOverrides,
  })
  get recordTimingRestartIntent => (
    defaultTiming: _timing.restart.defaultTiming,
    rememberedDivision: _timing.restart.rememberedDivision,
    trackOverrides: _timing.restart.overrides,
  );

  EngineResult _requestTiming(
    _TimingIntent intent, {
    required int editMask,
    _TimingIntent? restart,
  }) {
    _timingEditMask = editMask;
    final result = _timing.request(intent, restart: restart);
    _timingEditMask = 0x1ff;
    _reproject();
    return result.isOk && _timing.settled ? _timing.lastResult : result;
  }

  ({EngineResult result, ReceiptCheck? check}) _sendTiming(
    _TimingIntent intent,
  ) {
    if (captureLocked) return (result: EngineResult.invalid, check: null);
    final prior = _engine.snapshot();
    final result = _engine.setRecordTimingSettings(
      defaultTiming: intent.defaultTiming.toEngine,
      rememberedDivision: intent.rememberedDivision.toEngine,
      trackOverrides: {
        for (final entry in intent.overrides.entries)
          entry.key: entry.value.toEngine,
      },
      editMask: _timingEditMask,
    );
    final expected = (prior.recordTimingRevision + 2) & 0xffffffff;
    final before = _TimingIntent(
      RecordTiming.of(
        quantize: prior.quantize,
        division: prior.quantizeDiv.toRepo,
      ),
      prior.quantizeDiv.toRepo,
      {
        for (var c = 0; c < prior.tracks.length; c++)
          if (prior.tracks[c].quantizeOverride != null)
            c: RecordTiming.of(
              quantize: prior.tracks[c].quantizeOverride!,
              division:
                  prior.tracks[c].quantizeDivOverride?.toRepo ??
                  GridDivision.off,
            ),
      },
    );
    return (
      result: result.toRepo,
      // The revision fences the receipt; the vector must match exactly.
      check: () {
        if (!_engine.commandsSettled) return null;
        final snapshot = _engine.snapshot();
        if (snapshot.recordTimingRevision != expected) return null;
        final result = engineResultOfCode(snapshot.recordTimingResult);
        if (result.isOk && _timingMatches(snapshot, intent)) {
          return (verdict: ReceiptVerdict.accepted, result: result);
        }
        if (!result.isOk && _timingMatches(snapshot, before)) {
          return (verdict: ReceiptVerdict.refused, result: result);
        }
        return (
          verdict: ReceiptVerdict.uncertain,
          result: result.isOk ? EngineResult.invalid : result,
        );
      },
    );
  }

  bool _timingMatches(EngineSnapshot snapshot, _TimingIntent intent) {
    if (snapshot.tracks.length != 8 ||
        snapshot.quantize != intent.defaultTiming.quantize ||
        snapshot.quantizeDiv.toRepo != intent.rememberedDivision) {
      return false;
    }
    for (var c = 0; c < 8; c++) {
      final track = snapshot.tracks[c];
      final value = intent.overrides[c];
      if (track.quantizeOverride != value?.quantize ||
          track.quantizeDivOverride?.toRepo != value?.division) {
        return false;
      }
    }
    return true;
  }

  /// Awaits the exact revision/result/vector, with a bounded callback deadline.
  Future<EngineResult> settleRecordTimingSettings({
    Duration pollInterval = const Duration(milliseconds: 10),
    int attempts = 50,
  }) => _timing.settle(pollInterval: pollInterval, attempts: attempts);

  /// Retry re-requests the owed vector while running and stages it stopped.
  /// Never stops audio.
  EngineResult recoverRecordTimingSettings() {
    final result = _timing.recover();
    _reproject();
    return result;
  }

  /// Stages or requests a complete timing vector, with an optional Released
  /// vector for restart. [editMask] names the fields an edit changes; a
  /// startup, Session or restore vector edits all of them.
  EngineResult setRecordTimingSettings({
    required RecordTiming defaultTiming,
    required GridDivision rememberedDivision,
    required Map<int, RecordTiming> trackOverrides,
    ({
      RecordTiming defaultTiming,
      GridDivision rememberedDivision,
      Map<int, RecordTiming> trackOverrides,
    })?
    released,
    int editMask = 0x1ff,
  }) {
    bool invalid(
      RecordTiming timing,
      GridDivision remembered,
      Map<int, RecordTiming> overrides,
    ) =>
        overrides.keys.any((c) => c < 0 || c >= 8) ||
        (timing.quantize && timing.division != remembered);
    if (invalid(defaultTiming, rememberedDivision, trackOverrides) ||
        (released != null &&
            invalid(
              released.defaultTiming,
              released.rememberedDivision,
              released.trackOverrides,
            ))) {
      return EngineResult.invalid;
    }
    return _requestTiming(
      _TimingIntent(defaultTiming, rememberedDivision, trackOverrides),
      editMask: editMask,
      restart: released == null
          ? null
          : _TimingIntent(
              released.defaultTiming,
              released.rememberedDivision,
              released.trackOverrides,
            ),
    );
  }

  late final _length = SettingsReceipt<_LengthIntent>(
    _LengthIntent(0, const {}, LooperMode.multi),
    send: _sendLength,
    running: () => _intendRunning,
    publish: () => _reproject(forcePublication: true),
  );

  /// Whether the next length command also switches the looper mode.
  bool _lengthChangeMode = false;

  /// Refused length or mode receipts and autonomous restart uncertainty.
  Stream<EngineResult> get lengthSettingsFailures => _length.failures;

  /// No native request is outstanding; recovery is a separate admission gate.
  bool get lengthSettingsSettled => _length.settled;

  EngineResult _requestLengthSettings({
    required int defaultBars,
    required Map<int, int> overrides,
    required LooperMode mode,
    bool changeMode = false,
    _LengthIntent? restart,
  }) {
    _lengthChangeMode = changeMode;
    final result = _length.request(
      _LengthIntent(defaultBars, overrides, mode),
      restart: restart,
    );
    _lengthChangeMode = false;
    _reproject();
    return result.isOk && _length.settled ? _length.lastResult : result;
  }

  ({EngineResult result, ReceiptCheck? check}) _sendLength(
    _LengthIntent intent,
  ) {
    if (captureLocked) return (result: EngineResult.invalid, check: null);
    final prior = _engine.snapshot();
    final bars = _lengthPresetsFor(
      intent.mode,
      defaultBars: intent.defaultBars,
      overrides: intent.overrides,
    );
    final result = _lengthChangeMode
        ? _engine.setLooperModeWithPresets(intent.mode.toEngine, bars)
        : _engine.setTrackLengthPresets(bars);
    final priorBars = [
      for (final track in prior.tracks) track.lengthPresetBars,
    ];
    final priorMode = prior.looperMode;
    return (
      result: result.toRepo,
      check: () {
        if (!_engine.commandsSettled) return null;
        final snapshot = _engine.snapshot();
        bool matches(List<int> expected, LooperMode mode) {
          if (snapshot.looperMode.toRepo != mode ||
              snapshot.tracks.length != 8 ||
              expected.length != 8) {
            return false;
          }
          for (var c = 0; c < 8; c++) {
            if (snapshot.tracks[c].lengthPresetBars != expected[c]) {
              return false;
            }
          }
          return true;
        }

        // A capture that began after the vector landed does not undo it.
        // When the vector equals the prior one, a capture leaves it unknown
        // whether the callback applied it, so it reads as refused.
        final unchanged =
            intent.mode == priorMode.toRepo &&
            [for (var c = 0; c < 8; c++) c]
                .every((c) => c < priorBars.length && bars[c] == priorBars[c]);
        final capturing = snapshot.tracks.any(
          (t) =>
              t.state == engine.TrackState.recording ||
              t.state == engine.TrackState.overdubbing,
        );
        if (matches(bars, intent.mode) && !(unchanged && capturing)) {
          return (verdict: ReceiptVerdict.accepted, result: EngineResult.ok);
        }
        // A guarded callback left the old vector whole.
        if (matches(priorBars, priorMode.toRepo)) {
          return (
            verdict: ReceiptVerdict.refused,
            result: EngineResult.invalid,
          );
        }
        return (
          verdict: ReceiptVerdict.uncertain,
          result: EngineResult.invalid,
        );
      },
    );
  }

  /// Waits for raw vector/mode publication, with a lifetime-bound deadline.
  Future<EngineResult> settleLengthSettings({
    Duration pollInterval = const Duration(milliseconds: 10),
    int attempts = 50,
  }) => _length.settle(pollInterval: pollInterval, attempts: attempts);

  /// Retry re-requests the owed vector while running and stages it stopped.
  /// Never stops audio.
  EngineResult recoverLengthSettings() {
    _lengthChangeMode = true;
    final result = _length.recover();
    _lengthChangeMode = false;
    _reproject();
    return result;
  }

  /// Playback default and explicit track overrides, independent of audio.
  /// An absent override follows the default, including after reconnect.
  int _sessionRevision = 0;

  /// Changes when session recall takes ownership from startup preferences.
  int get sessionRevision => _sessionRevision;

  /// Future recording presets, including empty tracks.
  Map<int, int> get trackLengthPresetOverrides =>
      Map.unmodifiable(_trackLengthPreset);

  /// Musical settings for session capture and settings editors. Uses the
  /// latest published live tempo, while desired settings survive a stopped
  /// device and do not require another native snapshot per stream event.
  TransportState get sessionTransport {
    final live = _last?.transport;
    final useLiveTempo = _intendRunning && live != null && live.tempoBpm > 0;
    return TransportState(
      deviceRunning: _intendRunning,
      loopBars: live?.loopBars ?? 0,
      loopBeats: live?.loopBeats ?? 0,
      tempoBpm: useLiveTempo ? live.tempoBpm : _tempoBpm,
      tempoSource: useLiveTempo ? live.tempoSource : _tempoSource,
      tsNum: _tsNum,
      tsDen: _tsDen,
      syncTempo: _syncTempo,
      quantizeDiv: _quantizeDiv,
      clickMode: _clickMode.live,
      clickMask: _clickMask,
      clickVolume: _clickVolume.live,
      countInBars: _recordStart.live.countInBars,
      recDub: _recDub,
      autoRecord: _recordStart.live.soundStart,
      quantize: _quantize,
      recordTiming: defaultRecordTiming,
      overdubDecay: _overdubDecay,
      defaultOneShot: defaultOneShot,
      defaultLengthPresetBars: _defaultLengthPreset,
      looperMode: _looperMode,
      primaryTrack: live?.primaryTrack ?? _pendingCrown ?? -1,
      rhythmTracks: _rhythmTracks,
    );
  }

  /// Shared playback default: true plays each pass once, false loops.
  bool get defaultOneShot => _oneShot.live.defaultValue;

  /// Explicit playback overrides, including custom Loop values.
  Map<int, bool> get trackOneShotOverrides => _oneShot.live.overrides;

  /// Explicit record timing overrides, including values equal to the default.
  Map<int, RecordTiming> get trackRecordTimingOverrides =>
      Map.unmodifiable(_trackRecordTiming);

  /// Explicit overdub decay overrides, independent of recorded audio.
  Map<int, int> get trackOverdubDecayOverrides =>
      Map.unmodifiable(_trackOverdubDecay);

  /// Current desired recording timing, including while the device is stopped.
  RecordTiming get defaultRecordTiming =>
      RecordTiming.of(quantize: _quantize, division: _quantizeDiv);

  /// Current desired overdub decay, including while the device is stopped.
  int get defaultOverdubDecay => _overdubDecay;

  /// Per-track active lane count (absent => 1). Remembered and re-applied on
  /// every successful (re)start.
  final Map<int, int> _laneCount = {};

  /// Per-(channel, lane) recorded input channel (`-1` = none), output mask,
  /// volume, mute, and effect chain — each remembered and re-applied on every
  /// successful (re)start so they survive device changes / reconnects.
  final Map<(int, int), int> _laneInput = {};
  final Map<(int, int), int> _laneOutput = {};
  final Map<(int, int), double> _laneVolume = {};
  final Map<int, double> _trackVolume = {};

  /// Independent whole-track gain, downstream of its Pre representation.
  Map<int, double> get trackLevels => Map.unmodifiable(_trackVolume);
  final Map<(int, int), bool> _laneMute = {};

  /// The lanes whose mute is the one Stop sent in Record mode (SEG-125): only
  /// a lane that was not muted already. True while the engine marks it as
  /// Stop's; a restart puts it back as an ordinary mute there.
  final Map<(int, int), bool> _stopMuted = {};

  /// The `(channel, lane)` pairs muted by Record mode's Stop and by nothing
  /// since ([setLaneMute]'s `byStop`), also after a restart.
  Set<(int, int)> get stopMutedLanes => Set.unmodifiable(_stopMuted.keys);

  /// The mix model (accepted design, slice 3). A lane's image is fixed at
  /// record time from its input's setup: [_laneBasePan] is where the input
  /// sat (`-1`/`1` for a pair member, its pan otherwise) and [_laneBalance]
  /// the gain the pair's balance gave its side. The engine is given the
  /// lane's EFFECTIVE pan (base plus the track's [_trackPan], clamped) and
  /// its effective volume (the level times the balance gain), so a track's
  /// fader and pan move every lane together without rewriting what the
  /// take recorded. Absent entries are centre and unity.
  final Map<(int, int), double> _laneBasePan = {};
  final Map<(int, int), double> _laneBalance = {};

  /// The input each lane's take was captured from, fixed with its image
  /// ([_laneBasePan]) and saved with the session. Labels only: it changes
  /// nothing the engine plays, so it stays out of the mix intent.
  final Map<(int, int), int> _laneSource = {};
  final Map<int, double> _trackPan = {};
  final Map<int, bool> _trackSolo = {};

  /// The per-input capture setup (trim, pan, pairs): remembered, pushed as
  /// the capture trim and the monitors' pan and gain, and seeded onto a
  /// lane when it records. See [InputSetup].
  InputSetup _inputSetup = const InputSetup.empty();

  /// The output setup (slice 3b): every destination off its defaults, held
  /// while stopped and replayed on every (re)start like the mix above.
  OutputSetup _outputSetup = const OutputSetup();
  final Map<(int, int), List<TrackEffect>> _laneEffects = {};

  /// Per-(channel, lane) chain-enabled flags (R15; absent => enabled). Only
  /// disabled entries are stored (default-on, self-cleaning, mirroring
  /// [_outputEnabled]), and they are re-applied on every successful (re)start
  /// — a fresh engine start resets every chain flag to enabled.
  final Map<(int, int), bool> _laneChainEnabled = {};

  /// Per-(channel, lane) inheritance provenance (R13/A8): the inputs whose
  /// monitor chains were snapshot-copied onto the lane at record time, in
  /// input order. Absent => never inherited. Repository-owned meta the engine
  /// never sees; rides the persisted chain envelope.
  final Map<(int, int), List<int>> _laneChainMeta = {};

  // ---- What a take was heard as (#1713) ----

  /// The lanes whose live take holds a heard image (the input chain's output
  /// recorded with the clean take), from the last snapshot.
  Set<(int, int)> _laneHeard = const {};

  /// The chain each lane's take was recorded through: the lane plays its
  /// heard image while its chain is this one, and its clean take through its
  /// chain once the chain was edited (a re-amp). Absent is an empty chain
  /// (an image attached to a take recorded dry). Kept through Clear, so
  /// Undo's restore finds it.
  final Map<(int, int), List<TrackEffect>> _lanePrinted = {};

  /// The source last given to the engine per lane; cleared when an engine
  /// starts, so every lane's is sent again.
  final Map<(int, int), LaneSource> _laneSourceSent = {};

  /// The Track-stage (per-track stereo bus) chains and the output destination
  /// chain (FX v3 part 1b), remembered and re-applied on every (re)start,
  /// mirroring [_laneEffects]. Owned by the bloc layer's `LooperBloc`.
  final Map<int, List<TrackEffect>> _trackEffects = {};
  final Map<int, List<TrackEffect>> _outputEffects = {};

  /// The All tracks recorded-mix chain (slice 3e), remembered and re-applied
  /// on every (re)start like the others. One chain for every destination: the
  /// engine runs it once per output bus over that bus's recorded mix.
  List<TrackEffect> _allTracksEffects = const [];
  bool _allTracksChainEnabled = true;

  /// Track/monitor/master chain-enabled flags (absent / `true` => enabled),
  /// stored like [_laneChainEnabled].
  final Map<int, bool> _trackChainEnabled = {};
  final Map<int, bool> _monitorChainEnabled = {};
  final Map<int, bool> _outputChainEnabled = {};

  /// What each cleared track's [undo] must put back that the engine cannot:
  /// `channel -> lane -> (chain, chain flag, provenance, mute)`. Written by
  /// [clear], consumed by [undo] only when the engine confirms the restore
  /// point survived.
  final Map<int, _ClearedChains> _clearRestore = {};

  /// Per-hardware-input live monitor mode (absent => [MonitorMode.off]). The
  /// input-level gate; per-lane routing / mix / effects live in the maps below.
  /// All re-applied on every successful (re)start so they survive device
  /// changes / reconnects.
  ///
  /// This holds **intent**. What the engine is told is [monitorResolved],
  /// which collapses [MonitorMode.auto] against the current record arm.
  final Map<int, MonitorMode> _monitorInputMode = {};

  /// The resolved gate last pushed to the engine, per input. Only inputs whose
  /// resolved value has actually moved are re-pushed on a poll, so a session
  /// sitting idle in [MonitorMode.auto] costs one map read per tick and no FFI
  /// call at all.
  final Map<int, bool> _monitorResolvedPushed = {};

  /// Per-input monitor output mask, volume, mute, and a single effect chain —
  /// each remembered and re-applied on every successful (re)start. An empty
  /// chain is the clean (dry) path; this chain is what gets snapshot-copied
  /// onto a track lane when recording into the input.
  final Map<int, int> _monitorOutput = {};
  final Map<int, double> _monitorVolume = {};
  final Map<int, bool> _monitorMute = {};
  final Map<int, List<TrackEffect>> _monitorEffects = {};

  /// Live plugin slot handles keyed by chain position — `(channel, lane,
  /// index)` for lane chains, `(input, index)` for monitor chains. Repopulated
  /// every time a chain is (re)applied to the running engine; an absent entry
  /// means the plugin is not currently loaded (engine stopped, or its load
  /// failed), so a parameter set has nowhere to go. Handles are opaque tokens
  /// the engine owns; the repository never frees them directly.
  final Map<(int, int, int), PluginSlotHandle> _laneSlots = {};
  final Map<(int, int), PluginSlotHandle> _monitorSlots = {};
  final Map<(FxOwner, int, int), Map<String, PluginSlotHandle>> _fxSlots = {};
  final Map<(FxOwner, int, int), int> _fxPending = {};

  /// The linked pairs, by their left input, as the live chains follow them
  /// (SEG-256). A pair is one input to the player, so its left input's chain
  /// is the one both play, each through its own copy in the engine: a take
  /// records each input through its own chain. The right input's own chain is
  /// kept, and saved, under that input. It rests while the pair is linked.
  Set<int> _chainPairs = const {};

  /// Right inputs whose engine chain is not yet the one they play: a pair was
  /// linked or unlinked, or the engine did not take their copy. Sent again
  /// from the poll ([_pushOwedChains]).
  final Set<int> _chainOwed = {};
  bool _hasOpenedEngine = false;
  final Map<
    (int, int),
    ({
      List<TrackEffect> effects,
      bool enabled,
      List<int> inheritedFrom,
      bool restoring,
    })
  >
  _historyFx = {};
  final Set<int> _restoreFxStaged = {};
  var _fxRevision = 0;

  /// Structural output gate: outputs the user explicitly turned OFF (absent =>
  /// enabled). Only off entries are stored (default-on, self-cleaning), and
  /// they are re-applied on every successful (re)start so a gated output
  /// survives device changes / reconnects.
  final Map<int, bool> _outputEnabled = {};

  /// Reconnect supervision: while these are non-null a pinned device is absent
  /// and we are polling enumeration to reopen it. Their presence *is* the
  /// "awaiting reconnect" state, so there is no separate flag to keep in sync.
  StreamSubscription<void>? _reconnectSub;
  Timer? _reconnectTimer;

  /// Signature of the device list at the last restart attempt. A failed
  /// restart is not retried until the device list changes (e.g. a re-plug), so
  /// a present but unopenable device cannot thrash the engine.
  String? _lastAttemptSignature;

  bool get _isReconnecting => _reconnectSub != null || _reconnectTimer != null;

  /// The input of every monitor change, as it happens.
  ///
  /// Monitor state is the one part of the rig that is NOT in [looperState]:
  /// the projection carries tracks and buses, and a monitor lives only in
  /// these maps. So a writer that goes straight to the repository — a pedal
  /// binding resolving an `FxStage.input` target, a session apply — is
  /// invisible to anything holding its own copy, and `MonitorCubit` holds
  /// exactly that. Without this, a footswitch that bypasses an input chain
  /// leaves the console still drawing it as running.
  ///
  /// Carries the input, not the new state: a listener re-reads what it needs
  /// from the getters, which is what makes this correct for every writer
  /// rather than for the ones that remembered to describe their change.
  ///
  /// Every STRUCTURAL write announces — the chain, its power, an entry's
  /// power, the mode, mask, volume, mute, a relink, and a rebind that
  /// rewrote the chain. A parameter write does not: those arrive at
  /// controller rate from a mapped CC, and a listener that persists what it
  /// reads would write settings on every frame of a sweep. Param writes get
  /// their own throttled stream instead — [monitorParamChanges] (#605).
  Stream<int> get monitorChanges => _monitorChanges.stream;

  /// The parameter-announce cadence: the same ≤10 Hz ceiling as the editor
  /// sync poll (D-SYNC), which exists for exactly this class of problem.
  static const Duration monitorParamAnnounceInterval = Duration(
    milliseconds: 100,
  );

  /// Broadcasts the input whose monitor chain just took a parameter write —
  /// [setMonitorEffectParam], the one monitor write [monitorChanges] stays
  /// silent on — throttled to [monitorParamAnnounceInterval].
  ///
  /// A CC mapped to an input-stage param writes here at controller rate
  /// (`ControlValueResolver` routes an `FxStage.input` target straight to the
  /// repository), and without an announce the audio moves while the console
  /// knob does not — until the next structural announce makes a listener
  /// re-read the chain and the knob jumps (#605). This stream is what lets
  /// the knob follow.
  ///
  /// Deliberately DISTINCT from [monitorChanges] so a listener can treat the
  /// two differently: a structural announce is worth persisting, a swept
  /// value is not — the editor-sync poll does not persist either, and a
  /// persist-per-announce here would still write settings ten times a second
  /// for the length of a sweep.
  ///
  /// Throttle shape: the first write announces immediately (the knob starts
  /// moving on the first frame, not 100 ms late), writes inside the open
  /// window coalesce, and a dirty window closes with one trailing announce —
  /// so a burst produces its first and last values, never a stale rest.
  Stream<int> get monitorParamChanges => _monitorParamChanges.stream;

  /// Announces a change to monitor [input]. Every monitor setter ends here.
  void _monitorChanged(int input) {
    if (_monitorChanges.isClosed) return;
    _monitorChanges.add(input);
  }

  /// Announces a parameter write to monitor [input]'s chain, coalescing to at
  /// most one announce per [monitorParamAnnounceInterval] per input.
  void _monitorParamChanged(int input) {
    if (_monitorParamChanges.isClosed) return;
    if (_paramAnnounceWindows.containsKey(input)) {
      _paramAnnounceDirty.add(input);
      return;
    }
    _monitorParamChanges.add(input);
    _paramAnnounceWindows[input] = Timer(monitorParamAnnounceInterval, () {
      _paramAnnounceWindows.remove(input);
      // Trailing announce re-arms the window, so a sweep longer than one
      // window keeps announcing at the cadence rather than once per sweep.
      if (_paramAnnounceDirty.remove(input)) _monitorParamChanged(input);
    });
  }

  /// Fires once per completed [applySession]: the rig that was on the engine
  /// has been replaced wholesale by a loaded session's.
  ///
  /// This exists because the replacement is NOT reliably visible in
  /// [looperState]: the load's cleared window is a few milliseconds of mostly
  /// synchronous FFI import, so the poll-driven projection frequently never
  /// emits the empty rig in between — anything watching the stream for "the
  /// old rig is gone" (the stage's transport clock resetting its elapsed
  /// time, #678) sees the old session flow seamlessly into the new one.
  /// An explicit event is the honest seam; sampling a transient is not.
  ///
  /// Fires only on success. A failed apply leaves the rig destructively
  /// cleared, and an empty rig is a STABLE projection every stream listener
  /// does see.
  Stream<void> get rigReplaced => _rigReplaced.stream;

  final StreamController<void> _rigReplaced =
      StreamController<void>.broadcast();

  /// Refused history operations from every control surface.
  Stream<RecoveryRefusal> get recoveryRefusals => _recoveryRefusals.stream;

  final StreamController<RecoveryRefusal> _recoveryRefusals =
      StreamController<RecoveryRefusal>.broadcast();

  EngineResult _reportRecoveryResult(
    EngineResult result, {
    required bool redo,
  }) {
    if (result == EngineResult.modeMismatch ||
        result == EngineResult.notReady ||
        result == EngineResult.tracksChanged) {
      _recoveryRefusals.add(
        RecoveryRefusal(
          action: redo ? RecoveryAction.redo : RecoveryAction.undo,
          result: result,
        ),
      );
    }
    return result;
  }

  EngineResult _historyModeGate(Iterable<int> channels, {required bool redo}) {
    var mask = 0;
    for (final channel in channels) {
      // The FFI mask is uint32; native validates the configured track count.
      if (channel < 0 || channel >= 32) return EngineResult.invalid;
      mask |= 1 << channel;
    }
    return _reportRecoveryResult(
      _engine.historyModeGate(channels: mask, redo: redo).toRepo,
      redo: redo,
    );
  }

  /// Distinct stream of looper states.
  ///
  /// A new subscriber immediately receives the most recent state before live
  /// updates, so a late listener — e.g. a bloc created after the audio-setup
  /// flow already drove the engine to a steady state — shows the current tracks
  /// instead of waiting for the next change.
  ///
  /// The live updates are subscribed to in the same step as that state is
  /// read. A state published between the two would reach no one, and an
  /// unchanged state is not published again, so the subscriber would keep an
  /// old rig until the next change (SEG-294).
  Stream<LooperState> get looperState => Stream.multi((subscriber) {
    final last = _last;
    if (last != null) subscriber.add(last);
    final updates = _controller.stream.listen(
      subscriber.addSync,
      onError: subscriber.addErrorSync,
      onDone: subscriber.closeSync,
    );
    subscriber.onCancel = updates.cancel;
  });

  /// The current state, read synchronously from the engine.
  ///
  /// **Every call is a fresh FFI walk**: one `snapshot()` plus a per-track and
  /// per-lane read (`1 + T + T*L` boundary crossings — ~31 on a default
  /// 8x3 rig), then two complete object graphs, including a native->Dart
  /// `String` for the device name. Correct when the caller must not miss a
  /// write it just made; wrong on a repeating timer, where it re-derives at
  /// the caller's cadence a projection [_poll] already keeps current. Timers
  /// want [lastState].
  LooperState get state => _project(_engine.snapshot());

  /// The most recently PROJECTED state — the same object [looperState] last
  /// emitted, with no engine walk.
  ///
  /// This is what a periodic reader should use. [_poll] refreshes the
  /// projection at the UI refresh rate ([pollInterval], 16 ms by default), so
  /// a 33 ms timer calling [state] pays a full engine walk to recompute a
  /// value that is at most one poll old and byte-identical to this one
  /// ([_project] is pure over the snapshot, and the poll's own `next == _last`
  /// dedupe is what proves it).
  ///
  /// Falls back to a real walk whenever the cache cannot be trusted to be
  /// current — before the first poll has landed, and equally whenever polling
  /// is not running (nobody is listening to [looperState], so nothing is
  /// refreshing [_last] and it may be arbitrarily old). A caller reading
  /// during construction, or on a repository with no subscribers, still sees
  /// the engine rather than a stale or invented rig.
  LooperState get lastState {
    final last = _last;
    return last != null && _isPolling ? last : state;
  }

  /// Whether the snapshot poll is currently running — either driven by the
  /// injected ticker or by this repository's own timer.
  bool get _isPolling => _tickerSub != null || _pollTimer != null;

  /// Reads the audio callback's self-measurement over the whole device
  /// session (native issue #722): periods serviced late against the period
  /// deadline, the entry-to-entry starvation detector, and real backend
  /// dropouts.
  ///
  /// **For diagnostics and the warm-up, never for `build()`.** A method
  /// rather than a getter precisely so it does not read like cheap state:
  /// every call crosses the FFI boundary. More importantly, every counter it
  /// returns changes on every audio callback, so feeding it into a widget or
  /// into [state] would make each frame's value unequal to the last, defeat
  /// [looperState]'s dedupe and rebuild the whole UI continuously on an idle
  /// rig. That is why it is not on [LooperState] at all.
  ///
  /// On healthy hardware every field reads zero.
  CallbackWindowStats readCallbackTelemetry() {
    final session = _engine.callbackTelemetry().session;
    return CallbackWindowStats(
      latePeriods: session.latePeriods,
      gapEvents: session.gapEvents,
      xrunTotal: session.xrunTotal,
    );
  }

  /// Frames the audio callback has processed. A running engine whose count
  /// stops moving has a callback that no longer runs, which the running flag
  /// alone does not show (#1519). The native count runs on across stops and
  /// starts; the mock engine's starts again at each start.
  ///
  /// A method for the reason [readCallbackTelemetry] is: it changes on every
  /// callback, so it stays off [state].
  int readFramesProcessed() => _engine.snapshot().framesProcessed;

  /// The player's config: the most recent config passed to [startEngine] or
  /// applied, or `null` before the first successful start. During a warm-up
  /// it is the config the warm-up will open, not the warm-up variant the
  /// device runs, so nothing hydrates or saves the warm-up buffer.
  EngineConfig? get lastEngineConfig => _warmUpTarget ?? _lastEngineConfig;

  /// The engine + miniaudio version string.
  String get engineVersion => _engine.version;

  /// The capture device the engine has open: whose input switches
  /// [readInterfaceInputs] reads. Null while no device is open, so nothing
  /// reaches a card the engine is not running on.
  String? get _interfaceCaptureId {
    final status = state.status;
    if (!status.isConnected || !status.devicePresent) return null;
    return _lastEngineConfig?.captureDeviceId;
  }

  /// Reads the input switches of the interface the engine records from
  /// (#1646): Inst or Line, Pad, Air and 48 V, as the interface holds them,
  /// including changes made with its own buttons. [InterfaceInputs.none]
  /// while the engine has no device open. Reaches the USB device off the
  /// calling isolate.
  Future<InterfaceInputs> readInterfaceInputs() async {
    final id = _interfaceCaptureId;
    if (id == null) return InterfaceInputs.none;
    return interfaceInputsFromEngine(await _engine.readInterfaceInputs(id));
  }

  /// Sets [input]'s level on the interface, and reads it back.
  Future<EngineResult> setInterfaceInputLevel(int input, InputLevel level) =>
      _setInterfaceSwitch(
        InterfaceControl.level,
        input,
        level == InputLevel.inst ? 1 : 0,
      );

  /// Sets [input]'s pad on the interface, and reads it back.
  Future<EngineResult> setInterfaceInputPad(int input, {required bool on}) =>
      _setInterfaceSwitch(InterfaceControl.pad, input, on ? 1 : 0);

  /// Sets [input]'s Air on the interface, and reads it back.
  /// [InputAir.presenceDrive] needs a three-way Air.
  Future<EngineResult> setInterfaceInputAir(int input, InputAir air) =>
      _setInterfaceSwitch(InterfaceControl.air, input, air.index);

  /// Turns 48 V switch [phantomSwitch] (an index into
  /// [InterfaceInputs.phantomSwitches]) on or off, and reads it back. Only
  /// ever on the player's request: nothing in Segno turns phantom power on by
  /// itself.
  Future<EngineResult> setInterfacePhantomPower(
    int phantomSwitch, {
    required bool on,
  }) =>
      _setInterfaceSwitch(InterfaceControl.phantom, phantomSwitch, on ? 1 : 0);

  /// Turns a Focusrite unit's setup (MSD) mode off. The unit shows its
  /// controls once it is power-cycled.
  Future<EngineResult> turnOffInterfaceSetupMode() =>
      _setInterfaceSwitch(InterfaceControl.setupModeOff, 0, 0);

  Future<EngineResult> _setInterfaceSwitch(
    InterfaceControl control,
    int index,
    int value,
  ) async {
    final id = _interfaceCaptureId;
    if (id == null) return EngineResult.notRunning;
    return (await _engine.setInterfaceInput(
      id,
      control: control,
      index: index,
      value: value,
    )).toRepo;
  }

  void _startPolling() {
    // Polling must survive subscribe/cancel cycles (hot restart, a bloc being
    // rebuilt). An injected ticker (tests) is a broadcast stream and can be
    // re-listened; the default uses a recreatable [Timer] because
    // `Stream.periodic` is single-subscription and cannot be re-listened after
    // [_stopPolling] cancels it.
    final ticker = _ticker;
    if (ticker != null) {
      _tickerSub = ticker.listen((_) => _poll());
    } else {
      _pollTimer = Timer.periodic(_pollInterval, (_) => _poll());
    }
    _poll();
  }

  void _stopPolling() {
    unawaited(_tickerSub?.cancel());
    _tickerSub = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    // Only a poll ends the wait, and none comes.
    _clearAllWait?.ready.complete(false);
    _clearAllWait = null;
  }

  /// The current snapshot-poll cadence.
  Duration get pollInterval => _pollInterval;

  /// Updates the snapshot-poll cadence (UI refresh rate). When polling on the
  /// default timer, restarts it at the new [interval] so the change takes
  /// effect immediately; an injected ticker (tests) is unaffected.
  void setPollInterval(Duration interval) {
    if (interval == _pollInterval) return;
    _pollInterval = interval;
    if (_ticker == null && _pollTimer != null) {
      _pollTimer!.cancel();
      _pollTimer = Timer.periodic(_pollInterval, (_) => _poll());
    }
  }

  /// Whether each poll also reads every lane's wet-cache state into
  /// [Lane.cacheState] (R27 debug telemetry).
  ///
  /// Starts off, and stays off until a caller turns it on. While off, every
  /// lane reports a `null` cache state — honestly "not observed" rather than
  /// "live".
  ///
  /// The read itself is one batched engine sweep ([AudioEngine.laneCacheStates]
  /// — a single drain + scheduler pass for ALL lanes, #418), so the residual
  /// cost of leaving this on is one extra sweep per poll on top of the one
  /// `snapshot()` already runs. Still gated, because telemetry nobody renders
  /// should cost nothing: the app scopes it to "the Signal surface is showing
  /// AND the track-indicator preference is on" (`CacheTelemetryScope`), so
  /// the appliance — where the xrun budget is tight — never pays even that
  /// sweep outside the one screen that draws it.
  bool get cacheTelemetryEnabled => _cacheTelemetryEnabled;
  bool _cacheTelemetryEnabled = false;

  /// The last-refreshed per-lane cache states, keyed by `(channel, lane)`, or
  /// empty while telemetry is off.
  ///
  /// [_project] reads THIS rather than the engine, and only [_poll] (plus the
  /// toggle below) refreshes it. That split matters: `_project` also runs from
  /// [_reproject], which fires on every local edit — including each frame of a
  /// dragged FX knob — and re-reading telemetry there would put an engine
  /// drain inside the very gesture `_reproject` exists to keep responsive.
  /// A debug glyph can be one poll tick stale; a knob cannot be janky.
  final Map<(int, int), LaneCacheState> _laneCacheStates = {};

  /// Re-reads every lane's cache state in one batched engine sweep, or clears
  /// the map when telemetry is off. The only place the engine read happens.
  void _refreshCacheTelemetry() {
    _laneCacheStates.clear();
    if (!_cacheTelemetryEnabled) return;
    _laneCacheStates.addAll({
      for (final entry in _engine.laneCacheStates().entries)
        entry.key: entry.value.toRepo,
    });
  }

  /// The tracks whose Transpose render the engine gave up on, so the pitch is
  /// stored and never heard. Refreshed by [_poll] alone, like
  /// [_laneCacheStates].
  final Set<int> _refusedTransposes = {};

  /// Asks the engine only about tracks whose stored pitch is not the one
  /// sounding: a rig with nothing transposed, or with every render landed,
  /// costs no call.
  void _refreshTransposeRefusals(EngineSnapshot snapshot) {
    _refusedTransposes.clear();
    if (snapshot.transposeBypass) return;
    for (final (channel, track) in snapshot.tracks.indexed) {
      final (:stored, :effective) = track.transpose;
      if (stored != effective &&
          _engine.transposeCacheState(channel: channel).toRepo ==
              LaneCacheState.gaveUp) {
        _refusedTransposes.add(channel);
      }
    }
  }

  /// Turns per-lane wet-cache telemetry on or off (see [cacheTelemetryEnabled])
  /// and republishes immediately, so the glyph appears or clears on the toggle
  /// rather than at the next tick.
  ///
  /// **Single-owner:** this is a plain last-writer-wins switch, not a
  /// refcounted resource. Exactly one surface is expected to drive it — today
  /// the app's `CacheTelemetryScope`, which ANDs the track-indicator
  /// preference with "the Signal surface is showing" over its own lifecycle.
  /// A second independent caller would fight the first; give the switch an
  /// ownership model before adding one.
  void setCacheTelemetryEnabled({required bool enabled}) {
    if (enabled == _cacheTelemetryEnabled) return;
    _cacheTelemetryEnabled = enabled;
    // Populate (or drop) the states before republishing, so the toggle shows
    // the real thing immediately instead of a tick of empty glyphs.
    _refreshCacheTelemetry();
    // _reproject, not _poll: this is an out-of-band republish like every other
    // local edit, and it must not run the periodic poll's device supervision.
    _reproject();
  }

  // Null observations are expired callers with native claims still to drain.
  // Admission drains too because normal polling stops without UI subscribers.
  final Map<int, ReceiptObservation?> _pendingReceipts = {};

  // What a request changes in the remembered rig, run as its answer is read:
  // also for an answer that comes after its caller stopped waiting.
  final Map<int, void Function(EngineResult)> _receiptEffects = {};
  bool _drainReceipt(int request) {
    if (!_pendingReceipts.containsKey(request)) return false;
    final result = _engine.readRequestResult(request);
    if (result == null) return false;
    final observation = _pendingReceipts.remove(request);
    _receiptEffects.remove(request)?.call(result.toRepo);
    observation?.complete(result.toRepo);
    return true;
  }

  bool _drainReceipts() {
    var changed = false;
    for (final request in _pendingReceipts.keys.toList()) {
      if (_drainReceipt(request)) changed = true;
    }
    return changed;
  }

  Future<EngineResult> _requestReceipt(
    RequestAdmission Function() admit, {
    Duration timeout = ReceiptObservation.defaultTimeout,
    void Function(EngineResult)? settled,
  }) {
    _drainReceipts();
    final admission = admit();
    if (!admission.result.isOk) {
      return Future.syncValue(admission.result.toRepo);
    }
    final observation = ReceiptObservation(timeout: timeout);
    _pendingReceipts[admission.request] = observation;
    if (settled != null) _receiptEffects[admission.request] = settled;
    _watchReceipt(
      observation,
      settle: () => _drainReceipt(admission.request),
      expire: () {
        _pendingReceipts[admission.request] = null;
        observation.complete(EngineResult.notReady);
      },
    );
    return observation.wait(
      pollInterval: const Duration(milliseconds: 10),
      attempts: timeout.inMilliseconds ~/ 10,
    );
  }

  /// How long one pass of track [channel]'s own loop takes as it plays now:
  /// its Speed and the tempo it follows are counted (SEG-192). Null for an
  /// empty track or a stopped engine.
  double? passSeconds(int channel) {
    final snapshot = _engine.snapshot();
    if (channel < 0 || channel >= snapshot.tracks.length) return null;
    final track = snapshot.tracks[channel];
    final framesPerSecond = track.headRate * snapshot.sampleRate;
    if (track.lengthFrames <= 0 || framesPerSecond <= 0) return null;
    return track.lengthFrames / framesPerSecond;
  }

  /// The beats left, at least 1, before the stop at a pass's end that waits on
  /// track [channel] lands (SEG-201). Counted on the loop's own beats where it
  /// has them, else on the tempo. `0` with no such stop, or no beat to count.
  int beatsToPassEnd(int channel) {
    final snapshot = _engine.snapshot();
    final track = snapshot.tracks.elementAtOrNull(channel);
    final looper = state;
    final bpm = looper.loopBpm ?? looper.transport.tempoBpm;
    if (track?.wait?.toRepo != TrackWait.end ||
        bpm <= 0 ||
        snapshot.sampleRate <= 0) {
      return 0;
    }
    final beats = track!.waitFrames * bpm / (60 * snapshot.sampleRate);
    return math.max(1, (beats - 1e-6).ceil());
  }

  /// Completes with the exact callback outcome, never queue acceptance alone.
  Future<EngineResult> toggleFade({
    required int channel,
    required double seconds,
  }) => _requestReceipt(
    () => _engine.toggleFade(channel: channel, seconds: seconds),
  );

  /// Fades track [channel] to full level ([fadeIn]) or to silence, however
  /// often it is asked: one already there or on its way keeps its time.
  /// Completes with the exact callback outcome.
  Future<EngineResult> fadeTo({
    required int channel,
    required bool fadeIn,
    required double seconds,
  }) => _requestReceipt(
    () => _engine.fadeTo(channel: channel, fadeIn: fadeIn, seconds: seconds),
  );

  /// Restores one coherent image to its observed native material lifetime.
  Future<EngineResult> installFade({
    required int channel,
    required FadeImage image,
  }) => _requestReceipt(
    () => _engine.installFade(channel: channel, image: image.toEngine),
  );

  /// Flips the read direction of track [channel]'s recorded material at its
  /// current position (Reverse, #1162). Completes with the exact callback
  /// outcome: [EngineResult.invalid] for an empty or writing track,
  /// [EngineResult.notReady] while an arm or launch is pending on it. The
  /// projection's `Track.reversed` follows the published direction.
  Future<EngineResult> toggleReverse({required int channel}) =>
      _requestReceipt(() => _engine.toggleReverse(channel: channel));

  /// Doubles or halves track [channel] as one history entry (#1168).
  /// Completes with the exact callback outcome; refused before any change
  /// with [EngineResult.modeMismatch], [EngineResult.capacity],
  /// [EngineResult.invalid] or [EngineResult.notReady] (also while a
  /// Session is being applied). [undo] restores the other length; the
  /// projection's `Track.lengthFrames`, `multiple` and `syncDivisor` follow.
  Future<EngineResult> editLength({
    required int channel,
    required LengthEdit edit,
  }) {
    if (_transportReserved || _bounceTracks.contains(channel)) {
      return Future.syncValue(EngineResult.notReady);
    }
    return _requestReceipt(
      () => _engine.editLength(channel: channel, edit: edit.toEngine),
    );
  }

  /// Installs an explicit direction (Session recall, before the commit).
  Future<EngineResult> installReverse({
    required int channel,
    required bool reversed,
  }) => _requestReceipt(
    () => _engine.installReverse(channel: channel, reversed: reversed),
  );

  /// Plays every recorded track at [factor] of its recorded speed, its pitch
  /// following (Speed, #1179). Completes with the exact callback outcome:
  /// [EngineResult.notReady] while any track records, overdubs, is armed or
  /// launching, or a count-in runs. A request for the factor in force is
  /// accepted and changes nothing. [LooperState.speed] follows the published
  /// factor; while it is not [SpeedFactor.normal], [record] refuses a record
  /// or punch-in with [EngineResult.transformed].
  Future<EngineResult> setSpeed(SpeedFactor factor) =>
      _requestReceipt(() => _engine.setSpeed(factor.toEngine));

  /// Steps track [channel]'s Transpose by [delta] semitones (+1 or -1,
  /// #1179). Completes with the exact callback outcome: [EngineResult.capacity]
  /// at +-12 (nothing changes), refusals as [toggleReverse]'s. The pitch is
  /// heard once the track's render lands; `Track.transpose` projects both the
  /// stored pitch and the one sounding, so the wait is visible.
  Future<EngineResult> transposeTrack({
    required int channel,
    required int delta,
  }) => _requestReceipt(
    () => _engine.transposeStep(channel: channel, delta: delta),
  );

  /// Installs an explicit pitch, -12..12 semitones (Session recall, before
  /// the commit).
  Future<EngineResult> installTranspose({
    required int channel,
    required int semitones,
  }) => _requestReceipt(
    () => _engine.installTranspose(channel: channel, semitones: semitones),
  );

  /// Bypasses every track's Transpose, stored pitches kept, or restores it.
  /// [LooperState.transposeBypass] follows the published flag.
  Future<EngineResult> setTransposeBypass({required bool bypassed}) =>
      _requestReceipt(() => _engine.setTransposeBypass(bypassed: bypassed));

  /// Plays every track as recorded, its Quantize setting kept, or corrected
  /// again (SEG-306). [LooperState.loopQuantizeBypass] follows the published
  /// flag.
  Future<EngineResult> setLoopQuantizeBypass({required bool bypassed}) =>
      _requestReceipt(() => _engine.setLoopQuantizeBypass(bypassed: bypassed));

  void _watchReceipt(
    ReceiptObservation observation, {
    required bool Function() settle,
    required void Function() expire,
  }) {
    observation.start(
      settle: settle,
      expire: expire,
      publish: () => _reproject(forcePublication: true),
    );
  }

  bool _observeSettingsReceipts() {
    var changed = _drainReceipts();
    for (final observation in [
      _oneShot.observation,
      _followTempo.observation,
      _pitchMode.observation,
      _loopQuantize.observation,
      _clickVolume.observation,
      _clickMode.observation,
      _recordStart.observation,
      _timing.observation,
      _length.observation,
      _mix.observation,
      _clock.observation,
    ]) {
      if (observation?.check() ?? false) changed = true;
    }
    return changed;
  }

  void _poll() {
    final receiptsSettled = _observeSettingsReceipts();
    _drainHistoryFx();
    final snapshot = _snapshotAndSettleImages();
    _engineSnapshots?.add(snapshot);
    _publishMeters(snapshot);
    _makeWaitingRecord();
    _refreshCacheTelemetry();
    _refreshTransposeRefusals(snapshot);
    final tempo = (snapshot.tempoBpm, snapshot.tempoSource.toRepo);
    // An engine that is not open yet reads no tempo until the replay lands.
    if (snapshot.isRunning && snapshot.devicePresent && tempo != _polledTempo) {
      _polledTempo = tempo;
      _tempoBpm = tempo.$1;
      _tempoSource = tempo.$2;
    }
    _superviseDevice(devicePresent: snapshot.devicePresent);
    _settleLatencyWait(snapshot);
    _settlePendingClearUndos();
    _settleClearAllWait(snapshot);
    _restoreClock();
    // Remember retired restore points even when no Undo is waiting. A later
    // clear must not re-form an obsolete group.
    _intactClearGroup();
    _dropLostBounces(snapshot);
    _sendEmptyLaneImages(snapshot);
    final next = _project(snapshot);
    _rememberLooperMode(next, snapshot.looperMode.toRepo);
    // Before the return: a tail that ends makes room and changes no state.
    _fitThrough(settled: fxRecipesSettled, snapshot: snapshot);
    // Settlement also reaches persistence when the visible state is unchanged.
    if (next == _last && !receiptsSettled) {
      _publishPlayhead(snapshot);
      return;
    }
    _last = next;
    _forgetEmptyWaveforms(next);
    // Before listeners see it: `auto` monitors resolve against the arm state
    // this projection just moved, and the gate should open on the same frame
    // the track arms rather than one behind it.
    _reconcileAutoMonitors();
    _controller.add(next);
    // After the state, so a playhead never reaches a widget ahead of the
    // track facts it belongs to (a take that just closed, a cleared track).
    _publishPlayhead(snapshot);
  }

  /// Re-projects and emits immediately (deduped), skipping the device
  /// supervision the periodic poll does. Used so a local edit — e.g. a lane FX
  /// param the UI drives — reflects on the next frame rather than waiting for
  /// the next poll tick (which would make a dragged knob feel a tick behind).
  void _reproject({bool forcePublication = false}) {
    final receiptsSettled = _observeSettingsReceipts();
    final snapshot = _snapshotAndSettleImages();
    _fitThrough(snapshot: snapshot);
    _sendEmptyLaneImages(snapshot);
    final next = _project(snapshot);
    _rememberLooperMode(next, snapshot.looperMode.toRepo);
    // Settlement also reaches persistence when the visible state is unchanged.
    if (!forcePublication && next == _last && !receiptsSettled) {
      return;
    }
    _last = next;
    _forgetEmptyWaveforms(next);
    _reconcileAutoMonitors();
    _controller.add(next);
    // As a poll does: a take this projection starts or ends is never drawn
    // with the playhead of the one before it.
    _publishPlayhead(snapshot);
  }

  /// Watches the pinned device's presence each poll. When a pinned device goes
  /// absent (and the user did not stop the engine), it begins polling
  /// enumeration on the reconnect ticker/timer; when it reappears it stops and
  /// restarts the engine on that device. System default ('' device ids) is
  /// never auto-restarted. Cheap on the hot path: only a bool is checked here;
  /// the expensive enumeration runs on the slower reconnect cadence.
  void _superviseDevice({required bool devicePresent}) {
    if (!_isPinned || !_intendRunning) return;
    if (!devicePresent && !_isReconnecting) {
      _startReconnectPolling();
    } else if (devicePresent && _isReconnecting) {
      _stopReconnectPolling();
    }
  }

  /// Whether the last successful start pinned a specific device (vs the system
  /// default, which is never auto-restarted on transient loss).
  bool get _isPinned {
    final config = _lastEngineConfig;
    return config != null &&
        (config.playbackDeviceId.isNotEmpty ||
            config.captureDeviceId.isNotEmpty);
  }

  void _startReconnectPolling() {
    _lastAttemptSignature = null; // a fresh loss may retry immediately
    // A new loss episode: whatever the previous reopen decided about the
    // loops is not what THIS return will mean. A return the backend produces
    // on its own (a reroute, an interruption ending) reopens nothing and must
    // read as a plain restore, not re-raise a stale "tracks dropped" or
    // "loops cleared" notice over an intact rig.
    _lastReopen = null;
    _reopenVerdictPending = false;
    _armReconnect();
  }

  /// Starts the reconnect poll, once: a second call while it runs would
  /// orphan the first subscription.
  void _armReconnect() {
    if (_isReconnecting) return;
    final ticker = _reconnectTicker;
    if (ticker != null) {
      _reconnectSub = ticker.listen((_) => _attemptReconnect());
    } else {
      _reconnectTimer = Timer.periodic(
        _reconnectInterval,
        (_) => _attemptReconnect(),
      );
    }
  }

  void _stopReconnectPolling() {
    unawaited(_reconnectSub?.cancel());
    _reconnectSub = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  /// Reopens the pinned device once it reappears in enumeration. A reopen is
  /// attempted at most once per distinct device list: if it fails, we wait for
  /// the list to change (e.g. a re-plug) before retrying, so a present-but-
  /// unopenable device cannot thrash the engine. (Engine calls are synchronous,
  /// so no re-entrancy guard is needed.)
  ///
  /// A refused attempt is not an attempt: while the admission predicate holds
  /// the engine open (a Session apply, a boot fence, a settings recovery) the
  /// device list is NOT recorded as tried and the dead device is NOT released,
  /// so the next admissible tick reopens on the very same list. Recording the
  /// signature before the refusal used to suppress every later attempt until
  /// the hardware was re-plugged.
  void _attemptReconnect() {
    final config = _lastEngineConfig;
    if (config == null || !_isPinned) {
      _stopReconnectPolling();
      return;
    }
    if (_startRefused) return;
    final devices = _engine
        .enumerateDevices()
        .map(audioDeviceFromEngine)
        .toList();
    if (!_pinnedDevicesPresent(config, devices)) {
      return; // still absent — keep waiting
    }
    final signature = devices
        .map((d) => '${d.isInput ? 'i' : 'o'}:${d.id}')
        .join('|');
    if (signature == _lastAttemptSignature) return; // already tried this set
    // Release the dead device with a RAW stop (not stopEngine(), which would
    // clear _intendRunning and disarm this supervisor), then reopen through
    // the engine's material-preserving path (#1140): the recorded loops come
    // back stopped, and the remembered rig (lanes, monitors, mix, effects,
    // output gate, hosted plugins) is replayed onto them exactly as after a
    // start. The reopen discards queued commands, so its retire step cancels
    // their waiters before the confirmed settings replay, without disarming
    // reconnect supervision.
    _engine.stop();
    _lastAttemptSignature = signature;
    // A returning interface warms up again (#1533): the player's config
    // opens once the console has settled ([finishWarmUp]).
    final target = _warmUpTarget ?? _refusedTarget ?? config;
    // A config that needs none comes back still owing an offset that was
    // owed when the interface left (#1541).
    final reopened = target.needsWarmUp
        ? _reopenEngine(target.warmUp, warmUpTarget: target)
        : _reopenEngine(target, owesOffset: _offsetOwed);
    if (reopened.isOk) {
      _stopReconnectPolling();
    }
  }

  /// Whether every pinned device id in [config] is present in [devices]. An
  /// empty id (system default) is always considered present.
  bool _pinnedDevicesPresent(EngineConfig config, List<AudioDevice> devices) {
    bool present(String id, {required bool isInput}) =>
        id.isEmpty || devices.any((d) => d.isInput == isInput && d.id == id);
    return present(config.playbackDeviceId, isInput: false) &&
        present(config.captureDeviceId, isInput: true);
  }

  LooperState _project(EngineSnapshot s) => LooperState(
    mixGeneration: _mixGeneration,
    // As last settled: [undo] and the poll settle the group just before
    // they project.
    undoableClearTracks: {..._clearGroup, ..._clearGroupPending},
    redoableClearAll:
        _clearRedoGroup.every(
          (channel) => _engine.redoReclears(channel: channel),
        )
        ? _clearRedoGroup
        : const {},
    undoableBounceTracks: _groupedBounceTracks(s, redo: false),
    redoableBounceTracks: _groupedBounceTracks(s, redo: true),
    undoableClear: _clearGroup.isEmpty && _clearGroupPending.isEmpty
        ? UndoableClear.none
        : _clearGroupIsAll
        ? UndoableClear.all
        : UndoableClear.track,
    editedSinceClear: _editedSinceClear(s),
    tuner: TunerReading(
      hz: s.tunerHz,
      confidence: s.tunerConfidence,
      input: s.tunerInput,
      muteMask: s.tunerMuteMask,
    ),
    transport: TransportState(
      deviceRunning: s.isRunning,
      masterLengthFrames: s.masterLengthFrames,
      // While the beat analysis decides a free take's bars (#1936), the
      // length's reading is provisional: no tempo and no bars until the
      // answer, a few milliseconds later, so the figures never flip.
      tempoBpm: s.tempoSettling ? 0 : s.tempoBpm,
      tempoSource: s.tempoSettling ? TempoSource.none : s.tempoSource.toRepo,
      tsNum: s.tsNum,
      tsDen: s.tsDen,
      syncTempo: s.syncTempo,
      quantizeDiv: s.quantizeDiv.toRepo,
      loopBars: s.tempoSettling ? 0 : s.loopBars,
      tempoSettling: s.tempoSettling,
      loopBeats: s.tempoSettling ? 0 : s.loopBeats,
      currentBeat: s.currentBeat,
      // Raw mode may change before the callback publishes its command fence.
      // Every repository consumer observes the same receipt-confirmed choice.
      clickMode: _clickMode.live,
      clickMask: s.clickMask,
      clickVolume: s.clickVolume,
      // The repository's own re-apply cache, like the record start settings
      // below: the engine's mirror reads 0 while it is stopped (nothing is
      // pushed to a stopped engine) and lands a block late while it runs,
      // and the cubits that own the setting follow this value.
      countInBars: _recordStart.live.countInBars,
      countingIn: s.countingIn,
      countInBeatsLeft: s.countInBeatsLeft,
      looperMode: s.looperMode.toRepo,
      // The crown every surface draws: the engine's designation when that
      // track holds a completed take, otherwise the lowest track that does
      // (the designation survives its own clear while a sibling plays, so
      // its re-record re-establishes it), and none for an empty session.
      primaryTrack: resolvedPrimaryTrack(s.primaryTrack, s.tracks),
      primaryDesignation: s.primaryTrack,
      rhythmTracks: _rhythmTracks,
      songQueuedTrack: s.songQueuedTrack,
      songQueueProgress: s.songQueueProgress,
      songLastSection: s.songLastSection,
      songQueueRecord: s.songQueueRecord,
      recDub: _recDub,
      // The record start and decay defaults are the repository's own
      // re-apply caches (what a stopped engine would be given on start);
      // the caches mirror the engine's count-in and Sound start exclusion
      // ([setRecordStartSettings]), so they read right while the
      // engine is stopped and in the mock flavour, which reports neither.
      quantize: _quantize,
      autoRecord: _recordStart.live.soundStart,
      overdubDecay: _overdubDecay,
      defaultOneShot: defaultOneShot,
      defaultLengthPresetBars: _defaultLengthPreset,
      recordTiming: RecordTiming.of(
        quantize: _quantize,
        division: _quantizeDiv,
      ),
      clock: s.clockSync.toRepo,
    ),
    tracks:
        _importTracks ??
        [
          for (var i = 0; i < s.tracks.length; i++)
            Track(
              channel: i,
              state: s.tracks[i].state.toRepo,
              fade: s.tracks[i].fade.toRepo,
              reversed: s.tracks[i].reversed,
              headRate: s.tracks[i].headRate,
              transpose: s.tracks[i].transpose,
              transposeRefused: _refusedTransposes.contains(i),
              followTempoOverride: _followTempo.live.overrides[i],
              pitchModeOverride: _pitchMode.live.overrides[i],
              loopQuantizeOverride: _loopQuantize.live.overrides[i],
              loopQuantizeState: s.tracks[i].loopQuantizeState.toRepo,
              pitchEffectiveCents: s.tracks[i].pitchEffectiveCents,
              // An untouched live fader is unity. Native volume already
              // includes
              // source balance, which must never become a second saved level.
              volume: _trackVolume[i] ?? 1,
              muted: s.tracks[i].muted,
              pan: _trackPan[i] ?? 0,
              solo: s.tracks[i].solo,
              lengthFrames: s.tracks[i].lengthFrames,
              undoDepth: s.tracks[i].undoDepth,
              clearRestore: s.tracks[i].clearRestore,
              redoDepth: s.tracks[i].redoDepth,
              peelDepth: s.tracks[i].peelDepth,
              historySeq: s.tracks[i].historySeq,
              layerInFlight: s.tracks[i].layerInFlight,
              pending: s.tracks[i].pending,
              pendingLaunch: s.tracks[i].pendingLaunch?.toRepo,
              pendingTrigger: ArmTrigger.fromCode(s.tracks[i].pendingTrigger),
              wait: s.tracks[i].wait?.toRepo,
              waitProgress: s.tracks[i].waitProgress,
              lengthPresetBars: _effectiveLengthPreset(i),
              lengthPresetOverride: _trackLengthPreset[i],
              recordTimingOverride: _trackRecordTiming[i],
              overdubDecayOverride: _trackOverdubDecay[i],
              oneShot: _oneShot.live.effective(i),
              oneShotOverride: _oneShot.live.overrides[i],
              multiple: s.tracks[i].multiple,
              syncDivisor: s.tracks[i].syncDivisor,
              inputMask: s.tracks[i].inputMask,
              outputMask: s.tracks[i].outputMask,
              lanes: [
                for (var l = 0; l < s.tracks[i].lanes.length; l++)
                  Lane(
                    inputChannel: s.tracks[i].lanes[l].inputChannel,
                    outputMask: s.tracks[i].lanes[l].outputMask,
                    volume: _laneVolume[(i, l)] ?? 1,
                    pan: s.tracks[i].lanes[l].pan,
                    imagePan: _laneBasePan[(i, l)] ?? 0,
                    // A take whose image is still publishing already came
                    // from its input; a save taken now must not lose it.
                    recordedInput:
                        _pendingImages[i]?.sources[(i, l)] ??
                        _laneSource[(i, l)] ??
                        -1,
                    balance: _laneBalance[(i, l)] ?? 1,
                    muted: s.tracks[i].lanes[l].muted,
                    mutedByStop:
                        s.tracks[i].lanes[l].muted &&
                        (_stopMuted[(i, l)] ?? false),
                    lengthFrames: s.tracks[i].lanes[l].lengthFrames,
                    effects: _laneEffects[(i, l)] ?? const [],
                    chainEnabled: laneChainEnabled(i, l),
                    inheritedFrom: _laneChainMeta[(i, l)] ?? const [],
                    inputChainDiverges: laneChainDivergesFromInput(i, l),
                    // From the last refresh, never a fresh engine read — see
                    // [_laneCacheStates] for why _project must stay cheap.
                    cacheState: _laneCacheStates[(i, l)],
                  ),
              ],
              effects: _trackEffects[i] ?? const [],
              chainEnabled: trackChainEnabled(i),
              monitorThrough: monitorThrough(i),
              monitorThroughHeld: monitorThroughHeld(i),
            ),
        ],
    outputChains: allOutputChains(),
    allTracksChain: allTracksChainEnvelope(),
    fxHeld: Set.unmodifiable({
      for (final at in _fxHeld)
        if (_chainAt(at).isNotEmpty) at,
    }),
    fxHoldNotice: List.unmodifiable([
      for (final at in _fxHoldNotice)
        if (fxChainHeld(at)) at,
    ]),
    missingInputs: _missingInputs(s),
    missingOutputs: _missingOutputs(s),
    liveSources: _liveSources(s),
    armedTrack: _armedTrack,
    inputSetup: _inputSetup,
    outputSetup: _outputSetup,
    laneInputs: Map.unmodifiable(_laneInput),
    laneOutputs: Map.unmodifiable(_laneOutput),
    laneCounts: Map.unmodifiable(_laneCount),
    recordingInputLocks: Set.unmodifiable({
      ..._pendingImages.keys,
      for (var ch = 0; ch < s.tracks.length; ch++)
        if (s.tracks[ch].pending ||
            s.tracks[ch].state == engine.TrackState.recording ||
            s.tracks[ch].state == engine.TrackState.overdubbing)
          ch,
    }),
    speed: s.speed.toRepo,
    transposeBypass: s.transposeBypass,
    recordedTempoBpm: s.recordedTempoBpm,
    tempoFollow: s.tempoFollow.toRepo,
    defaultFollowTempo: _followTempo.live.defaultValue,
    defaultPitchMode: _pitchMode.live.defaultValue,
    defaultLoopQuantize: _loopQuantize.live.defaultValue,
    loopQuantizeBypass: s.loopQuantizeBypass,
    outputBusCount: s.outputBusCount,
    tailResetRev: s.tailResetRev,
    status: EngineStatus(
      deviceName: _engine.deviceName,
      sampleRate: s.sampleRate,
      bufferFrames: s.bufferFrames,
      inputChannels: s.inputChannels,
      outputChannels: s.outputChannels,
      latencyState: latencyStateFromEngine(s.latencyState),
      measuredLatencyMs: s.measuredLatencyMs,
      xrunCount: s.xrunCount,
      isConnected: s.isRunning,
      devicePresent: s.devicePresent,
      excludedInputMask: s.excludedInputMask,
      inputClipMask: s.inputClipMask,
      recordOffsetFrames: s.recordOffsetFrames,
      fxAddedLatencyFrames: s.fxAddedLatencyFrames,
      reopen: _lastReopen,
      warmingUp: _warmUpTarget != null,
      recordOffsetOwed: _offsetOwed,
    ),
    // From the repository's own re-apply CACHE, not `s.outputEnabledMask`, on
    // the same reasoning as the quantize override above: the gate is re-applied
    // at every start, so while the engine is STOPPED its snapshot still reports
    // every output on. A session that loaded with outputs gated would then read
    // as audible until the device opened — and the Audio face's silence banner
    // is drawn straight off this mask.
    outputEnabledMask: _outputEnabledMask,
  );

  /// The gate as a mask: default-on, with a bit cleared per remembered off
  /// entry. Bits past the mask's own width stay set — a stored off-state for
  /// an output this rig has not got gates nothing.
  int get _outputEnabledMask {
    var mask = 0xFFFFFFFF;
    _outputEnabled.forEach((output, enabled) {
      if (!enabled && output >= 0 && output < 32) mask &= ~(1 << output);
    });
    return mask;
  }

  /// Enumerates the host's audio devices (playback + capture) for the picker.
  List<AudioDevice> devices() =>
      _engine.enumerateDevices().map(audioDeviceFromEngine).toList();

  /// Whether a device (re)open must be refused right now: a Session apply or
  /// boot fence is up, or a settings owner still owes its recovery. The one
  /// predicate [startEngine], [_reopenEngine] and the reconnect supervisor
  /// share, so a refused attempt is refused the same way everywhere.
  bool get _startRefused =>
      _applyingSessionRevision != null ||
      _sessionBootStartBlocked ||
      _mixRecoveryStartBlocked;

  /// Opens the audio device and starts processing.
  ///
  /// With [warmUp] (#1533), a [config] whose buffer is smaller than
  /// [kWarmUpBufferFrames] opens as its warm-up variant
  /// ([EngineConfig.warmUp]) instead: the same rate and device with the
  /// largest buffer, every output silent and the transport closed
  /// ([EngineStatus.warmingUp]) until [finishWarmUp] opens [config] itself.
  /// The boot auto-start and the boot-time recovery start this way. A
  /// [config] that needs no warm-up opens as it is, with its record offset
  /// owed ([EngineStatus.recordOffsetOwed], #1541).
  EngineResult startEngine(EngineConfig config, {bool warmUp = false}) =>
      _startEngine(config, warmUp: warmUp, owesOffset: warmUp);

  /// [startEngine]; with [owesOffset], a config that opens as it is owes
  /// its record offset.
  EngineResult _startEngine(
    EngineConfig config, {
    bool warmUp = false,
    bool owesOffset = false,
  }) {
    if (_startRefused) return EngineResult.notReady;
    _retireEngineLifetime();
    final replayedPriorEngine = _hasOpenedEngine;
    final warm = warmUp && config.needsWarmUp;
    final opened = warm ? config.warmUp : config;
    final result = _engine.start(engineConfigToEngine(opened));
    if (!result.isOk) return result.toRepo;
    // A deliberate start, not a reconnect — unless the last reconnect's
    // replay rolled back before its verdict could be shown.
    if (!_reopenVerdictPending) _lastReopen = null;
    _reopenVerdictPending = false;
    if (_audioCleared(_engine.snapshot())) _importTracks = null;
    final foldedHistory = _foldHistoryFxAtQuiescence();
    return _replayRig(
      opened,
      warmUpTarget: warm ? config : null,
      owesOffset: owesOffset && !warm,
      replayedPriorEngine: replayedPriorEngine,
      foldedHistory: foldedHistory,
    );
  }

  /// Reopens the pinned device after a loss WITHOUT discarding the recorded
  /// loops (#1140): the engine's own `reopen` keeps every lane's PCM, history,
  /// multiples and Fade envelopes at the same negotiated sample rate and loop
  /// cap, brings the content tracks back stopped at the loop head, drops only
  /// a take that was still capturing or a track whose Clear/Undo/Redo/cancel
  /// never applied (reported in [EngineReopened.droppedTracks]), and clears
  /// everything exactly as a start would only when the device came back at
  /// another rate or cap. The remembered rig is replayed as after any start.
  ///
  /// Dart-side history state follows the engine's verdict: on a full
  /// retention nothing is folded — the native history survived, so pending
  /// Clear/Undo recipes republish after the replay; on a partial retention
  /// only the dropped tracks' history is folded; on a clear the whole fold a
  /// start performs runs. Same admission predicate as [startEngine]; retired
  /// settings waiters complete `notReady` once; `mixGeneration` steps once;
  /// `sessionRevision` is untouched (only a Session load moves it);
  /// [fxReplayConfirmed] fires after the replayed recipes confirm.
  ///
  /// The verdict rides [EngineStatus.reopen] for the device return that
  /// follows. A replay refusal rolls the start back through [stopEngine], so
  /// no such return comes; the verdict is then carried through the next
  /// successful [startEngine] (see [_reopenVerdictPending]) and surfaced by
  /// the audio setup's re-apply instead.
  ///
  /// [config] is what the device opens; [warmUpTarget], when given, is the
  /// player's config that [config] warms up for (#1533). With [owesOffset]
  /// the opened config owes its record offset (#1541).
  EngineResult _reopenEngine(
    EngineConfig config, {
    bool keepMaterial = false,
    EngineConfig? warmUpTarget,
    bool owesOffset = false,
  }) {
    if (_startRefused) return EngineResult.notReady;
    // The stopped engine still reports the rate the loops were recorded at.
    final previous = _engine.snapshot();
    final previousRate = previous.sampleRate;
    _rememberClockTempo(previous);
    // A verdict an earlier attempt left pending (its open failed after
    // clearing, or its replay rolled back): what this reopen reports must
    // not hide it behind a "retained" over material that is already gone.
    final pending = _reopenVerdictPending ? _lastReopen : null;
    _retireEngineLifetime();
    final reopened = _engine.reopen(
      engineConfigToEngine(config, keepMaterial: keepMaterial),
    );
    _lastOpenedRate = reopened.openedRate;
    // Refused before anything was settled: the loops are as they were.
    if (reopened.result == engine.EngineResult.wouldClear) {
      return reopened.result.toRepo;
    }
    if (!reopened.result.isOk) {
      // A failed open has already settled the material per its outcome
      // (`le_engine_reopen`): a clear is a fact the player must be told at
      // the next start (rule 3), whatever the open did not manage.
      if (!reopened.outcome.keepsMaterial) {
        _lastReopen = _moreLost(
          pending,
          EngineReopened(
            outcome: reopened.outcome.toRepo,
            droppedTracks: reopened.droppedTracks,
            previousSampleRate: previousRate,
            sampleRate: _engine.snapshot().sampleRate,
          ),
        );
        _reopenVerdictPending = true;
      }
      return reopened.result.toRepo;
    }
    final snapshot = _engine.snapshot();
    final verdict = EngineReopened(
      outcome: reopened.outcome.toRepo,
      droppedTracks: reopened.droppedTracks,
      previousSampleRate: previousRate,
      sampleRate: snapshot.sampleRate,
    );
    _lastReopen = _moreLost(pending, verdict);
    final foldedHistory = switch (verdict.outcome) {
      ReopenOutcome.retained => const <(int, int)>{},
      ReopenOutcome.retainedPartial => _foldHistoryFxForChannels(
        verdict.droppedChannels.toSet(),
      ),
      ReopenOutcome.clearedRate ||
      ReopenOutcome.clearedCap => _foldHistoryFxAtQuiescence(),
    };
    // An import the engine dropped (its commit never applied) or a cleared
    // rig: the staged public vector no longer describes anything.
    if (!verdict.retainedAll || _audioCleared(snapshot)) _importTracks = null;
    final result = _replayRig(
      config,
      warmUpTarget: warmUpTarget,
      owesOffset: owesOffset && warmUpTarget == null,
      replayedPriorEngine: true,
      foldedHistory: foldedHistory,
    );
    // The surviving tracks' pending history recipes publish on top of the
    // replayed chains, now that no replay target is pending on them.
    if (result.isOk && verdict.keepsMaterial) _drainHistoryFx();
    // Rolled back: the device will not read present again until a deliberate
    // start, which must still tell the player what this reopen did.
    // Held for the next deliberate start only while nothing is open to
    // report it; an open rig reports it on its own status.
    _reopenVerdictPending = !result.isOk;
    return result;
  }

  /// Applies [config] to the audio device, keeping the recorded loops where
  /// the engine can (#1270 Part 3a, D1).
  ///
  /// On a running engine the device is released and reopened through the
  /// material-preserving path a reconnect uses ([_reopenEngine], #1140): a
  /// buffer change, or a device change at the same negotiated rate, keeps the
  /// loops (stopped), and [AudioApplyResult.reopen] says what the reopen did.
  /// A stopped engine is started.
  ///
  /// While a track holds material the reopen may not clear it (#1270 Part
  /// 3b): a config the device would open at another rate is refused
  /// ([EngineResult.wouldClear], [AudioApplyResult.refusedRate] naming that
  /// rate) and the previous config is reopened, the loops untouched.
  ///
  /// [config] is the player's own, so an apply that opens it ends a warm-up
  /// (#1533); a refused one puts the warm-up back as it was. Whatever config
  /// the apply leaves open owes its record offset (#1541), unless it is that
  /// warm-up.
  ///
  /// When [config] cannot be opened, the previous config is reopened the same
  /// way and the result is [AudioApplyStatus.refused]; when that fails too,
  /// [AudioApplyStatus.failed] with the engine stopped. A refused admission
  /// (a Session apply, a boot fence, a settings recovery) changes nothing and
  /// reads as refused.
  AudioApplyResult applyAudioConfig(EngineConfig config) {
    if (_startRefused) {
      return const AudioApplyResult(
        status: AudioApplyStatus.refused,
        result: EngineResult.notReady,
      );
    }
    // What runs now, and what it warms up for when it is a warm-up: a
    // refused config puts back exactly that.
    final previous = _lastEngineConfig;
    final previousTarget = _warmUpTarget;
    if (!_intendRunning || previous == null) {
      final result = _startEngine(config, owesOffset: true);
      return AudioApplyResult(
        status: result.isOk
            ? AudioApplyStatus.applied
            : AudioApplyStatus.failed,
        result: result,
      );
    }
    // A RAW stop, as a reconnect does: stopEngine() would fold the history
    // and disarm the supervisor for what is only a reopen.
    final keepMaterial = state.hasContent;
    _engine.stop();
    if (!_reopenVerdictPending) _lastReopen = null;
    final result = _reopenEngine(
      config,
      keepMaterial: keepMaterial,
      owesOffset: true,
    );
    final refusedRate = result == EngineResult.wouldClear ? _lastOpenedRate : 0;
    if (result.isOk) {
      // The device answered: nothing is lost any more.
      _stopReconnectPolling();
      return _applyOutcome(AudioApplyStatus.applied, result, _lastReopen);
    }
    // What the failed attempt did with the loops, when it said.
    final attempt = _lastReopen;
    if (!_intendRunning) {
      // The device opened but the replay refused and rolled back through
      // stopEngine(), as a refused reconnect does: the rig is stopped, and
      // reopening the previous config over the folded history is not a
      // state anything was built for.
      return _applyOutcome(AudioApplyStatus.failed, result, attempt);
    }
    // The new config would not open. Put the previous one back, keeping the
    // loops the same way.
    // A wouldClear left the device closed; any other failure may have too.
    _engine.stop();
    if (!_reopenVerdictPending) _lastReopen = null;
    final back = _reopenEngine(
      previous,
      keepMaterial: keepMaterial,
      warmUpTarget: previousTarget,
      owesOffset: true,
    );
    final verdict = _moreLost(attempt, _lastReopen);
    if (back.isOk) {
      _stopReconnectPolling();
      return _applyOutcome(
        AudioApplyStatus.refused,
        result,
        verdict,
        refusedRate: refusedRate,
      );
    }
    if (_isPinned && _intendRunning) {
      // Neither opened (no replay rolled back): keep the previous config
      // pinned and the running intent set, and supervise it exactly as after
      // an interface loss (D17). Disarming here would leave the console
      // silent until someone opened setup.
      _lastAttemptSignature = null;
      _armReconnect();
      // A clear either attempt made is told when the interface comes back:
      // it rides the verdict the supervisor's reopen reports (rule 3).
      _lastReopen = verdict;
      _reopenVerdictPending = verdict != null && !verdict.retainedAll;
      _reproject();
      return AudioApplyResult(
        status: AudioApplyStatus.waiting,
        result: result,
        reopen: verdict,
      );
    }
    stopEngine();
    return _applyOutcome(AudioApplyStatus.failed, result, verdict);
  }

  /// Ends a warm-up (#1533): reopens the device at the player's config
  /// ([lastEngineConfig]) through [applyAudioConfig], keeping the loops, and
  /// lets it be heard. Called once the console has settled.
  ///
  /// Applied: the player's config runs. Refused (the device would not open
  /// it): the warm-up config runs again, since a console left silent is
  /// worse; the outcome says what was asked and the audio setup names both.
  /// Either way what runs owes its record offset (#1541): silent, with the
  /// transport closed, until the audio setup sets it, measuring it first
  /// when that device, rate and buffer have none saved. Waiting (neither
  /// opened): the warm-up stays and the reconnect supervisor warms up again
  /// when the interface answers. Failed: the engine is stopped. A refused
  /// admission ([EngineResult.notReady]) changes nothing, so the caller tries
  /// again. A refused config is retried at the next reconnect.
  /// Applied at once, changing nothing, when no warm-up runs.
  AudioApplyResult finishWarmUp() {
    final target = _warmUpTarget;
    if (target == null) {
      return const AudioApplyResult(
        status: AudioApplyStatus.applied,
        result: EngineResult.ok,
      );
    }
    final outcome = applyAudioConfig(target);
    if (outcome.status == AudioApplyStatus.refused &&
        outcome.result != EngineResult.notReady &&
        _warmUpTarget != null) {
      // The warm-up config runs on as the player's: it owes its offset like
      // any config the apply leaves open, so it stays silent until then.
      _warmUpTarget = null;
      _offsetOwed = true;
      _engine.setMasterGain(_engineMasterGain);
      // The budget was the target's: what fits the warm-up buffer that runs
      // now comes back on.
      _admitRig(release: true);
      _refusedTarget = target;
    }
    // No caller shows an apply's verdict here, so a switch that lost loops
    // says so on the status, as a reconnect does (rule 3).
    final reopen = outcome.reopen;
    if (reopen != null && !reopen.retainedAll) _lastReopen = reopen;
    _reproject();
    return outcome;
  }

  /// The apply's result, carrying [reopen] to the caller that asked. The
  /// verdict is taken off the status: the device never left, so no return
  /// will read it there, and a later start must not report it a second time.
  AudioApplyResult _applyOutcome(
    AudioApplyStatus status,
    EngineResult result,
    EngineReopened? reopen, {
    int refusedRate = 0,
  }) {
    _lastReopen = null;
    _reopenVerdictPending = false;
    _reproject();
    return AudioApplyResult(
      status: status,
      result: result,
      reopen: reopen,
      refusedRate: refusedRate,
    );
  }

  /// Whichever of two reopen verdicts lost more of the loops.
  static EngineReopened? _moreLost(EngineReopened? a, EngineReopened? b) {
    int loss(EngineReopened? v) => switch (v?.outcome) {
      null || ReopenOutcome.retained => 0,
      ReopenOutcome.retainedPartial => 1,
      ReopenOutcome.clearedRate || ReopenOutcome.clearedCap => 2,
    };
    return a == null || loss(b) > loss(a) ? b : a;
  }

  /// The post-open replay shared by [startEngine] and [_reopenEngine]: every
  /// remembered setting, route, chain, monitor and gate is pushed onto the
  /// freshly opened engine, and the start is rolled back ([stopEngine]) on
  /// the first refusal. [foldedHistory] names the lanes whose folded Clear the
  /// settings owner must be told about once their dry replay was admitted.
  EngineResult _replayRig(
    EngineConfig config, {
    required bool replayedPriorEngine,
    required Set<(int, int)> foldedHistory,
    EngineConfig? warmUpTarget,
    bool owesOffset = false,
  }) {
    {
      _fxSlots.clear();
      _fxPending.clear();
      _chainOwed.clear();
      _laneSlots.clear();
      _monitorSlots.clear();
      _lastEngineConfig = config;
      // Before the master gain below and before any chain is admitted: a
      // warm-up, and a config whose record offset is owed, are silent, and a
      // warm-up's effects budget is the target's.
      _warmUpTarget = warmUpTarget;
      _offsetOwed = owesOffset;
      _refusedTarget = null;
      _intendRunning = true;
      // A source for each image this engine holds is sent again (#1713).
      _laneSourceSent.clear();
      // So is what a track's effects heard on its inputs need (SEG-125): a
      // (re)start reset it. [_admitRig] sends the settings themselves.
      _throughSent.clear();
      // And the time the notes have (SEG-341).
      _notesRoomSent = null;
      if (_armedTrack != null) _engine.setArmedTrack(_armedTrack);
      // R2 (#1515): what the rig cannot run comes up held off, before any
      // chain is replayed.
      _admitRig();
      // Do not project this partial startup: remembered track lengths and
      // other rig settings are replayed below before the final projection.
      // An owed Click value replays here, so a reconnect resolves it.
      final clickResult = _clickVolume.replay();
      if (!clickResult.isOk) {
        stopEngine();
        return clickResult;
      }
      // A fresh start resets the engine's quantize flag and monitor masks;
      // re-apply the desired state so it survives device changes / reconnects.
      // An owed timing vector replays here, so a reconnect resolves it.
      final timingResult = _timing.replay();
      if (!timingResult.isOk) {
        stopEngine();
        return timingResult;
      }
      _engine
        ..setRecDub(enabled: _recDub)
        ..setTakeSnap(enabled: _takeSnap)
        ..setMasterGain(_engineMasterGain)
        // Master peak limiter on by default: a fresh start resets it to off, so
        // re-assert the cached state here (like the rest) to guard the summed
        // output against driver clipping. No UI yet — the cache holds the
        // safety default.
        ..setLimiter(enabled: _limiterEnabled, ceiling: _limiterCeiling);
      // A reopen keeps the Transpose and Quantize bypasses (#1179, SEG-306),
      // which outlive the takes they play: a rig emptied while the engine was
      // stopped starts without.
      final opened = _engine.snapshot();
      if ((opened.transposeBypass || opened.loopQuantizeBypass) &&
          opened.tracks.every(
            (t) =>
                t.state == engine.TrackState.empty &&
                t.undoDepth == 0 &&
                t.redoDepth == 0,
          )) {
        if (opened.transposeBypass) {
          unawaited(setTransposeBypass(bypassed: false));
        }
        if (opened.loopQuantizeBypass) {
          unawaited(setLoopQuantizeBypass(bypassed: false));
        }
      }
      // Re-apply the remembered record offset, 0 included: the audio setup
      // sets the offset the new device, rate and buffer were measured at, or
      // 0 when they never were, and a reopen must not bring back a figure from
      // another one (#1270 Part 3a).
      _engine.setRecordOffset(_recordOffset);
      // Re-arm the tuner only if it is armed RIGHT NOW — see [_tunerInput].
      // Without this a device reconnect under an open Tuner face leaves the
      // engine disarmed, and the face has no way to notice: it armed once, on
      // the way in, and will not do so again until it is closed and reopened.
      if (_tunerInput >= 0) {
        _engine.setTunerInput(input: _tunerInput);
        // The arm clears the mask natively; the tuning's mute rides after it.
        if (_tunerMuteMask != 0) {
          _engine.setTunerMute(inputMask: _tunerMuteMask);
        }
      }
      // Re-apply the tempo grid + click/count-in state (A1/A2), plus the
      // looper mode (B2a): a fresh start resets all of it to the tempo-free/
      // Multi defaults, same as quantize/gain above. Only an explicitly-set
      // tempo is restored (see [_tempoBpm]'s doc) — pushing the unset `0`
      // would clamp up to 30 BPM and falsely leave the grid on; the mode has
      // no such sentinel (`multi` IS the default), so it is always pushed,
      // like sync/quantize/click above.
      // The engine keeps an external source through a stop and refuses a
      // tempo under it, so one set while stopped goes in on Segno's own
      // clock. The clock's tempo replaces it once pulses arrive.
      final clock = _clock.restart;
      if (_tempoBpm > 0) {
        if (_engine.snapshot().tempoBpm != _tempoBpm || !clock.isExternal) {
          _engine.setClockSync(clock.internal.toEngine);
        }
        _engine.restoreTempo(bpm: _tempoBpm, source: _tempoSource.toEngine);
      }
      // A refusal does not stop the audio: the poll asks again.
      if (!_clock.replay().isOk) _clockUnconfirmed = true;
      _engine
        ..setTimeSignature(_tsNum, _tsDen)
        ..setSyncTempo(on: _syncTempo)
        ..setClickOutput(_clickMask);
      final startResult = _recordStart.replay();
      if (!startResult.isOk) {
        stopEngine();
        return startResult;
      }
      final modeResult = _clickMode.replay();
      if (!modeResult.isOk) {
        stopEngine();
        return modeResult;
      }
      _lengthChangeMode = true;
      final lengthResult = _length.replay();
      _lengthChangeMode = false;
      if (!lengthResult.isOk) {
        stopEngine();
        return lengthResult;
      }
      _pushRhythmTracks();
      // A crown requested while stopped lands now, once. The engine owns the
      // crown from here (see [_pendingCrown]).
      final pendingCrown = _pendingCrown;
      if (pendingCrown != null) {
        _pendingCrown = null;
        _engine.crownPrimary(channel: pendingCrown);
      }
      final onceResult = _oneShot.replay();
      if (!onceResult.isOk) {
        stopEngine();
        return onceResult;
      }
      for (final receipt in <SettingsReceipt<Object>>[
        _followTempo,
        _pitchMode,
        _loopQuantize,
      ]) {
        final replayed = receipt.replay();
        if (!replayed.isOk) {
          stopEngine();
          return replayed;
        }
      }
      var decayReplay = _engine.setOverdubFeedback(
        feedbackOfDecay(_restartOverdubDecay),
      );
      if (decayReplay.isOk) {
        // Replay all fixed slots, including inherited ones. An absent entry
        // explicitly clears a former override instead of assuming native reset.
        for (var channel = 0; channel < 8; channel++) {
          final percent = _restartTrackOverdubDecay[channel];
          decayReplay = _engine.setTrackOverdubFeedback(
            channel: channel,
            feedback: percent == null ? null : feedbackOfDecay(percent),
          );
          if (!decayReplay.isOk) break;
        }
      }
      if (!decayReplay.isOk) {
        stopEngine();
        return decayReplay.toRepo;
      }
      _overdubDecay = _restartOverdubDecay;
      _trackOverdubDecay
        ..clear()
        ..addAll(_restartTrackOverdubDecay);
      // Replay routes, lane activation and live controls together.
      // An owed vector replays here, so a reconnect resolves it.
      if (!_mix.recoveryRequired) _mix.adopt(_mixIntent());
      _mixReplay = true;
      final mixResult = _mix.replay();
      _mixReplay = false;
      // As before: observe the replay at once, so an edit right after start
      // is not refused behind an already published receipt.
      _stopMuted.updateAll((_, _) => false);
      if (mixResult.isOk) _reproject();
      if (!mixResult.isOk) {
        stopEngine();
        return mixResult;
      }
      for (final entry in _laneMute.entries) {
        final result = _engine.setLaneMute(
          muted: entry.value,
          channel: entry.key.$1,
          lane: entry.key.$2,
        );
        if (!result.isOk) {
          stopEngine();
          return result.toRepo;
        }
      }
      for (final key in <(int, int)>{
        ..._laneEffects.keys,
        ..._laneChainEnabled.keys,
      }) {
        final fxResult = _applyLaneEffects(key.$1, key.$2);
        if (!fxResult.isOk) {
          stopEngine();
          return fxResult;
        }
      }
      // Admit remembered mutes before enabling any live monitor.
      for (final entry in _monitorMute.entries) {
        final muteResult = _engine.setMonitorInputMute(
          input: entry.key,
          muted: entry.value,
        );
        if (!muteResult.isOk) {
          stopEngine();
          return muteResult.toRepo;
        }
      }
      _monitorInputMode.forEach((input, _) {
        final resolved = monitorResolved(input);
        _monitorResolvedPushed[input] = resolved;
        _engine.setMonitorInputEnabled(input: input, enabled: resolved);
        if (monitorMode(input) == MonitorMode.auto) {
          _engine.setMonitorWhileRecording(input: input, enabled: true);
        }
      });
      _monitorOutput.forEach(
        (input, mask) =>
            _engine.setMonitorInputOutput(input: input, mask: mask),
      );

      for (final input in <int>{
        ..._monitorEffects.keys,
        ..._monitorChainEnabled.keys,
      }) {
        final fxResult = _applyMonitorEffects(input);
        if (!fxResult.isOk) {
          stopEngine();
          return fxResult;
        }
      }
      // Each target receives one complete recipe, including its power flag.
      for (final channel in <int>{
        ..._trackEffects.keys,
        ..._trackChainEnabled.keys,
      }) {
        final fxResult = _applyTrackEffects(channel);
        if (!fxResult.isOk) {
          stopEngine();
          return fxResult;
        }
      }
      for (final bus in <int>{
        ..._outputEffects.keys,
        ..._outputChainEnabled.keys,
      }) {
        final fxResult = _applyOutputEffects(bus);
        if (!fxResult.isOk) {
          stopEngine();
          return fxResult;
        }
      }
      if (_allTracksEffects.isNotEmpty || !_allTracksChainEnabled) {
        final fxResult = _applyAllTracksEffects();
        if (!fxResult.isOk) {
          stopEngine();
          return fxResult;
        }
      }
      // Re-apply the structural output gate. A fresh start enables every
      // output, so only the stored OFF entries need re-asserting (default-on).
      _outputEnabled.forEach(
        (output, enabled) =>
            _engine.setOutputEnabled(output: output, enabled: enabled),
      );
      // Restored plugins load by id through the native scan cache, which is
      // empty on a cold start — so the apply above leaves them unavailable.
      // Most chains are restored AFTER this call (by the cubits, through
      // setLaneEffects/setMonitorEffects), so the same recovery also fires from
      // there; this call covers a mid-session reconnect where the chains are
      // already present.
      _recoverUnavailablePlugins();
      // A raw reconnect did not pass through stopEngine's quiescent lane
      // notices. Register each folded Clear with the settings owner now,
      // after its dry replay was admitted under this new engine lifetime.
      for (final key in foldedHistory) {
        onLaneChainChanged?.call(key.$1, key.$2);
      }
      _hasOpenedEngine = true;
      if (replayedPriorEngine) {
        unawaited(_announceFxReplayAfterConfirmation());
      }
    }
    return EngineResult.ok;
  }

  Future<void> _announceFxReplayAfterConfirmation() async {
    final generation = _mixGeneration;
    final sessionRevision = _sessionRevision;
    final settled = await settleFxRecipes(
      waitForCallback: true,
      cancelled: () => _fxReplayConfirmed.isClosed,
    );
    if (!settled.isOk ||
        generation != _mixGeneration ||
        sessionRevision != _sessionRevision ||
        _fxReplayConfirmed.isClosed) {
      return;
    }
    _fxReplayConfirmed.add((
      mixGeneration: generation,
      sessionRevision: sessionRevision,
    ));
  }

  /// Whether [effects] holds a hosted plugin that failed to load (its id was
  /// not in the scan cache when the chain was applied).
  static bool _hasUnavailablePlugin(Iterable<TrackEffect> effects) =>
      effects.any((e) => e is PluginEffect && e.unavailable);

  /// Recovers plugins that failed to load because the engine's in-process scan
  /// cache was empty when their chain was applied.
  ///
  /// On a cold start nothing has scanned yet, and the saved chains are restored
  /// (by the cubits, through [setLaneEffects]/[setMonitorEffects]) *after*
  /// [startEngine] — so a one-shot scan at start would run before any chain
  /// exists and miss them, leaving the entries stuck as unavailable
  /// placeholders until the user relinks by hand. Instead, whenever an applied
  /// chain surfaces an unavailable plugin, kick a single catalog scan and
  /// re-apply the affected chains once it lands, so the plugins load (resolving
  /// their display names too) on their own.
  ///
  /// While that recovery scan is in flight the affected entries are flipped to
  /// the transient "loading…" state (F5), so the UI shows a spinner rather than
  /// a scary "unavailable + relink" during the brief auto-recovery window; the
  /// re-apply then resolves them, or restores genuine unavailability if the
  /// plugin is still missing. A no-op when nothing is unavailable.
  void _recoverUnavailablePlugins() {
    final laneKeys = [
      for (final e in _laneEffects.entries)
        if (_hasUnavailablePlugin(e.value)) e.key,
    ];
    final monitorKeys = [
      for (final e in _monitorEffects.entries)
        if (!inputChainRests(e.key) && _hasUnavailablePlugin(e.value)) e.key,
    ];
    final trackKeys = [
      for (final e in _trackEffects.entries)
        if (_hasUnavailablePlugin(e.value)) e.key,
    ];
    final outputKeys = [
      for (final e in _outputEffects.entries)
        if (_hasUnavailablePlugin(e.value)) e.key,
    ];
    final allTracks = _hasUnavailablePlugin(_allTracksEffects);
    if (laneKeys.isEmpty &&
        monitorKeys.isEmpty &&
        trackKeys.isEmpty &&
        outputKeys.isEmpty &&
        !allTracks) {
      return;
    }
    // A completed scan is authoritative even when it found zero plugins.
    // Otherwise an unrelated bus edit re-enters this path and turns a settled
    // missing-plugin placeholder back into a permanent loading spinner.
    if (pluginCatalog.descriptors.isNotEmpty ||
        (_restoredPluginScan != null && !pluginCatalog.isScanning)) {
      return;
    }
    _markUnavailablePluginsLoading(laneKeys, monitorKeys);
    // Bus plugins are intentionally unsupported, even if the catalog later
    // finds them. Keep that visible placeholder while scanning their names;
    // only lane/monitor plugins may transition through a loading host state.
    final generation = _mixGeneration;
    final sessionRevision = _sessionRevision;
    final scan = _restoredPluginScan ??= pluginCatalog.scan();
    unawaited(
      scan.then((_) async {
        if (!_intendRunning ||
            generation != _mixGeneration ||
            sessionRevision != _sessionRevision) {
          return;
        }
        final settled = await settleFxRecipes(
          waitForCallback: true,
          cancelled: () =>
              !_intendRunning ||
              generation != _mixGeneration ||
              sessionRevision != _sessionRevision,
        );
        if (!settled.isOk ||
            !_intendRunning ||
            generation != _mixGeneration ||
            sessionRevision != _sessionRevision) {
          return;
        }
        for (final key in laneKeys) {
          _applyLaneEffects(key.$1, key.$2);
        }
        monitorKeys.forEach(_applyMonitorEffects);
        trackKeys.forEach(_applyTrackEffects);
        outputKeys.forEach(_applyOutputEffects);
        if (allTracks) _applyAllTracksEffects();
      }),
    );
  }

  /// Flips the unavailable plugin entries of the given lane / monitor chains to
  /// the transient loading state (F5) while [_recoverUnavailablePlugins]'s scan
  /// runs. Lane chains re-project so the UI updates; monitor chains update the
  /// cache (the MonitorCubit re-reads it), mirroring how the scan-landed
  /// re-apply reaches each.
  void _markUnavailablePluginsLoading(
    List<(int, int)> laneKeys,
    List<int> monitorKeys,
  ) {
    PluginEffect toLoading(PluginEffect fx) =>
        fx.copyWith(loading: true, unavailable: false, unsupported: false);
    for (final key in laneKeys) {
      final effects = _laneEffects[key];
      if (effects == null) continue;
      _laneEffects[key] = [
        for (final fx in effects)
          if (fx is PluginEffect && fx.unavailable) toLoading(fx) else fx,
      ];
    }
    for (final input in monitorKeys) {
      final effects = _monitorEffects[input];
      if (effects == null) continue;
      _monitorEffects[input] = [
        for (final fx in effects)
          if (fx is PluginEffect && fx.unavailable) toLoading(fx) else fx,
      ];
    }
    if (laneKeys.isNotEmpty) _reproject();
  }

  /// Closes the audio device. A deliberate stop also cancels any in-flight
  /// reconnect supervision so the engine is not reopened behind the user.
  EngineResult stopEngine() {
    // Quiesce the callback before reconciling the final published take image.
    final result = _engine.stop();
    _retireEngineLifetime();
    final folded = _foldHistoryFxAtQuiescence();
    if (_intendRunning) {
      final snapshot = _engine.snapshot();
      if (snapshot.tempoBpm > 0) {
        _tempoBpm = snapshot.tempoBpm;
        _tempoSource = snapshot.tempoSource.toRepo;
        _rememberClockTempo(snapshot);
      }
    }
    _intendRunning = false;
    // A stopped warm-up leaves the player's config as the one to open.
    _lastEngineConfig = _warmUpTarget ?? _lastEngineConfig;
    _warmUpTarget = null;
    _offsetOwed = false;
    _refusedTarget = null;
    _clickVolume.retireLive();
    _clock.retireLive();
    _stopReconnectPolling();
    // The engine tears down all plugin slots on stop; drop our stale handles so
    // a later param set doesn't address a freed slot.
    _laneSlots.clear();
    _monitorSlots.clear();
    _fxSlots.clear();
    _fxPending.clear();
    _chainOwed.clear();
    for (final key in folded) {
      onLaneChainChanged?.call(key.$1, key.$2);
    }
    return result.toRepo;
  }

  /// Detects a cable-free loopback capture path for auto-measuring latency.
  LoopbackInfo detectLoopback() =>
      loopbackInfoFromEngine(_engine.detectLoopback());

  /// The level of the cable test's burst: -12 dBFS.
  static const double latencyAmplitude = 0.25;

  /// The level of the loopback measurement's burst (#1541): -80 dBFS. The
  /// interface's loopback returns it bit-exact (about 840 steps of a 24-bit
  /// stream), while the analog output it also reaches plays it, for 10 ms,
  /// far below anything heard at a sane monitoring level.
  static const double loopbackAmplitude = 1e-4;

  /// How long [measureLatency] waits for its result before it cancels.
  static const Duration latencyTimeout = Duration(seconds: 2);

  /// Measures the round trip of one cable (#1270 Part 3b): a burst at
  /// [amplitude] on hardware [output], timed on hardware [input] (both
  /// 0-based), or on the interface's loopback channels for
  /// [latencyLoopbackInput].
  ///
  /// Completes on this request's own result. The engine keeps only the last
  /// state, so the wait also ends, cancelled, on idle under this request,
  /// another request once this one was seen measuring, or the device
  /// leaving; after [latencyTimeout] it cancels the request and completes
  /// [LatencyOutcome.timedOut]. A new call cancels the wait of the previous
  /// one. Only [LatencyOutcome.done] moves the record offset.
  Future<LatencyResult> measureLatency({
    required int output,
    required int input,
    double amplitude = latencyAmplitude,
  }) {
    // The burst bypasses the master gain a warm-up silences with, and an
    // offset measured on the warm-up buffer belongs to no profile the player
    // runs (#1533).
    if (_warmUpTarget != null) {
      return Future.syncValue(
        const LatencyResult.refused(EngineResult.notReady),
      );
    }
    _abandonLatencyWait();
    final request = ++_latencyRequest;
    _abandonedLatency = null;
    final result = _engine.measureLatencyPath(
      output: output,
      input: input,
      amplitude: amplitude,
      request: request,
    );
    if (!result.isOk) {
      return Future.syncValue(LatencyResult.refused(result.toRepo));
    }
    final wait = _LatencyWait(
      request,
      Timer(latencyTimeout, () {
        _engine.cancelLatency(request: request);
        _abandonedLatency = request;
        _endLatencyWait(const LatencyResult(LatencyOutcome.timedOut));
      }),
    );
    _latencyWait = wait;
    return wait.completer.future;
  }

  /// Measures the round trip through the interface's own loopback (#1541): a
  /// [loopbackAmplitude] burst on output 1, timed on the loopback channels
  /// ([EngineStatus.excludedInputMask]). Digital, so it leaves out the
  /// converters a cable passes through. As [measureLatency].
  Future<LatencyResult> measureLoopbackLatency() => measureLatency(
    output: 0,
    input: latencyLoopbackInput,
    amplitude: loopbackAmplitude,
  );

  /// Cancels the measurement in flight; its wait completes
  /// [LatencyOutcome.cancelled] and the record offset stays as it was.
  void cancelLatency() => _abandonLatencyWait();

  void _abandonLatencyWait() {
    final wait = _latencyWait;
    if (wait == null) return;
    _engine.cancelLatency(request: wait.request);
    _abandonedLatency = wait.request;
    _endLatencyWait(const LatencyResult(LatencyOutcome.cancelled));
  }

  void _endLatencyWait(LatencyResult result) {
    final wait = _latencyWait;
    if (wait == null) return;
    _latencyWait = null;
    wait.timeout.cancel();
    wait.completer.complete(result);
  }

  /// Ends the measurement wait on what [snapshot] says about its request.
  void _settleLatencyWait(EngineSnapshot snapshot) {
    final abandoned = _abandonedLatency;
    if (abandoned != null &&
        snapshot.latencyRequest == abandoned &&
        latencyStateFromEngine(snapshot.latencyState) == LatencyState.done) {
      // Resolved in the same block the cancel arrived in: put the
      // remembered offset back.
      _abandonedLatency = null;
      _engine.setRecordOffset(_recordOffset);
    }
    final wait = _latencyWait;
    if (wait == null) return;
    if (!snapshot.devicePresent) {
      _endLatencyWait(const LatencyResult(LatencyOutcome.cancelled));
      return;
    }
    if (snapshot.latencyRequest != wait.request) {
      if (wait.seen) {
        _endLatencyWait(const LatencyResult(LatencyOutcome.cancelled));
      }
      return;
    }
    wait.seen = true;
    switch (latencyStateFromEngine(snapshot.latencyState)) {
      case LatencyState.measuring:
        return;
      case LatencyState.done:
        // The engine set the offset itself; remember it so a reopen replays
        // it (it never went through setRecordOffset).
        if (snapshot.recordOffsetFrames > 0) {
          _recordOffset = snapshot.recordOffsetFrames;
        }
        _endLatencyWait(
          LatencyResult.done(
            offsetFrames: snapshot.recordOffsetFrames,
            latencyMs: snapshot.measuredLatencyMs,
          ),
        );
      case LatencyState.timeout:
        _endLatencyWait(const LatencyResult(LatencyOutcome.noReturn));
      case LatencyState.idle || LatencyState.cancelled:
        _endLatencyWait(const LatencyResult(LatencyOutcome.cancelled));
    }
  }

  /// Advances track [channel]: record / finalize loop / toggle overdub.
  ///
  /// When the track is leaving EMPTY (a fresh capture), the input's live
  /// monitor chain is snapshot-copied onto each recording lane and pushed to
  /// the engine, so the take's remembered FX matches what was monitored. The
  /// repository is the sole record-time snapshot authority: it computes the
  /// snapshot from the synchronously-correct `_monitorEffects` cache (never
  /// from ring-deferred engine state), so there is no drain-timing race. The
  /// copy is by value, so editing the input chain afterwards never alters the
  /// take (D3).
  ///
  /// A punch-in the engine refuses because the track plays reversed
  /// ([EngineResult.reversed]) is also reported on [overdubRefusals], and a
  /// record or punch-in refused while Speed is not 1x
  /// ([EngineResult.transformed]) on [speedRecordRefusals]; at 1x the same
  /// refusal of a transposed track is reported on [transposeRecordRefusals],
  /// unless the track is stopped: then it plays, as a track that takes no
  /// overdub can only be resumed. A press that asks for an overdub and
  /// nothing else passes [resume] false, and gets the refusal.
  ///
  /// One that finds the memory full of loops ([EngineResult.capacity]) is
  /// reported on [memoryRefusals].
  ///
  /// A press behind a Clear, or an Undo that empties the track, which the
  /// callback has not applied yet is accepted and waits
  /// ([recordRetryPending]): it is made once the track is empty, and reported
  /// on [recordRefusals] when it is refused then. A second press calls it off,
  /// as the two would be made together and the take would have no length. So
  /// does a press on another track, as one track records at a time.
  EngineResult record({int channel = 0, bool resume = true}) {
    final result = _record(channel, resume: resume);
    if (result == EngineResult.reversed && !_overdubRefusals.isClosed) {
      _refusalNotices++;
      _overdubRefusals.add(channel);
    }
    if (result == EngineResult.capacity && !_memoryRefusals.isClosed) {
      _refusalNotices++;
      _memoryRefusals.add(channel);
    }
    if (result == EngineResult.transformed) {
      // A take a tempo change moved off its span is refused with the same
      // code; that one is neither, and only the caller hears of it.
      final track = state.tracks.elementAtOrNull(channel);
      final normalSpeed = state.speed == SpeedFactor.normal;
      final transposed =
          normalSpeed &&
          !state.transposeBypass &&
          (track?.transpose.stored ?? 0) != 0;
      if (resume && transposed && track?.state == TrackState.stopped) {
        return play(channel: channel);
      }
      final refusals = !normalSpeed
          ? _speedRecordRefusals
          : transposed
          ? _transposeRecordRefusals
          : null;
      if (refusals != null && !refusals.isClosed) {
        _refusalNotices++;
        refusals.add(channel);
      }
    }
    return result;
  }

  EngineResult _record(int channel, {required bool resume}) {
    final due = _dueRecord;
    final waiting = _waitingRecord;
    // The newest press is the one that counts, a refused one included.
    if (due == null) _waitingRecord = null;
    if (_transportReserved) {
      return EngineResult.notReady;
    }
    // Lost, not held back: a take that started once the Bounce is in would
    // record over a source it cleared.
    if (_bounceTracks.contains(channel)) {
      _refusalNotices++;
      if (!_recordRefusals.isClosed) _recordRefusals.add(channel);
      return EngineResult.notReady;
    }
    if (due == null) {
      if (waiting != null && waiting.channel == channel && !waiting.refused) {
        return EngineResult.ok;
      }
      // An Undo that waits for its restore point brings the take back.
      if (_pendingClearUndo.contains(channel) ||
          _pendingClearGroupUndo.contains(channel)) {
        return EngineResult.notReady;
      }
      // Asked before the snapshot, which shows the take until the callback
      // runs: a press read from it would finish or overdub that take.
      if (_engine.emptyPending(channel: channel)) {
        // Without [resume] the press asks for an overdub and nothing else.
        if (!resume) return EngineResult.notReady;
        _waitingRecord = _WaitingRecord(channel, refused: false);
        return EngineResult.ok;
      }
    } else if (_engine.emptyPending(channel: channel)) {
      return EngineResult.notReady;
    }
    final snapshot = _engine.snapshot();
    final state = channel >= 0 && channel < snapshot.tracks.length
        ? snapshot.tracks[channel].state
        : null;
    if (channel < 0 || channel >= snapshot.tracks.length) {
      return EngineResult.invalid;
    }
    // A waiting press must never become anything else than a fresh capture: a
    // take that started since (the player's own second press) would be
    // finished by the plain record below, and a Count-in it started would be
    // cancelled by the branch after.
    if (due != null &&
        (state != engine.TrackState.empty ||
            snapshot.tracks[channel].pendingLaunch != null ||
            snapshot.tracks[channel].countInCancelGrace)) {
      due.superseded = true;
      return EngineResult.invalid;
    }
    // The callback rechecks this cancellation-only intent, so an expired
    // grace window cannot turn the press into a new capture.
    if (snapshot.tracks[channel].pendingLaunch != null ||
        snapshot.tracks[channel].countInCancelGrace) {
      return _engine.cancelArm(channel: channel).toRepo;
    }
    if (snapshot.tracks[channel].pending ||
        (state != engine.TrackState.empty &&
            state != engine.TrackState.playing &&
            state != engine.TrackState.stopped)) {
      return _engine.record(channel: channel).toRepo;
    }
    // Fresh acquisition must not capture or prepare plugin state while timing
    // admission is fenced. Owned cancellation and finishing remain available.
    if (!recordTimingSettingsSettled ||
        recordTimingRecoveryRequired ||
        !recordStartSettingsSettled ||
        recordStartRecoveryRequired) {
      return EngineResult.notReady;
    }
    // A take records through the mix's routes: wait for them, and refuse
    // while they are owed.
    if (!_mix.settled || _mix.recoveryRequired) {
      return _mixFailure(EngineResult.notReady);
    }
    if (_recordStart.live.soundStart && state == engine.TrackState.empty) {
      if (!_engine.commandsSettled) return EngineResult.notReady;
      final applied = _engine.snapshot();
      final usable = applied.tracks[channel].lanes.any(
        (lane) => _routable(lane.inputChannel, applied),
      );
      if (!usable) {
        _refusalNotices++;
        _recordingInputRequired.add(channel);
        return EngineResult.invalid;
      }
    }
    // A take records what each input plays: a right input whose pair just
    // changed is sent its chain first.
    _pushOwedChains();
    if (_chainOwed.isNotEmpty &&
        [
          for (var lane = 0; lane < laneCount(channel); lane++)
            _laneInput[(channel, lane)] ?? lane,
        ].any(_chainOwed.contains)) {
      return EngineResult.notReady;
    }
    if (_historyFx.keys.any((key) => key.$1 == channel) ||
        _restoreFxStaged.contains(channel)) {
      return EngineResult.notReady;
    }
    // A pending monitor recipe is safe: the remembered monitor chain is the
    // synchronous record snapshot. Only a lane recipe for this track competes
    // with the image that the arm will publish on that same native target.
    for (var lane = 0; lane < laneCount(channel); lane++) {
      final key = (FxOwner.lane, channel, lane);
      final pending = _fxPending[key];
      if (pending == null) continue;
      if (_engine.fxRecipeRevision(
            owner: FxOwner.lane,
            channel: channel,
            lane: lane,
          ) !=
          pending) {
        return EngineResult.notReady;
      }
      _fxPending.remove(key);
    }
    final images = <(int, int), double>{};
    final balances = <(int, int), double>{};
    final sources = <(int, int), int>{};
    final source = <int, StereoMix>{};
    for (var lane = 0; lane < laneCount(channel); lane++) {
      final key = (channel, lane);
      if (state != engine.TrackState.empty && _laneBasePan.containsKey(key)) {
        continue;
      }
      final input = _laneInput[key] ?? lane;
      images[key] = _inputSetup.effectivePanOf(input);
      balances[key] = _inputSetup.balanceGainOf(input);
      sources[key] = input;
      source[lane] = (gain: balances[key]!, pan: images[key]!);
    }
    if (_pendingImages.containsKey(channel)) return EngineResult.notReady;
    final recipes = <int, FxRecipe>{};
    // The lanes recording through an input chain record it heard (#1713),
    // even when no entry of it could be copied onto the lane (a plugin whose
    // state did not capture): the image does not need the copy.
    final heardLanes = <int>{};
    final inherited = <int, List<TrackEffect>>{};
    final inheritedInputs = <int, int>{};
    final inheritedHandles = <int, Map<String, PluginSlotHandle>>{};
    final detached = <PluginSlotHandle>[];
    EngineResult? preparationFailure;
    final printed = <int>{};
    if (state == engine.TrackState.empty) {
      // The Post entries this press's lanes would run live, lane by lane.
      final pressCharges = <FxAddress, List<TrackEffect>>{};
      // One take waits for a sound at a time (SEG-258): the engine drops the
      // other's wait when it takes this press, so that take charges nothing.
      final leaving = {
        if (_recordStart.live.soundStart)
          for (final (other, track) in snapshot.tracks.indexed)
            if (other != channel &&
                track.state == engine.TrackState.empty &&
                ArmTrigger.fromCode(track.pendingTrigger) == ArmTrigger.sound)
              other,
      };
      try {
        for (var lane = 0; lane < laneCount(channel); lane++) {
          final chain = _inheritableChain(channel, lane);
          final input = _laneInput[(channel, lane)] ?? lane;
          if (chain == null) {
            // A dry input prints a dry take (#1306). A chain this lane
            // inherited for an earlier take (one undone back to empty keeps
            // it for Redo) belongs to that take, so it goes; a chain the
            // player staged on the lane has no provenance and stays.
            if (laneChainInheritedFrom(channel, lane).isNotEmpty) {
              inherited[lane] = const [];
              inheritedInputs[lane] = input;
              inheritedHandles[lane] = const {};
              recipes[lane] = FxRecipe(slots: const []);
            }
            continue;
          }
          final captured = <TrackEffect>[];
          for (var index = 0; index < chain.length; index++) {
            final fx = _capturePluginForLane(chain[index], input, index);
            if (fx != null) captured.add(fx);
          }
          // What a take records is the chain's Pre run (#1741): its Post
          // entries run live on the lane, so they ring out past Stop. Where
          // they do not fit beside the rest of the rig, the take records the
          // whole chain instead and they land on the lane at Pre (#1713,
          // the owner's option A): the take sounds as heard, and those
          // effects stop with it.
          final at = FxAddress(stage: FxStage.loop, index: channel, lane: lane);
          final post = captured.sublist(fxPreCount(captured));
          final print =
              post.isNotEmpty &&
              !_takeChargeFits(pressCharges, at, post, leaving);
          pressCharges[at] = print ? const [] : post;
          if (print) printed.add(lane);
          // A chain with no Pre run is recorded clean, its Post entries live
          // on the lane, unless they are printed.
          if (print || fxPreCount(chain) > 0) heardLanes.add(lane);
          final copied = withFreshSlotIds(
            print
                ? [for (final fx in captured) _placed(fx, FxPlacement.pre)]
                : captured,
          );
          final edges = fxRackEdges(copied);
          final paths = fxRackPathsToEngine(copied);
          final slots = <FxRecipeSlot>[];
          final handles = <String, PluginSlotHandle>{};
          final loaded = <TrackEffect>[];
          for (final (index, fx) in copied.indexed) {
            if (fx is BuiltInEffect) {
              loaded.add(fx);
              slots.add(
                FxRecipeSlot(
                  type: trackEffectTypeToEngine(fx.type),
                  params: fx.params,
                  enabled: fx.effectiveEnabled,
                  channels: fxChannelsToEngine(fx.channels),
                  rack: edges[index],
                  path: paths[index],
                  instance: fxInstanceId(fx.slotId),
                ),
              );
            } else {
              final plugin = fx as PluginEffect;
              if (plugin.unavailable || plugin.unsupported || plugin.loading) {
                // Recall may already know this input plugin is missing. Its
                // live path is dry; copy that explicit placeholder by value
                // so a valid take and the surrounding built-ins still land.
                loaded.add(
                  plugin.loading
                      ? plugin.copyWith(loading: false, unavailable: true)
                      : plugin,
                );
                // Inert, but still in its rack: a rack ending here keeps its
                // output side.
                slots.add(
                  FxRecipeSlot(
                    type: trackEffectTypeToEngine(TrackEffectType.none),
                    enabled: plugin.effectiveEnabled,
                    channels: fxChannelsToEngine(plugin.channels),
                    rack: edges[index],
                    instance: fxInstanceId(plugin.slotId),
                  ),
                );
                continue;
              }
              final handle = _engine.preparePlugin(pluginId: plugin.ref.id);
              if (handle == null) {
                throw const _FxPreparationRefused(EngineResult.invalid);
              }
              detached.add(handle);
              final bound = _bindPluginSlot(handle, plugin, prepared: true);
              loaded.add(bound);
              handles[plugin.slotId!] = handle;
              slots.add(
                FxRecipeSlot(
                  type: trackEffectTypeToEngine(TrackEffectType.none),
                  plugin: handle,
                  enabled: plugin.effectiveEnabled,
                  channels: fxChannelsToEngine(plugin.channels),
                  rack: edges[index],
                  instance: fxInstanceId(plugin.slotId),
                ),
              );
            }
          }
          inherited[lane] = loaded;
          inheritedInputs[lane] = input;
          inheritedHandles[lane] = handles;
          recipes[lane] = FxRecipe(slots: slots, preCount: fxPreCount(loaded));
        }
      } on _FxPreparationRefused catch (failure) {
        preparationFailure = failure.result;
      }
    }
    if (preparationFailure != null) {
      detached.forEach(_engine.discardPreparedPlugin);
      return preparationFailure;
    }
    // A take records what the player heard through each lane's input chain
    // beside its clean take, and plays that (#1713): its effects never come
    // in switched off for the budget, since a lane playing its image runs no
    // chain. The lane keeps the chain by value, to re-amp the clean take
    // when it is edited.
    // An overdub over a take recorded dry, on a lane with no chain of its
    // own, records through the input's effects into an image made from the
    // take's clean signal. A take with a chain of its own keeps playing
    // through it, and its overdub records clean, as before.
    if (state != engine.TrackState.empty) {
      for (var lane = 0; lane < laneCount(channel); lane++) {
        final key = (channel, lane);
        // The lane has no chain, so the image holds the input's whole chain,
        // Post entries included (#1741).
        if (_laneHeard.contains(key) ||
            (_laneEffects[key]?.isNotEmpty ?? false) ||
            _inheritableChain(channel, lane) == null) {
          continue;
        }
        final attached = _engine.heardAttach(channel: channel, lane: lane);
        // Without the image the overdub would play back dry: while the
        // engine cannot attach one yet the press is refused, as while a
        // recipe is in flight. A lane with no take has nothing to attach to.
        if (attached == engine.EngineResult.notReady) {
          // Owed one retry, as a fresh capture's refusal is; a retry that
          // is still refused says so on the track.
          _oweRecordRetry(channel);
          return attached.toRepo;
        }
        // Nor while there is no memory for it: the loops fill it all.
        if (attached == engine.EngineResult.capacity) return attached.toRepo;
        if (attached.isOk) _lanePrinted.remove(key);
      }
    }
    _imageRevision = (_imageRevision + 1) & 0xffffffff;
    if (_imageRevision == 0) _imageRevision = 1;
    final result = _engine.recordWithImage(
      RecordImage(
        revision: _imageRevision,
        lanes: source,
        laneFx: recipes,
        heardLanes: heardLanes,
      ),
      channel: channel,
    );
    if (result.isOk) {
      _pendingImages[channel] = _PendingImage(
        _imageRevision,
        images,
        balances,
        sources,
        {
          for (var lane = 0; lane < laneCount(channel); lane++)
            _laneInput[(channel, lane)] ?? lane,
        },
        inherited,
        inheritedInputs,
        inheritedHandles,
        clearOnCommit: state == engine.TrackState.empty,
        printed: printed,
      );
      _reproject();
    } else {
      detached.forEach(_engine.discardPreparedPlugin);
      // The engine's own fresh-capture refusal (#1146): the callback may
      // still hold this track's buffers for one block. Owed one retry.
      if (result == engine.EngineResult.notReady &&
          state == engine.TrackState.empty) {
        _oweRecordRetry(channel);
      }
    }
    return result.toRepo;
  }

  void _oweRecordRetry(int channel) {
    if (_dueRecord?.refused ?? false) return;
    _waitingRecord = _WaitingRecord(channel, refused: true);
  }

  /// A later action on [channels]: a Record press that waits there is not
  /// wanted any more, and no take may start behind it. Play, the Stops, Clear,
  /// Undo, Redo, Peel, Bounce and what ends a take call this.
  void _callOffRecord(Iterable<int> channels) {
    if (channels.contains(_waitingRecord?.channel)) _waitingRecord = null;
  }

  /// What the takes that have not landed yet will run live once they do, by
  /// lane: each one's Post entries (#1741), its chain switched on. A take
  /// waiting for its start (a count-in, the next bar, a sound) keeps the
  /// lane's old chain until it lands, so every load counts these instead:
  /// once landed, a take playing its image is never held (#1713). The takes
  /// of the [leaving] tracks will not land.
  Map<FxAddress, List<TrackEffect>> _takeChargesPending(Set<int> leaving) => {
    for (final MapEntry(key: channel, value: pending) in _pendingImages.entries)
      if (!leaving.contains(channel))
        for (final MapEntry(key: lane, value: effects)
            in pending.inherited.entries)
          FxAddress(stage: FxStage.loop, index: channel, lane: lane): effects
              .sublist(fxPreCount(effects)),
  };

  /// Whether a take's [post] entries on lane [at] fit the budget beside
  /// [charges] (the Post entries of the same press's other lanes) and the
  /// rest of the rig, the takes not landed yet included ([_fxLoadAt]) but
  /// those of the [leaving] tracks, their chains switched on as a take's come
  /// in.
  bool _takeChargeFits(
    Map<FxAddress, List<TrackEffect>> charges,
    FxAddress at,
    List<TrackEffect> post,
    Set<int> leaving,
  ) {
    final rate = _fxRate;
    final period = _fxPeriod;
    final replaced = {...charges, at: post};
    return _fxLoadAt(
          rate,
          period,
          replaced: replaced,
          switches: {for (final lane in replaced.keys) lane: true},
          leaving: leaving,
          // Heard on its inputs or not, a track records the same (SEG-125).
          through: const {},
        ) <=
        fxBudgetNs(rate, period: period);
  }

  /// Drops the remembered per-lane mutes for [channel] — used when the engine
  /// itself force-unmutes (clear, record-from-empty, redo-from-empty), so the
  /// restart replay can't resurrect a stale mute over an audible track.
  void _forgetLaneMutes(int channel, {bool notify = true}) {
    final mutedLanes = [
      for (final entry in _laneMute.entries)
        if (entry.key.$1 == channel && entry.value) entry.key.$2,
    ];
    _laneMute.removeWhere((key, _) => key.$1 == channel);
    _stopMuted.removeWhere((key, _) => key.$1 == channel);
    if (notify) {
      for (final lane in mutedLanes) {
        onLaneChainChanged?.call(channel, lane);
      }
    }
  }

  /// Copies lane [lane] of track [channel]'s routed input chain onto the lane
  /// by value, with a fresh provenance stamp — the one inheritance mechanism,
  /// used by part 4's explicit re-sync ([resyncLaneChainFromInput]). Returns
  /// whether the lane's chain was replaced; both dry input shapes bail (see
  /// [laneCanInheritFromInput]) and leave the lane untouched.
  bool _inheritMonitorChainOntoLane(int channel, int lane) {
    final input = _laneInput[(channel, lane)] ?? lane;
    final chain = _inheritableChain(channel, lane);
    if (chain == null) return false;
    // D-P1: a plugin in the monitor chain can't be value-copied — capture
    // its live opaque state so the lane re-instantiates a frozen instance
    // from that exact state on playback. The recorded audio is dry either
    // way, so a capture failure just drops the entry (bypassed) without
    // affecting the take.
    final captured = <TrackEffect>[];
    for (var i = 0; i < chain.length; i++) {
      final fx = _capturePluginForLane(chain[i], input, i);
      if (fx != null) captured.add(fx);
    }
    // The take's entries are new identities (A9): fresh slot ids, never the
    // input chain's.
    final snapshot = withFreshSlotIds(captured);
    final result = setLaneEffects(
      channel: channel,
      lane: lane,
      effects: snapshot,
      chainEnabled: true,
    );
    if (!result.isOk) return false;
    setLaneChainMeta(
      channel: channel,
      lane: lane,
      inheritedFrom: snapshot.isEmpty ? const [] : [input],
    );
    // The take's chain just changed under the repository's own hand — notify
    // so the bloc persists it (F3: without this, a restart replays the
    // pre-take chain from settings).
    onLaneChainChanged?.call(channel, lane);
    return true;
  }

  /// Lane [lane] of track [channel]'s routed input chain when there is
  /// something to inherit, else null — the ONE place the "is there anything to
  /// copy" rule lives, so the predicate and the copy can never disagree.
  ///
  /// Null covers every non-inheritable shape: no such input, and the two dry
  /// ones the record-time snapshot bails on (an empty chain, and a
  /// chain-DISABLED one — D2/D-CHAINDIS, R18).
  ///
  /// Bounded by [kMaxMonitoredInputs], which covers instrument sources
  /// (#1197): an instrument lane inherits its monitor chain like a
  /// hardware one. No caller passes one before Part 3c.
  List<TrackEffect>? _inheritableChain(int channel, int lane) {
    final input = _laneInput[(channel, lane)] ?? lane;
    if (input < 0 || input >= kMaxMonitoredInputs) return null;
    final source = inputChainSource(input);
    final chain = _monitorEffects[source];
    if (chain == null || chain.isEmpty) return null;
    // A chain switched off because it did not fit is heard dry, like one the
    // player switched off (#1515).
    if (fxChainHeld(FxAddress(stage: FxStage.input, index: source))) {
      return null;
    }
    return monitorChainEnabled(source) ? chain : null;
  }

  /// Whether lane [lane] of track [channel] has an inheritable routed input
  /// chain (see [_inheritableChain]). Gates part 4's re-sync action so it is
  /// never offered when it would do nothing.
  bool laneCanInheritFromInput(int channel, int lane) =>
      _inheritableChain(channel, lane) != null;

  /// Re-copies lane [lane] of track [channel]'s routed input chain onto the
  /// lane by value with a fresh provenance stamp (A6/R13) — part 4's explicit,
  /// user-initiated re-sync. Never automatic: an overdub never re-inherits
  /// (A7), and nothing here propagates to any other take. Returns whether the
  /// chain was replaced (`false` when there is nothing inheritable — see
  /// [laneCanInheritFromInput]).
  bool resyncLaneChainFromInput({required int channel, required int lane}) =>
      _inheritMonitorChainOntoLane(channel, lane);

  /// Snapshots one monitor chain entry onto a recording lane. Built-in effects
  /// copy by value; a plugin captures its live state blob from monitor slot
  /// `(input, index)`. Returns null when a plugin's capture fails (the entry is
  /// dropped → bypassed on playback; the dry take is unaffected).
  TrackEffect? _capturePluginForLane(TrackEffect fx, int input, int index) {
    if (fx is! PluginEffect) return fx;
    final handle = _monitorSlots[(inputChainSource(input), index)];
    // Not loaded (engine settling): keep the entry + any prior persisted state.
    if (handle == null) return fx;
    final blob = _engine.pluginStateGet(handle);
    // Loaded but capture failed: drop the entry so the lane plays dry for it
    // (bypass). The recorded buffer is dry regardless, so the take is unharmed.
    if (blob.isEmpty) return null;
    return fx.copyWith(state: base64Encode(blob));
  }

  /// Halts track [channel]'s playback (retaining the buffer).
  EngineResult stopTrack({int channel = 0}) {
    _callOffRecord([channel]);
    return _engine.stopTrack(channel: channel).toRepo;
  }

  /// Stops track [channel] alone: now, at the end of its pass, or faded out
  /// over [fadeSeconds], after which its own Fade is back. A second call
  /// while the stop waits ([Track.wait]) stops it now; [play] calls it off.
  ///
  /// [last] says no other track is heard. A stop that lands at once then stops
  /// everything, and one that waits stops [channel] alone. In Sync the running
  /// primary track always takes along whatever runs when its stop lands, but
  /// for the tracks a [play] or [record] called off. A track stopped alone
  /// stays stopped when the rig later starts again from a full stop.
  EngineResult stopTrackWhen(
    TrackStop when, {
    int channel = 0,
    double fadeSeconds = 0,
    bool last = false,
  }) {
    _callOffRecord([channel]);
    return _engine
        .stopTrackWhen(
          when.toEngine,
          channel: channel,
          fadeSeconds: fadeSeconds,
          last: last,
        )
        .toRepo;
  }

  /// The Rec-mode Stop's mute (#1773, [AudioEngine.spareTail]): the next
  /// mute of track [channel], landing on it stopped, lets the Post tail its
  /// Stop set ringing drain. It reserves room for the [following] commands
  /// the caller sends next and refuses ([EngineResult.notReady]) when they
  /// would not all fit. Nothing to remember across a restart: the engine
  /// drops it when the track runs again.
  EngineResult spareTail({int channel = 0, int following = 0}) {
    if (!_intendRunning) return EngineResult.ok;
    return _engine.spareTail(channel: channel, following: following).toRepo;
  }

  /// Resumes playback of track [channel], in phase with the loop. With
  /// [aligned] it plays from its own beginning instead, and waits for the
  /// loop's next top while the loop runs ([Track.wait]); a second call while
  /// it waits calls the start off.
  EngineResult play({int channel = 0, bool aligned = false}) {
    if (_transportReserved) return EngineResult.notReady;
    _callOffRecord([channel]);
    final tracks = _engine.snapshot().tracks;
    if (channel >= 0 &&
        channel < tracks.length &&
        (tracks[channel].pendingLaunch != null ||
            tracks[channel].countInCancelGrace)) {
      return _engine.cancelArm(channel: channel).toRepo;
    }
    // Play waits for an admitted pair; an owed pair never blocks playback.
    return !recordStartSettingsSettled
        ? EngineResult.notReady
        : _engine.play(channel: channel, aligned: aligned).toRepo;
  }

  /// Erases track [channel] (resets the master if all tracks empty), leaving a
  /// restore point: [undo] puts the take back, chains and mutes included.
  ///
  /// The take's FX chains are dropped (cache + engine): a cleared track is
  /// empty, so a subsequent record-from-empty through a *dry* monitor must land
  /// a dry take — not inherit the erased take's chain (the "leftover from a
  /// previous config" bug). They are snapshotted first, so undoing the
  /// clear can put them back. It does NOT touch routing (`_laneInput` /
  /// `_laneOutput` /
  /// `_laneVolume`), which is the track's config, not the take.
  ///
  /// This is the USER's clear. [applySession] uses [_clearDestructive]
  /// instead — loading a session must never be undoable.
  ///
  /// The clear is the last undoable clear, as a [clearAll] is (#1707): while
  /// it stands, an Undo on another track with nothing newer of its own
  /// restores it ([LooperState.undoRestoresClear]), so a hold-clear that left
  /// the selection elsewhere comes back from the Undo pedal.
  EngineResult clear({int channel = 0}) {
    if (_transportReserved) return EngineResult.notReady;
    if (_goesBeforeBounce({channel}, () => clear(channel: channel))) {
      return EngineResult.ok;
    }
    final result = _clearTrack(channel);
    // A refused native clear leaves the prior restore/group ownership, and
    // so does a clear with nothing to give back (an empty track): nothing
    // was erased that an Undo could restore, as with an empty Clear all
    // (#1642).
    if (result.isOk) _formClearGroup([channel], all: false);
    return result;
  }

  EngineResult _clearTrack(int channel) {
    _callOffRecord([channel]);
    final result = _engine.clearUndoable(channel: channel);
    if (!result.isOk) return result.toRepo;
    _pendingClearUndo.remove(channel);
    _restoreFxStaged.remove(channel);
    _snapshotForClearRestore(channel);
    _dropTakeState(channel);
    // A capture the clear froze comes back audible (a capturing track is
    // never observed muted, and the engine files its point with every lane
    // unmuted): remember it that way, or a restart would replay a mute the
    // engine never restored.
    if (result.isOk && _engine.clearRestorePending(channel: channel)) {
      final snapshot = _clearRestore[channel];
      if (snapshot != null) {
        _clearRestore[channel] = {
          for (final entry in snapshot.entries)
            entry.key: (
              effects: entry.value.effects,
              chainEnabled: entry.value.chainEnabled,
              inheritedFrom: entry.value.inheritedFrom,
              muted: false,
            ),
        };
      }
    }
    return result.toRepo;
  }

  /// Clears every track in [channels] as ONE grouped edit (accepted design,
  /// slice 2): the next [undo] on any of them restores the whole group —
  /// each take's content, layers, length and previous playing or stopped
  /// state — and the next [redo] after that re-clears the group. A track
  /// caught capturing is frozen stopped at the clear and comes back stopped,
  /// never as a resumed capture; a cancelled arm stays idle.
  ///
  /// The group holds only while every member still offers its restore point:
  /// a fresh take on a member retires that member's point (the engine's
  /// rule), and the group with it — the per-track history then answers as
  /// usual, and nothing newer is overwritten.
  ///
  /// With no [channels] (a second Clear all on a rig already empty) nothing
  /// is erased, so the last group stays undoable (#1642).
  EngineResult clearAll(Iterable<int> channels) =>
      _clearTracks(channels, all: true);

  /// When a [clearAll] can take every loop, or null when it can now.
  ///
  /// Two things hold it back. The device warms up, or its record offset is
  /// owed: the transport is closed until the player's config is heard. Or the
  /// callback has not run what was posted before it: the engine refuses a
  /// track whose length edit is on its way, and a take just asked for is not
  /// on the rig yet. Waiting clears them all as the one group an Undo brings
  /// back.
  ///
  /// Completes with true at the poll that finds the way clear, or after
  /// [_clearAllPollLimit] polls of a callback that does not answer. Completes
  /// with false when the rig pressed on is on its way out: a session took the
  /// audio, the engine stopped, or the interface went.
  Future<bool>? get clearAllReady {
    if (!_isPolling || !_intendRunning || _sessionAudioReserved) return null;
    if (!_transportReserved && _engine.commandsSettled) return null;
    return (_clearAllWait ??= _ClearAllWait()).ready.future;
  }

  _ClearAllWait? _clearAllWait;

  static const _clearAllPollLimit = 4;

  void _settleClearAllWait(EngineSnapshot snapshot) {
    final wait = _clearAllWait;
    if (wait == null) return;
    final lost =
        _sessionAudioReserved || !_intendRunning || !snapshot.devicePresent;
    if (!lost) {
      if (_transportReserved) return;
      if (!_engine.commandsSettled && ++wait.polls < _clearAllPollLimit) return;
    }
    _clearAllWait = null;
    wait.ready.complete(!lost);
  }

  /// Clears [channels] as one undoable clear: a Clear all's ([all]), or the
  /// tracks a looper mode cannot take ([clearLooperModeBlock]).
  EngineResult _clearTracks(Iterable<int> channels, {required bool all}) {
    if (_transportReserved) return EngineResult.notReady;
    final tracks = channels.toSet();
    if (_goesBeforeBounce(tracks, () => _clearTracks(tracks, all: all))) {
      return EngineResult.ok;
    }
    _pendingClearGroupUndo = const {};
    // A Clear all is for every track, the empty ones included.
    if (all) _waitingRecord = null;
    if (channels.isEmpty) return EngineResult.ok;
    final cleared = <int>[];
    final refused = <int>{};
    var result = EngineResult.ok;
    for (final channel in channels) {
      final rc = _clearTrack(channel);
      if (!rc.isOk) {
        result = rc;
        refused.add(channel);
        continue;
      }
      cleared.add(channel);
    }
    _formClearGroup(cleared, all: all, refused: refused);
    return result;
  }

  /// Makes [cleared] the last undoable clear: one track's ([all] false) or a
  /// Clear all's. It replaces the clear before it, and its Undo is offered
  /// from every track until something newer retires it. A track's clear
  /// that leaves nothing to restore keeps the clear before it. A Clear all
  /// always replaces it, and its own redo group too; a track's clear leaves
  /// the redo group of an undone clear to its members' Redo, as before.
  /// [refused] are the tracks a Clear all could not clear: they keep their
  /// take, and their Undo stays their own.
  void _formClearGroup(
    Iterable<int> cleared, {
    required bool all,
    Set<int> refused = const {},
  }) {
    final group = <int>{};
    final pending = <int>{};
    for (final channel in cleared) {
      // Members are the takes the clear can give back, by the engine's own
      // account: a restore point filed now (a playing or stopped take), or
      // one still to be filed (a capture the clear froze — confirmed once
      // its report lands, dropped if the capture had nothing). A redo-only
      // track is erased but has no restore point, so it is not what the
      // group's undo restores.
      if (_engine.undoRestoresClear(channel: channel)) {
        group.add(channel);
      } else if (_engine.clearRestorePending(channel: channel)) {
        pending.add(channel);
      }
    }
    if (!all && group.isEmpty && pending.isEmpty) return;
    // A track's clear whose only point is still to be filed may turn out to
    // have frozen a capture that held nothing: keep the clear before it
    // until the engine says, so that one is not lost ([_intactClearGroup]).
    _clearFallback = !all && group.isEmpty
        ? (
            group: _clearGroup,
            pending: _clearGroupPending,
            all: _clearGroupIsAll,
            mark: _clearMark,
          )
        : null;
    _clearGroup = group;
    _clearGroupPending = pending;
    _clearGroupIsAll = all;
    if (all) _clearRedoGroup = const {};
    _pendingClearGroupUndo = const {};
    _clearMark = _markClear(_engine.snapshot(), refused: refused);
  }

  /// The channels the last undoable clear ([clear] or [clearAll]) erased
  /// with a restore point.
  Set<int> _clearGroup = const {};

  /// Frozen captures of the last undoable clear whose restore point is still
  /// to be filed: promoted to [_clearGroup] when it lands, dropped when the
  /// capture turned out to hold nothing.
  Set<int> _clearGroupPending = const {};

  /// Whether the last undoable clear is a [clearAll].
  bool _clearGroupIsAll = false;

  /// The rig's history as the last undoable clear left it, which tells the
  /// tracks with an edit of their own since ([LooperState.editedSinceClear]).
  _ClearMark _clearMark = (seq: 0, empty: const {}, refused: const {});

  /// The clear before a track's clear whose point is still to be filed: the
  /// last clear again if that point never lands, dropped once it does.
  ({Set<int> group, Set<int> pending, bool all, _ClearMark mark})?
  _clearFallback;

  /// The channels an undone [clearAll] restored, and the tracks it was
  /// refused on. A track's undone clear needs no group: its Redo is the
  /// track's own, and forms the clear again ([redo]).
  Set<int> _clearRedoGroup = const {};
  Set<int> _clearRedoRefused = const {};

  /// A grouped undo waits for every frozen point before changing any member.
  Set<int> _pendingClearGroupUndo = const {};

  /// Tracks whose undo waits for the clear's frozen restore point to land:
  /// tapped at a frozen clear, restored on the first poll after the engine
  /// files the point, forgotten when the capture held nothing (or a fresh
  /// take retired the point first).
  final Set<int> _pendingClearUndo = {};

  /// Settles the deferred taps whose point has landed or never will: the
  /// take comes back (audio from the engine, chains from the snapshot), or
  /// nothing does and the snapshot is dropped so an empty track carries no
  /// leftover chain (the rule [_dropTakeState] enforces at the clear).
  void _settlePendingClearUndos() {
    _drainHistoryFx();
    if (_pendingClearGroupUndo.isNotEmpty &&
        !_pendingClearGroupUndo.any(
          (channel) => _engine.clearRestorePending(channel: channel),
        )) {
      final requested = _pendingClearGroupUndo;
      _pendingClearGroupUndo = const {};
      final group = _intactClearGroup();
      if (group.isNotEmpty && requested.containsAll(group)) {
        _undoClearGroup(group);
      }
    }
    if (_pendingClearUndo.isEmpty) return;
    for (final channel in _pendingClearUndo.toList()) {
      if (_engine.clearRestorePending(channel: channel)) continue;
      _pendingClearUndo.remove(channel);
      if (_engine.undoRestoresClear(channel: channel)) {
        _undoTrack(channel);
      } else {
        _clearRestore.remove(channel);
        _restoreFxStaged.remove(channel);
        // A void member has no re-clear to offer the restored group.
        _clearRedoGroup = _clearRedoGroup.difference({channel});
      }
    }
  }

  static _ClearMark _markClear(
    EngineSnapshot s, {
    Set<int> refused = const {},
  }) => (
    seq: s.tracks.fold(
      0,
      (newest, t) => t.historySeq > newest ? t.historySeq : newest,
    ),
    // A first take still recording files no undo entry when it ends, so it
    // counts with the empty tracks: a take there later is newer.
    empty: {
      for (var channel = 0; channel < s.tracks.length; channel++)
        if (s.tracks[channel].state == engine.TrackState.empty ||
            s.tracks[channel].state == engine.TrackState.recording)
          channel,
    },
    refused: refused,
  );

  /// The tracks with an edit of their own since the last undoable clear;
  /// empty while there is none. A track has one when its next Undo takes
  /// back an edit filed after the clear (the engine numbers every layer,
  /// peel, length edit, bounce and redo in one order), when it was empty or
  /// recording its first take at the clear and has a take now, or when the
  /// Clear all was refused on it.
  /// The cleared tracks are left out: a fresh take on one retires the whole
  /// clear instead ([_intactClearGroup]).
  Set<int> _editedSinceClear(EngineSnapshot s) {
    if (_clearGroup.isEmpty && _clearGroupPending.isEmpty) return const {};
    final mark = _clearMark;
    return {
      for (var channel = 0; channel < s.tracks.length; channel++)
        if (!_clearGroup.contains(channel) &&
            !_clearGroupPending.contains(channel) &&
            (s.tracks[channel].historySeq > mark.seq ||
                (mark.empty.contains(channel) &&
                    s.tracks[channel].state != engine.TrackState.empty) ||
                mark.refused.contains(channel)))
          channel,
    };
  }

  /// The last clear's group while every member still restores a cleared
  /// take; empty while one does not.
  ///
  /// A frozen member whose point is still to be filed counts as a member.
  /// The repository parks the whole group's Undo until every point lands,
  /// then asks the engine to check all recovered lengths before restoring.
  Set<int> _intactClearGroup() {
    // Frozen members first: a filed point makes a member; neither pending
    // nor filed means the capture held nothing to give back.
    if (_clearGroupPending.isNotEmpty) {
      final group = {..._clearGroup};
      final pending = <int>{};
      for (final channel in _clearGroupPending) {
        if (_engine.clearRestorePending(channel: channel)) {
          pending.add(channel);
        } else if (_engine.undoRestoresClear(channel: channel)) {
          group.add(channel);
        }
      }
      _clearGroup = group;
      _clearGroupPending = pending;
      final fallback = _clearFallback;
      if (fallback != null && (group.isNotEmpty || pending.isEmpty)) {
        _clearFallback = null;
        // The frozen capture held nothing: the clear before it is the last
        // clear again.
        if (group.isEmpty) {
          _clearGroup = fallback.group;
          _clearGroupPending = fallback.pending;
          _clearGroupIsAll = fallback.all;
          _clearMark = fallback.mark;
          return _intactClearGroup();
        }
      }
    }
    for (final channel in _clearGroup) {
      if (_engine.undoRestoresClear(channel: channel)) continue;
      // The engine retired the point (a fresh take): the group is gone, and
      // a later single clear on that track must not re-form it.
      _clearGroup = const {};
      _clearGroupPending = const {};
      return const {};
    }
    return {..._clearGroup, ..._clearGroupPending};
  }

  /// Whole-rig recovery from a clear-all: the intact group comes back as one
  /// operation; otherwise every track that still holds a clear restore point
  /// is restored on its own (a group the engine partly retired, or a single
  /// clear since).
  EngineResult undoClearAll() {
    if (_transportReserved) return EngineResult.notReady;
    _settlePendingClearUndos();
    final group = _intactClearGroup();
    _callOffRecord(group);
    if (group.isNotEmpty && _clearGroupIsAll) return _undoClearGroup(group);
    var result = EngineResult.ok;
    for (final track in lastState.tracks) {
      if (!track.clearRestore) continue;
      _callOffRecord([track.channel]);
      // Each point once: the single clear's group is restored as itself, and
      // no other track's restore is redirected to it.
      final rc = group.contains(track.channel)
          ? _undoClearGroup(group)
          : _undoTrack(track.channel);
      if (!rc.isOk) result = rc;
    }
    return result;
  }

  /// The destructive clear: same erasure, no way back. Session load only.
  EngineResult _clearDestructive({int channel = 0}) {
    final result = _engine.clear(channel: channel);
    if (!result.isOk) return result.toRepo;
    _pendingClearGroupUndo = const {};
    _pendingClearUndo.remove(channel);
    _clearRestore.remove(channel);
    _restoreFxStaged.remove(channel);
    _historyFx.removeWhere((key, _) => key.$1 == channel);
    _forgetLaneMutes(channel, notify: false);
    // Session apply sends exactly one final recipe per target after this clear.
    _laneEffects.removeWhere((key, _) => key.$1 == channel);
    _laneChainEnabled.removeWhere((key, _) => key.$1 == channel);
    _laneChainMeta.removeWhere((key, _) => key.$1 == channel);
    _lanePrinted.removeWhere((key, _) => key.$1 == channel);
    return result.toRepo;
  }

  /// The erasure both clears share: forget the remembered mutes (the engine
  /// force-unmutes every lane) and empty the take's chains in cache + engine,
  /// persisting each (F3 — without this, settings keeps the erased take's chain
  /// and a restart replays it onto the fresh take). The chain flag resets to
  /// the enabled default and the inheritance meta is dropped alongside — a
  /// cleared lane is dry with no history; [undo]'s restore puts both back from
  /// the [_clearRestore] snapshot.
  void _dropTakeState(int channel) {
    _forgetLaneMutes(channel);
    final clearedLanes = {
      for (final key in _laneEffects.keys)
        if (key.$1 == channel) key.$2,
      for (final key in _laneChainEnabled.keys)
        if (key.$1 == channel) key.$2,
      for (final key in _historyFx.keys)
        if (key.$1 == channel) key.$2,
    };
    for (final lane in clearedLanes) {
      _requestHistoryFx(
        channel,
        lane,
        effects: const [],
        enabled: true,
        inheritedFrom: const [],
        restoring: false,
      );
    }
  }

  /// Captures what a clear on [channel] is about to throw away and the engine
  /// cannot give back: the take's per-lane FX chains and mutes. Keyed by
  /// channel, replaced by the next clear on the same track.
  ///
  /// Deliberately NOT invalidated here when the engine retires its restore
  /// point (a fresh recording does, two different ways). Mirroring those rules
  /// in Dart would be a second copy of the engine's bookkeeping, drifting on
  /// its own; a
  /// stale entry is inert instead, because it is only ever applied when
  /// [AudioEngine.undoRestoresClear] says a restore actually happened.
  void _snapshotForClearRestore(int channel) {
    // Include mute-only lanes: an empty enabled chain still has remembered
    // mute intent that must round-trip through Clear and Undo.
    final lanes = {
      for (final key in _laneEffects.keys)
        if (key.$1 == channel) key.$2,
      for (final key in _laneChainEnabled.keys)
        if (key.$1 == channel) key.$2,
      for (final key in _laneMute.keys)
        if (key.$1 == channel) key.$2,
    };
    _clearRestore[channel] = {
      for (final lane in lanes)
        lane: (
          effects: List<TrackEffect>.of(
            _laneEffects[(channel, lane)] ?? const [],
          ),
          // R15: disable a chain → clear → restore must come back disabled,
          // so the chain flag (and the inheritance marker) ride the snapshot
          // beside the chain itself.
          chainEnabled: laneChainEnabled(channel, lane),
          inheritedFrom: _laneChainMeta[(channel, lane)] ?? const [],
          muted: _laneMute[(channel, lane)] ?? false,
        ),
    };
  }

  /// Removes the most recent overdub layer on track [channel] — or, on a track
  /// the user cleared, restores the take.
  ///
  /// The engine puts the audio, transport and mutes back; the chains are the
  /// repository's to restore, since the engine is a pure sink that holds only
  /// what this class pushes. Asked BEFORE the undo: the engine's answer
  /// describes the next tap, and the snapshot it derives from does not flip
  /// until the audio thread applies the restore.
  ///
  /// While the last clear ([clear] or [clearAll]) can still be undone, an
  /// undo on a track with nothing newer of its own restores that clear
  /// ([LooperState.undoRestoresClear], #1634, #1707). Clear all selects
  /// track 1, which is often not a member, and a track's hold-clear can
  /// leave the selection on another track, so every surface's Undo (pedal,
  /// keyboard, MIDI and CTRL bindings) reaches the restore from there. A
  /// restore point of the track's own does not stop it: the later clear
  /// replaced that one as the last clear, so it is older, and the next Undo
  /// reaches it.
  ///
  /// With [restoresClear] false the undo stays on [channel]'s own history
  /// whatever was cleared since.
  EngineResult undo({int channel = 0, bool restoresClear = true}) {
    if (_transportReserved) {
      return EngineResult.notReady;
    }
    if (_bounceTracks.contains(channel)) {
      return _reportRecoveryResult(EngineResult.notReady, redo: false);
    }
    _callOffRecord([channel]);
    _settlePendingClearUndos();
    // A grouped clear comes back as one operation, whichever member is asked.
    final group = _intactClearGroup();
    final bounce = _engine.bounceGroup(channel: channel, redo: false);
    // A Bounce made since the clear is undone before it.
    final clearNewest =
        restoresClear &&
        group.isNotEmpty &&
        (bounce == null
            ? state.undoRestoresClear(channel)
            : !_editedSinceClear(_engine.snapshot())
                  .contains(bounce.destination));
    if (group.contains(channel) || clearNewest) {
      _callOffRecord(group);
      return _undoClearGroup(group);
    }
    if (bounce != null) return _startBounceRecovery(bounce, redo: false);
    return _undoTrack(channel);
  }

  EngineResult _undoClearGroup(Set<int> group) {
    if (group.any(_bounceTracks.contains)) {
      return _reportRecoveryResult(EngineResult.notReady, redo: false);
    }
    if (group.any((channel) => _engine.clearRestorePending(channel: channel))) {
      _pendingClearGroupUndo = group;
      return EngineResult.ok;
    }
    final ordered = group.toList()
      ..sort()
      ..forEach(_stageClearUndoFx);
    if (ordered.any((member) => !_clearUndoFxReady(member))) {
      _pendingClearGroupUndo = group;
      return EngineResult.ok;
    }
    final gate = _historyModeGate(ordered, redo: false);
    if (!gate.isOk) {
      ordered.forEach(_cancelStagedClearUndoFx);
      return gate;
    }
    for (final member in ordered) {
      final result = _undoTrack(member);
      if (!result.isOk) return result;
    }
    // A track's clear leaves an undone Clear all's grouped Redo alone.
    if (_clearGroupIsAll) {
      _clearRedoGroup = group;
      _clearRedoRefused = _clearMark.refused;
    }
    _clearGroup = const {};
    _clearGroupPending = const {};
    return EngineResult.ok;
  }

  /// One track's undo. A tap at a frozen clear (its point still to be filed)
  /// is held here rather than handed to the engine, and taken on the first
  /// poll after the point lands ([_settlePendingClearUndos]) so the chains
  /// come back with the take; a capture that held nothing is then forgotten
  /// instead of being restored onto an empty track.
  EngineResult _undoTrack(int channel) {
    if (_bounceTracks.contains(channel)) {
      return _reportRecoveryResult(EngineResult.notReady, redo: false);
    }
    if (_engine.clearRestorePending(channel: channel)) {
      _pendingClearUndo.add(channel);
      return EngineResult.ok;
    }
    final restoresClear = _engine.undoRestoresClear(channel: channel);
    if (restoresClear) {
      _stageClearUndoFx(channel);
      if (!_clearUndoFxReady(channel)) {
        _pendingClearUndo.add(channel);
        return EngineResult.ok;
      }
    }
    final gate = _historyModeGate([channel], redo: false);
    if (!gate.isOk) {
      if (restoresClear) _cancelStagedClearUndoFx(channel);
      return gate;
    }
    final result = _reportRecoveryResult(
      _engine.undo(channel: channel).toRepo,
      redo: false,
    );
    if (restoresClear && result == EngineResult.ok) {
      _restoreClearedTake(channel);
    } else if (restoresClear) {
      _cancelStagedClearUndoFx(channel);
    }
    return result;
  }

  /// Puts a restored take's chains and mutes back (cache + engine), persisting
  /// each chain so a restart replays the restored take rather than the emptied
  /// one the clear wrote.
  void _restoreClearedTake(int channel) {
    final snapshot = _clearRestore.remove(channel);
    _restoreFxStaged.remove(channel);
    if (snapshot == null) return;
    for (final entry in snapshot.entries) {
      // The complete restored recipe, including its power flag and
      // provenance, was acknowledged before the audio Undo was admitted.
      onLaneChainChanged?.call(channel, entry.key);
      // The engine restored the lane mutes from its own record; remember them
      // to match, or the restart replay would resurrect the clear's
      // force-unmute.
      _laneMute[(channel, entry.key)] = entry.value.muted;
    }
  }

  /// Re-applies the most recently undone overdub layer on track [channel].
  /// A redo that resurrects an undone-to-empty track comes back unmuted
  /// engine-side; the remembered mutes are forgotten to match.
  EngineResult redo({int channel = 0}) {
    if (_transportReserved) {
      return EngineResult.notReady;
    }
    if (_bounceTracks.contains(channel)) {
      return _reportRecoveryResult(EngineResult.notReady, redo: true);
    }
    _callOffRecord([channel]);
    // Cancel a grouped undo before settling it: every member is still clear.
    if (_pendingClearGroupUndo.contains(channel)) {
      _pendingClearGroupUndo.forEach(_cancelStagedClearUndoFx);
      _pendingClearGroupUndo = const {};
      return EngineResult.ok;
    }
    if (_pendingClearUndo.remove(channel)) {
      _cancelStagedClearUndoFx(channel);
      return EngineResult.ok;
    }
    _settlePendingClearUndos();
    final bounce = _engine.bounceGroup(channel: channel, redo: true);
    if (bounce != null) return _startBounceRecovery(bounce, redo: true);
    if (_clearRedoGroup.contains(channel)) {
      final group = _clearRedoGroup;
      if (group.every((member) => _engine.redoReclears(channel: member))) {
        final ordered = group.toList()..sort();
        final gate = _historyModeGate(ordered, redo: true);
        if (!gate.isOk) return gate;
        _callOffRecord(group);
        for (final member in ordered) {
          final result = _redoTrack(member);
          if (!result.isOk) return result;
        }
        _clearRedoGroup = const {};
        _clearGroup = group;
        _clearGroupPending = const {};
        _clearGroupIsAll = true;
        _clearFallback = null;
        // The re-clear is the newest edit now.
        _clearMark = _markClear(_engine.snapshot(), refused: _clearRedoRefused);
        return EngineResult.ok;
      }
      _clearRedoGroup = const {};
    }
    final reclears = _engine.redoReclears(channel: channel);
    final result = _redoTrack(channel);
    // A redone clear is a clear again, and the last one (#1707).
    if (result.isOk && reclears) _formClearGroup([channel], all: false);
    return result;
  }

  /// Changes cached take metadata only after the native history edit succeeds.
  EngineResult _redoTrack(int channel) {
    final gate = _historyModeGate([channel], redo: true);
    if (!gate.isOk) return gate;
    final reclears = _engine.redoReclears(channel: channel);
    final snapshot = _engine.snapshot();
    final wasEmpty =
        channel >= 0 &&
        channel < snapshot.tracks.length &&
        snapshot.tracks[channel].state == engine.TrackState.empty;
    final result = _reportRecoveryResult(
      _engine.redo(channel: channel).toRepo,
      redo: true,
    );
    if (!result.isOk) return result;
    if (reclears) {
      _snapshotForClearRestore(channel);
      _dropTakeState(channel);
    } else if (wasEmpty) {
      _forgetLaneMutes(channel);
    }
    return result;
  }

  /// Removes the newest overdub layer on track [channel] as one history
  /// entry (Peel): the pre-pass image plays, [undo] restores the layer, and
  /// the redo branch is dropped. The original take is never removed.
  ///
  /// The engine's answer is the result: a peel is a synchronous layer swap
  /// that changes no take metadata, so there is no cache work here (unlike a
  /// Clear restore). [EngineResult.notReady] while a Session is being
  /// applied, like [undo]. A member of a grouped Clear All that is peeled
  /// afterwards has a newer edit, which the group logic already excludes.
  EngineResult peel({int channel = 0}) {
    if (_transportReserved || _bounceTracks.contains(channel)) {
      return EngineResult.notReady;
    }
    _callOffRecord([channel]);
    return _engine.peel(channel: channel).toRepo;
  }

  // ---- Bounce (#1202, Part 5) ----

  /// Renders [render] and puts the result on track [destination], stopped or,
  /// when a source was heard and [keepSources] is false, taking over from the
  /// sources, which are cleared on the same frame. The destination becomes a
  /// stereo pair at unity with no effects of its own, and keeps its recording
  /// inputs and outputs. All tracks effects are never included.
  ///
  /// Refused, with no run, by [measureBounce]'s refusals, by
  /// [EngineResult.alreadyRunning] while a render runs, and by
  /// [EngineResult.notReady] while another Bounce goes in. Later refusals
  /// come in the run's outcome: [EngineResult.tracksChanged] (a track was
  /// edited after the render started), [EngineResult.modeMismatch] (the
  /// length does not fit the loop mode), [EngineResult.capacity] or
  /// [EngineResult.notReady] (a track is recording or armed). None of them
  /// changes a track. [undo] on any of its tracks takes the whole Bounce
  /// back, and [redo] repeats it.
  ({EngineResult result, BounceRun? run}) bounce(
    SelectedRender render, {
    required int destination,
    required bool keepSources,
  }) {
    if (_transportReserved || _bounceTracks.isNotEmpty) {
      return (result: EngineResult.notReady, run: null);
    }
    if (destination < 0 || destination >= _engine.snapshot().tracks.length) {
      return (result: EngineResult.invalid, run: null);
    }
    final recipe = render.copyWith(mixFx: false);
    final record = BounceRecord(
      render: recipe,
      destination: destination,
      keepSources: keepSources,
      plan: measureBounce(recipe).plan,
    );
    final begun = _beginRender(
      _renderRequest(recipe, RenderTarget.memory, maxFrames: _loopLimitFrames),
    );
    final job = begun.job;
    if (job == null) return (result: begun.result, run: null);
    var cancelled = false;
    return (
      result: EngineResult.ok,
      run: BounceRun(
        progress: job.progress,
        outcome: _finishBounce(job, record: record, cancelled: () => cancelled),
        cancel: () {
          cancelled = true;
          job.cancel();
          // The result may still wait in the engine for a tail to end.
          if (_bounceSent && identical(_bounceJob, job)) {
            _engine.withdrawBounce(channel: destination);
          }
        },
      ),
    );
  }

  /// The tracks whose next Undo step, or Redo step with [redo], is a Bounce
  /// that cleared its sources.
  Set<int> _groupedBounceTracks(EngineSnapshot s, {required bool redo}) => {
    for (var channel = 0; channel < s.tracks.length; channel++)
      if (_engine.bounceGroup(channel: channel, redo: redo)
          case BounceGroup(:final sources) when sources.isNotEmpty)
        channel,
  };

  /// The newest Bounce in place, for Undo, or with [redo] the one undone
  /// last; `null` when there is none. It is `ready` unless a newer edit on one
  /// of its tracks has to be undone first.
  ({BounceRecord bounce, bool ready})? latestBounce({required bool redo}) {
    for (final bounce in (redo ? _bouncesOut : _bouncesIn).reversed) {
      final group = _engine.bounceGroup(
        channel: bounce.destination,
        redo: redo,
      );
      if (group?.destination == bounce.destination) {
        return (bounce: bounce, ready: group!.whole);
      }
      // A newer edit on one of its tracks ended this Redo.
      if (!redo) return (bounce: bounce, ready: false);
    }
    return null;
  }

  /// Whether a Bounce can be undone or redone now: a saved session does not
  /// keep that.
  bool get holdsBounce =>
      latestBounce(redo: false) != null || latestBounce(redo: true) != null;

  /// Whether [bounce], from [latestBounce], is in place (true) or undone
  /// (false); null once neither Undo nor Redo knows it.
  bool? bounceInPlace(BounceRecord bounce) {
    bool same(BounceRecord other) => identical(bounce, other);
    if (_bouncesIn.any(same)) return true;
    return _bouncesOut.any(same) ? false : null;
  }

  /// Undoes the Bounce that is track [channel]'s next Undo step. Completes
  /// with the engine's answer: [EngineResult.invalid] when there is none,
  /// [EngineResult.tracksChanged] while a newer edit on one of its tracks has
  /// to be undone first.
  Future<EngineResult> undoBounce({required int channel}) =>
      _recoverBounceOf(channel, redo: false);

  /// Redoes the Bounce that is track [channel]'s next Redo step, as
  /// [undoBounce] undoes it.
  Future<EngineResult> redoBounce({required int channel}) =>
      _recoverBounceOf(channel, redo: true);

  Future<EngineResult> _recoverBounceOf(int channel, {required bool redo}) {
    final group = _engine.bounceGroup(channel: channel, redo: redo);
    if (group != null) return _recoverBounce(group, redo: redo);
    // One in place under a newer edit of its own track.
    return Future.syncValue(
      !redo && _bouncesIn.any((bounce) => bounce.destination == channel)
          ? _reportBounceRecovery(EngineResult.tracksChanged, redo: redo)
          : EngineResult.invalid,
    );
  }

  /// Starts a Bounce's Undo or Redo for a press on one of its tracks. What
  /// is known at once is returned; a later refusal is on [recoveryRefusals].
  EngineResult _startBounceRecovery(BounceGroup group, {required bool redo}) {
    unawaited(_recoverBounce(group, redo: redo));
    return group.whole ? EngineResult.ok : EngineResult.tracksChanged;
  }

  // ---- an audio file onto a track (SEG-225) ----

  /// Reads how long the audio file at [path] is, decoding all of it once to
  /// prove that it plays. Without a file the result says why:
  /// [EngineResult.unsupported] (a format an import does not read),
  /// [EngineResult.invalid] (missing or damaged) or [EngineResult.tooLong].
  Future<({EngineResult result, TrackImportFile? file})> probeImport(
    String path,
  ) async {
    final decoder = _decoder;
    if (decoder == null) return (result: EngineResult.unsupported, file: null);
    try {
      final AudioProbe(:info) = await decoder.probe(path, buckets: 0);
      return (
        result: EngineResult.ok,
        file: TrackImportFile(
          path: path,
          sampleRate: info.sourceRate,
          frames: info.sourceFrames,
        ),
      );
    } on EngineException catch (error) {
      return (result: error.result.toRepo, file: null);
    }
  }

  /// Whether the rig as it is now takes a [file] of that length with [timing],
  /// and how long the take would be. Without a [track], for any empty one.
  /// Changes nothing.
  TrackImportCheck checkImport(
    TrackImportLength file,
    TrackImportTiming timing, {
    int? track,
  }) => _checkImport(_engine.snapshot(), file, timing, track: track);

  /// Puts [file] on the empty [track] as its take, stopped, while the other
  /// tracks play on. The left and right sides are its two lanes; the track
  /// keeps its level, its pan and its own effects. With no other loop the file
  /// is the loop, as a first recording would be. [undo] empties the track again
  /// and [redo] brings the take back.
  ///
  /// The track takes edits while the file is read: one that fills it refuses
  /// the import, and so does opening another session.
  ///
  /// [onProgress] hears the share done, 0 to 1, now and then. Once [cancelled]
  /// says so the import stops, unless the file is already with the engine.
  Future<TrackImportOutcome> importIntoTrack(
    TrackImportFile file,
    TrackImportTiming timing, {
    required int track,
    bool Function()? cancelled,
    void Function(double fraction)? onProgress,
  }) => switch (_decoder) {
    null => Future.syncValue(const TrackImportFailed(EngineResult.unsupported)),
    final decoder => _importIntoTrack(
      decoder,
      file,
      timing,
      track: track,
      cancelled: cancelled,
      onProgress: onProgress,
    ),
  };

  // ---- the shared render recipe (#1202): Bounce and Save selected audio ----

  /// The engine's verdict on [render]: its plan (length in frames, seconds
  /// and, with a tempo, beats and bars; the tracks whose plugins render dry,
  /// that are faded, or that are heard through a pending transform), or the
  /// refusal: [EngineResult.noCommonCycle], [EngineResult.capacity] (over
  /// [maxFrames]), [EngineResult.invalid], [EngineResult.notReady] (a source
  /// is recording, or a Session is being applied) or
  /// [EngineResult.unsupported].
  SelectedRenderMeasurement measureRender(
    SelectedRender render, {
    int? maxFrames,
  }) {
    if (_sessionAudioReserved) {
      return (result: EngineResult.notReady, plan: null);
    }
    final measured = _engine.measureRender(
      _renderRequest(render, RenderTarget.memory, maxFrames: maxFrames),
    );
    final plan = measured.plan;
    if (!measured.result.isOk || plan == null) {
      return (result: measured.result.toRepo, plan: null);
    }
    final snapshot = _engine.snapshot();
    return (
      result: EngineResult.ok,
      plan: plan.toRepo(
        sampleRate: snapshot.sampleRate,
        beatsPerBar: snapshot.tsNum,
      ),
    );
  }

  /// [measureRender] for a Bounce of [render]: [EngineResult.capacity] when
  /// the result is longer than a track can be.
  SelectedRenderMeasurement measureBounce(SelectedRender render) =>
      measureRender(render.copyWith(mixFx: false), maxFrames: _loopLimitFrames);

  /// The longest a track can be, in frames; null before a device ran. The
  /// engine's own rule for [EngineConfig.maxLoopFrames]: a minute when it was
  /// left open, and never more than [kMaxLoopSeconds].
  int? get _loopLimitFrames {
    final rate = _engine.snapshot().sampleRate;
    if (rate <= 0) return null;
    final asked = _lastEngineConfig?.maxLoopFrames ?? 0;
    return math.min(asked > 0 ? asked : rate * 60, rate * kMaxLoopSeconds);
  }

  /// The longest a loop can be, in seconds; null before a device ran.
  double? get maxLoopSeconds => switch (_loopLimitFrames) {
    final frames? => frames / _engine.snapshot().sampleRate,
    null => null,
  };

  /// Renders [render] into a stereo float WAV published at [path]. The
  /// returned job reports progress and its outcome; it never leaves a
  /// partial file. Refusals are [measureRender]'s, plus
  /// [EngineResult.alreadyRunning] while a render runs or a finished memory
  /// render's result is still held (its owner has not released it), and
  /// [EngineResult.capacity] when the job does not fit in memory.
  ({EngineResult result, RenderJob? job}) renderToFile(
    SelectedRender render,
    String path,
  ) => _beginRender(_renderRequest(render, RenderTarget.file, path: path));

  /// Renders [render] into the engine's memory, at most [maxFrames] frames
  /// (a Bounce destination's capacity). The finished job keeps its result
  /// until it is released; no other render starts meanwhile.
  ({EngineResult result, RenderJob? job}) renderToMemory(
    SelectedRender render, {
    required int maxFrames,
  }) => _beginRender(
    _renderRequest(render, RenderTarget.memory, maxFrames: maxFrames),
  );

  RenderRequest _renderRequest(
    SelectedRender render,
    RenderTarget target, {
    String? path,
    int? maxFrames,
  }) => RenderRequest(
    sources: render.sources,
    lengthBars: render.lengthBars,
    tails: switch (render.tails) {
      RenderTailRule.wrap => RenderTails.wrap,
      RenderTailRule.cut => RenderTails.cut,
    },
    mixFx: render.mixFx,
    target: target,
    path: path,
    maxFrames: maxFrames,
  );

  ({EngineResult result, RenderJob? job}) _beginRender(RenderRequest request) {
    if (_sessionAudioReserved) {
      return (result: EngineResult.notReady, job: null);
    }
    // A kept memory result (a Bounce waiting for its commit) is never
    // replaced behind its owner's back: the engine would retire it.
    if (_renderJob?.holdsResult ?? false) {
      return (result: EngineResult.alreadyRunning, job: null);
    }
    final admission = _engine.beginRender(request);
    if (!admission.result.isOk) {
      return (result: admission.result.toRepo, job: null);
    }
    final job = RenderJob(
      engine: _engine,
      id: admission.job,
      target: request.target,
      path: request.path,
      pollInterval: _renderPollInterval,
      freezeTimeout: _renderFreezeTimeout,
    );
    _renderJob = job;
    return (result: EngineResult.ok, job: job);
  }

  /// Whether the memory can hold the loops of [rig] once the ones before are
  /// gone (SEG-300). Those of a session from a computer that has more may not
  /// fit: ask before [applySession], which replaces the loops that play. The
  /// Undo and Redo steps do not count, since it leaves out what does not fit.
  /// [freed] bytes more are free by then.
  bool loopsFit(SessionRig rig, {int freed = 0}) {
    if (rig.tracks.isEmpty) return true;
    final room = _engine.sessionRoom(loops: true);
    return room == null ||
        loopBytes(rig.tracks, _importBytesAt(_engine.snapshot().sampleRate)) <=
            room + freed;
  }

  /// What an image takes on a device that runs at [deviceRate]. It is asked of
  /// every image, often more than once, so the rate is read before.
  ImageBytes _importBytesAt(int deviceRate) =>
      (audio, {heard = false}) => _engine.importBytes(
        audio.frames,
        recordedAt: _recordedAt(audio, deviceRate),
        heard: heard,
      );

  /// How [audio] stands in its loop when a device at [deviceRate] would have
  /// recorded it otherwise (SEG-288); null for what it could have recorded as
  /// it is.
  static RecordedRate? _recordedAt(RecordedAudio audio, int deviceRate) {
    final rate = audio.sampleRate;
    if (rate == null ||
        (rate == deviceRate && audio.lengthFrames == audio.frames)) {
      return null;
    }
    return RecordedRate(rate, length: audio.lengthFrames);
  }

  /// Applies a loaded session [rig] to the engine THROUGH this repository —
  /// the ONE session-apply path (F2). Every write lands in the remembered
  /// caches as well as the engine, so a device restart / reconnect replays the
  /// LOADED session by construction, never a pre-load cache.
  ///
  /// **The caller owns writing settings back.** This method updates the engine
  /// and the caches only; it never touches the boot-restore keys. A session
  /// load is therefore not complete until whichever layer owns settings
  /// persistence re-writes them from the enumerations below ([allLaneChains] /
  /// [allTrackChains] / [allOutputChains] / [allMonitors]). Left silent,
  /// that asymmetry shipped twice — a cold boot restored the pre-load rig — so
  /// state it here rather than leaving the caller to discover it.
  ///
  /// Order: clear every track via [clear] (which forgets remembered lane
  /// mutes), await the engine settling to empty, reset every per-track
  /// SETTING that survives a clear by design (length preset, One Shot) plus
  /// the looper mode and crown (B5c) — all pushed from the rig's values or
  /// their defaults before any content is imported — import the stems,
  /// commit the master loop, re-apply mix through the cached setters, then
  /// apply the rig's chains — explicitly resetting every remembered chain of
  /// all FOUR FX stages (input monitor, loop lane, track bus, master insert)
  /// and every chain-enabled flag the rig does not define, so a previous
  /// session's leftovers can never sound (or apply) under the loaded one
  /// (R17). The crowned
  /// primary track is the one exception with an incomplete reset: no native
  /// "un-crown" call exists, so a channel crowned by a live/prior session can
  /// stay crowned on the ENGINE through a load that defines no crown of its
  /// own (the re-apply cache is still correctly reset — see the inline doc
  /// above `_primaryTrack = null`).
  ///
  /// The live trims and pairs stay: a session has none of its own (SEG-204).
  ///
  /// Clears are applied asynchronously on the audio thread;
  /// [clearPollInterval] / [clearPollAttempts] bound how long the settle wait
  /// polls (tests can shrink them). Throws [StateError] when the engine fails
  /// to clear or an import/commit is rejected.
  Future<void> applySession(
    SessionRig rig, {
    Duration clearPollInterval = const Duration(milliseconds: 8),
    int clearPollAttempts = 64,
  }) async {
    if (rig.tracks.isNotEmpty) {
      final snapshot = _engine.snapshot();
      if (!snapshot.isRunning || !snapshot.devicePresent) {
        throw StateError('audio device must be running before session import');
      }
    }
    if (rig.outputChains.keys.any((bus) => bus < 0 || bus >= kMaxOutputBuses)) {
      throw StateError('session output chains cannot be restored');
    }
    final mix = MixSettingsSnapshot.fromRig(rig, consoleInputs: _inputSetup);
    if (!mix.isValid) throw StateError('session mix cannot be restored');
    if (rig.loopBars < 0 ||
        rig.loopBars > 0x7fffffff ~/ 15 ||
        rig.gridBeats < 0 ||
        rig.gridBeats > 0x7fffffff ~/ 15) {
      throw StateError('session grid cannot be restored');
    }
    if (!rig.tempoBpm.isFinite ||
        (rig.tempoSource == TempoSource.none
            ? rig.tempoBpm != 0
            : rig.tempoSource == TempoSource.external ||
                  rig.tempoBpm < 30 ||
                  rig.tempoBpm > 300)) {
      throw StateError('session tempo cannot be restored');
    }
    if (rig.trackPans.entries.any(
          (e) =>
              e.key < 0 ||
              e.key >= 8 ||
              !e.value.isFinite ||
              e.value < -1 ||
              e.value > 1,
        ) ||
        rig.tracks.any(
          (t) =>
              t.channel < 0 ||
              t.channel >= 8 ||
              !t.fadeAmount.isFinite ||
              t.fadeAmount < 0 ||
              t.fadeAmount > 1 ||
              t.lanes.any(
                (l) =>
                    l.lane < 0 ||
                    l.lane >= kMaxLanes ||
                    !l.volume.isFinite ||
                    l.volume < 0 ||
                    l.volume > 2 ||
                    !l.pan.isFinite ||
                    l.pan < -1 ||
                    l.pan > 1 ||
                    !l.balance.isFinite ||
                    l.balance < 0 ||
                    l.balance > 1,
              ),
        ) ||
        rig.monitors.any(
          (m) =>
              m.input < 0 ||
              m.input >= kMaxSources ||
              !m.volume.isFinite ||
              m.volume < 0 ||
              m.volume > 1,
        )) {
      throw StateError('session mix cannot be restored');
    }
    // Audio & tempo (#1179): the recorded pair is both or neither, at a tempo
    // the engine takes, beside a session tempo it retimes to; spans and
    // overrides name real tracks, and no take's lap (#854) is negative.
    // Refused here, before the rig is cleared.
    final recordedSet =
        rig.recordedTempoBpm != 0 || rig.recordedLengthFrames != 0;
    if ((recordedSet &&
            (!rig.recordedTempoBpm.isFinite ||
                rig.recordedTempoBpm < 30 ||
                rig.recordedTempoBpm > 300 ||
                rig.recordedLengthFrames <= 0 ||
                rig.tempoSource == TempoSource.none)) ||
        rig.tracks.any(
          (t) =>
              t.spanFrames < 0 ||
              t.anchorLap < 0 ||
              t.transposeSemitones.abs() > 12,
        ) ||
        rig.trackFollowTempoOverrides.keys.any((c) => c < 0 || c >= 8) ||
        rig.trackPitchModeOverrides.keys.any((c) => c < 0 || c >= 8) ||
        !rig.defaultLoopQuantize.isValid ||
        rig.trackLoopQuantizeOverrides.entries.any(
          (e) => e.key < 0 || e.key >= 8 || !e.value.isValid,
        )) {
      throw StateError('session audio and tempo cannot be restored');
    }
    final restoredMix = _MixIntent(
      pans: rig.trackPans,
      trackLevels: rig.trackLevels,
      solos: const {},
      levels: const {},
      images: const {},
      balances: const {},
      monitorLevels: const {},
      input: mix.inputSetup,
      output: rig.outputSetup.detached(),
      inputs: mix.laneInputs,
      routes: mix.laneOutputs,
      counts: mix.laneCounts,
    );
    final revision = ++_sessionRevision;
    _applyingSessionRevision = revision;
    final tempoSkipped =
        _intendRunning &&
        rig.tempoSource != TempoSource.none &&
        _engine.snapshot().clockSync.state == engine.ClockState.synced;
    try {
      await _applySession(
        rig,
        restoredMix,
        revision: revision,
        clearPollInterval: clearPollInterval,
        clearPollAttempts: clearPollAttempts,
      );
      if (tempoSkipped) _sessionTempoSkipped.add(rig.tempoBpm);
    } finally {
      if (_applyingSessionRevision == revision) {
        _applyingSessionRevision = null;
        // A load that failed before its pairs landed leaves the earlier ones.
        _followPairs(_inputSetup);
        _restoreClock();
        // The settings changed after the last publication, and a clock
        // request refused meanwhile is made again on this one.
        if (!_controller.isClosed) _reproject(forcePublication: true);
      }
    }
  }

  Future<void> _applySession(
    SessionRig rig,
    _MixIntent restoredMix, {
    required int revision,
    required Duration clearPollInterval,
    required int clearPollAttempts,
  }) async {
    _waitingRecord = null;
    // A Bounce already sent lands or is refused first; none starts meanwhile.
    if (_bounceDone != null) await settleBounce();
    _retireEngineLifetime();
    _forgetBounces();
    final generation = _mixGeneration;
    void requireCurrent() {
      if (revision != _sessionRevision ||
          generation != _mixGeneration ||
          _controller.isClosed) {
        throw StateError('session replacement was superseded');
      }
    }

    _length.reset();
    _mix.reset();
    _timing.reset();
    _clickMode.reset();
    _clickVolume.reset();
    _recordStart.reset();
    _oneShot.reset();
    _followTempo.reset();
    _pitchMode.reset();
    _loopQuantize.reset();
    // Own the settings before the first await. Callers may reuse their maps.
    final recordTimingOverrides = Map.of(rig.trackRecordTimingOverrides);
    final overdubDecayOverrides = Map.of(rig.trackOverdubDecayOverrides);
    final oneShotOverrides = Map.of(rig.trackOneShotOverrides);
    final followOverrides = Map.of(rig.trackFollowTempoOverrides);
    final pitchOverrides = Map.of(rig.trackPitchModeOverrides);
    final quantizeOverrides = Map.of(rig.trackLoopQuantizeOverrides);
    final lengthPresetOverrides = Map.of(rig.trackLengthPresetOverrides);
    _requireSessionSetting(
      await settleFxRecipes(
        pollInterval: clearPollInterval,
        attempts: clearPollAttempts,
      ),
    );
    requireCurrent();
    final priorLaneKeys = <(int, int)>{
      ..._laneEffects.keys,
      ..._laneChainEnabled.keys,
    };
    final trackCount = _engine.snapshot().tracks.length;
    for (var channel = 0; channel < trackCount; channel++) {
      // Destructive on purpose: a session load replaces the rig wholesale, so
      // the tracks it wipes must not sit there offering an undo back to the
      // previous session's takes.
      if (!_clearDestructive(channel: channel).isOk) {
        throw StateError('engine refused session clear');
      }
    }
    // No track's effects are heard on its inputs while the session changes
    // (SEG-125); the loaded settings go in once its rig stands. A load that
    // failed before this point left the old rig, and its settings.
    _monitorThrough.clear();
    _fitThrough();
    // The session's per-lane config replaces the remembered one wholesale:
    // purge it all (not just the mutes [clear] forgot) so the restart replay
    // carries only the loaded values, then re-set from the rig below.
    _laneCount.clear();
    _laneInput.clear();
    _laneOutput.clear();
    _laneVolume.clear();
    _trackVolume.clear();
    // The loaded rig may land on the same steady facts as the one it
    // replaces; the shapes are not the same.
    _waveforms.clear();
    _laneMute.clear();
    _stopMuted.clear();
    // Chain-enabled flags + inheritance meta (R15/F2): every remembered lane
    // flag resets to the enabled default — pushed to the engine too (the
    // setter is a direct atomic publish), or a chain the loaded session
    // defines on a previously chain-disabled lane would land silently muted.
    // The rig's own flags are re-applied from its envelopes at the end of
    // this
    // method; the provenance markers drop with the takes they described (and
    // likewise come back from the rig).
    for (final key in _laneChainEnabled.keys.toList()) {
      setLaneChainEnabled(channel: key.$1, lane: key.$2, enabled: true);
    }
    _laneChainMeta.clear();
    // Length presets survive clear; the session replaces their complete
    // default/override choice together with mode before importing content.
    // Same reasoning for One Shot (B4/B5c): `clear` deliberately leaves
    // a_one_shot untouched (it is a per-track SETTING, not content — see
    // `le_engine_set_one_shot`'s doc), so a track this session does not mark
    // One Shot must be explicitly turned off below or a prior session/live
    // flag would bleed into the freshly loaded one.
    _oneShot.adopt(
      _OneShotIntent(const {}, defaultValue: _oneShot.live.defaultValue),
    );
    // Same for the record timing and decay overrides (slice 2b): per-track
    // settings that survive `clear`, reset below and re-armed from the rig.
    _trackOverdubDecay.clear();
    _restartTrackOverdubDecay.clear();
    // The crown dies with the last take: the clear awaited below empties
    // every track, and the engine uncrowns itself on that (its own rule, not
    // a call from here). A crown requested while stopped for a rig that is
    // now being replaced must not land on the new one either.
    _pendingCrown = null;
    if (!await _awaitCleared(clearPollInterval, clearPollAttempts)) {
      throw StateError('engine did not clear before applying the session');
    }
    requireCurrent();
    if (rig.tracks.isNotEmpty) {
      await _releaseLoops(clearPollInterval, clearPollAttempts, requireCurrent);
    }

    _importTracks = null;

    // Countermand the live engine's leftover lane count/routing. `clear`
    // above
    // resets a track's audio/state/mutes but NOT its lane_count or per-lane
    // input/output, and the cache purge only fixes the restart replay — so a
    // track this session leaves empty would still RECORD the prior session's
    // lane count/inputs (the record path reads the cache, but the engine
    // records
    // at its own stale lane_count). Reset every track to the fresh configure
    // defaults (lane_count 1; lane 0 records input 0 to the first output
    // pair,
    // matching le_lane_reset) so the engine agrees with the purged caches;
    // the
    // rig restore below re-grows and re-routes the tracks this session
    // defines.
    // The lane counts go in one edit, and the import waits for it: a track
    // left with more lanes than this session has would be refused for the
    // audio those lack.
    if (_intendRunning) {
      _mixRevision = (_mixRevision + 1) & 0xffffffff;
      if (_mixRevision == 0) _mixRevision = 1;
      _requireSessionSetting(
        _engine
            .setMix(
              EngineMixSettings(
                revision: _mixRevision,
                laneCounts: {
                  for (var channel = 0; channel < trackCount; channel++)
                    channel: 1,
                },
              ),
            )
            .toRepo,
      );
      for (var channel = 0; channel < trackCount; channel++) {
        _engine
          ..setLaneInput(channel: channel, lane: 0, inputChannel: 0)
          ..setLaneOutput(channel: channel, lane: 0, mask: 0x3)
          ..setLaneVolume(1, channel: channel)
          ..setLanePan(pan: 0, channel: channel)
          ..setTrackSolo(channel: channel, solo: false)
          // a_one_shot survives `clear` by design too (see above) — reset
          // every track to off here; the rig loop below re-arms it for any
          // track this session actually marks One Shot.
          ..setOneShot(channel: channel, oneShot: false)
          // The record timing and decay overrides survive `clear` the same
          // way: back to inherit here, re-armed from the rig below.
          ..setTrackOverdubFeedback(channel: channel, feedback: null);
        _requireSessionSetting(
          _engine.setLaneMute(muted: false, channel: channel).toRepo,
        );
      }
    }

    // Musical settings belong to the session, not the connected interface.
    // Restore them before imported audio establishes the new shared clock.
    _requireSessionSetting(setTimeSignature(rig.tsNum, rig.tsDen));
    // Under a MIDI clock the engine refuses the Session's tempo, and would
    // read its takes as recorded at the clock's. Segno's own clock runs until
    // they are in; back on the source, they are retimed to it.
    await _clock.settle();
    requireCurrent();
    final clock = _clock.restart;
    if (_intendRunning &&
        (clock.isExternal || _clockUnconfirmed || _clock.recoveryRequired)) {
      // A request the engine never answered must not refuse the Session: the
      // source is asked for again after it.
      _clock
        ..reset()
        ..adopt(_clock.live, restart: clock);
      _requireSessionSetting(_clock.request(clock.internal, restart: clock));
      _requireSessionSetting(await _clock.settle());
      requireCurrent();
    }
    _tempoBpm = rig.tempoBpm;
    _tempoSource = rig.tempoSource;
    if (_intendRunning) {
      // A retimed rig's takes commit at the tempo they were laid down at
      // (#1179); the session tempo retimes them after the commit.
      _requireSessionSetting(
        _engine
            .restoreTempo(
              bpm: rig.retimed ? rig.recordedTempoBpm : rig.tempoBpm,
              source: rig.tempoSource.toEngine,
            )
            .toRepo,
      );
    }
    _requireSessionSetting(setSyncTempo(on: rig.syncTempo));
    _requireSessionSetting(
      setRecordTimingSettings(
        defaultTiming: rig.recordTiming,
        rememberedDivision: rig.quantizeDiv,
        trackOverrides: recordTimingOverrides,
      ),
    );
    _requireSessionSetting(await settleRecordTimingSettings());
    requireCurrent();
    _requireSessionSetting(setOverdubDecay(rig.overdubDecay));

    _requireSessionSetting(setRecDub(enabled: rig.recDub));
    _requireSessionSetting(
      setRecordStartSettings(
        countInBars: rig.countInBars,
        soundStart: rig.autoRecord,
        editKind: RecordStartEditKind.restore,
      ),
    );
    _requireSessionSetting(await settleRecordStartSettings());
    requireCurrent();
    _requireSessionSetting(setClickMode(rig.clickMode));
    _requireSessionSetting(await settleClickMode());
    requireCurrent();
    _requireSessionSetting(setClickOutput(rig.clickMask));
    _requireSessionSetting(setClickVolume(rig.clickVolume));
    _requireSessionSetting(await settleClickVolume());
    requireCurrent();

    // Audio & tempo (#1179), before the takes so they commit at their rates.
    // A retimed rig follows on every track until its retime has landed: the
    // retime needs a follower, and the session's own vector may have none
    // (a song retimed and then set to keep its recorded speed).
    _requireSessionSetting(
      setPitchModeSettings(
        defaultMode: rig.defaultPitchMode,
        trackOverrides: pitchOverrides,
      ),
    );
    _requireSessionSetting(await settlePitchMode());
    requireCurrent();
    _requireSessionSetting(
      setLoopQuantizeSettings(
        defaultValue: rig.defaultLoopQuantize,
        trackOverrides: quantizeOverrides,
      ),
    );
    _requireSessionSetting(await settleLoopQuantize());
    requireCurrent();
    _requireSessionSetting(
      rig.retimed
          ? setFollowTempoSettings(
              defaultFollow: true,
              trackOverrides: const {},
            )
          : setFollowTempoSettings(
              defaultFollow: rig.defaultFollowTempo,
              trackOverrides: followOverrides,
            ),
    );
    _requireSessionSetting(await settleFollowTempo());
    requireCurrent();

    // Session-level mode + crown (B5c), applied here — before any content is
    // imported below — so the mode lands on an empty rig with nothing to
    // measure or stop (see [LooperModeControl]'s class doc for the content
    // rules a switch over takes would apply). The mode is always
    // pushed (like [setLooperMode]'s own "no unset sentinel" posture —
    // `multi`
    // IS the default), mirroring how the tempo grid's SETTINGS push
    // unconditionally elsewhere in this method. The crown is NOT gated by
    // content (D18) so its ordering here is only for symmetry; it is pushed
    // only when the rig actually defines one — a rig without a crown gets the
    // engine's own: its lowest recorded track, once the import commits.
    _requireSessionSetting(
      _requestLengthSettings(
        defaultBars: _clampPresetBars(rig.defaultLengthPresetBars),
        overrides: {
          for (final entry in lengthPresetOverrides.entries)
            if (entry.key >= 0 && entry.key < (_intendRunning ? trackCount : 8))
              entry.key: _clampPresetBars(entry.value),
        },
        mode: rig.looperMode,
        changeMode: true,
      ),
    );
    _requireSessionSetting(
      await settleLengthSettings(
        pollInterval: clearPollInterval,
        attempts: clearPollAttempts,
      ),
    );
    requireCurrent();
    // The session's own defaults (slice 2b), before the per-track overrides
    // land with the tracks below: a track whose override is null follows
    // these, so restoring the overrides without them would leave that track
    // on whatever the app was last set to.
    // Bounded to `trackCount` — same bound as the per-track settings below:
    // a manifest saved on a build with more physical tracks than this engine
    // must not push an out-of-range channel, nor hold one as a pending crown
    // this engine can never actually apply.
    setRhythmTracks({
      for (final channel in rig.rhythmTracks)
        if (channel >= 0 && channel < 8) channel,
    });
    if (rig.primaryTrack >= 0 && rig.primaryTrack < trackCount) {
      crownPrimary(channel: rig.primaryTrack);
    }

    // The Transpose and Quantize bypasses outlive the takes they play (#1179,
    // SEG-306): the last session's go with them here, and this one's come
    // last, so a load that fails leaves none.
    if (_intendRunning && _engine.snapshot().transposeBypass) {
      _requireSessionSetting(await setTransposeBypass(bypassed: false));
      requireCurrent();
    }
    if (_intendRunning && _engine.snapshot().loopQuantizeBypass) {
      _requireSessionSetting(await setLoopQuantizeBypass(bypassed: false));
      requireCurrent();
    }

    await _importSessionAudio(
      rig,
      revision: revision,
      generation: generation,
      interval: clearPollInterval,
      attempts: clearPollAttempts,
    );
    requireCurrent();
    if (rig.retimed) {
      await _retimeSession(
        rig,
        interval: clearPollInterval,
        attempts: clearPollAttempts,
      );
      requireCurrent();
      _requireSessionSetting(
        setFollowTempoSettings(
          defaultFollow: rig.defaultFollowTempo,
          trackOverrides: followOverrides,
        ),
      );
      _requireSessionSetting(await settleFollowTempo());
      requireCurrent();
    }

    // Speed (#1179) needs material and a settled rig, so it follows the
    // commit and the retime. The clear above left the engine at normal.
    if (rig.tracks.isNotEmpty && rig.speed != SpeedFactor.normal) {
      _requireSessionSetting(await setSpeed(rig.speed));
      requireCurrent();
    }

    // Restore per-lane routing / mix through the cached setters so the caches
    // stay truthful (and a restart replays them). Lane count first — so an
    // added lane is activated — then per-lane input / output / volume / mute.
    // The takes' sources, taken in once the session's images are (below).
    // Labels only: one out of range is dropped rather than refusing the
    // session.
    final sources = <(int, int), int>{};
    for (final track in rig.tracks) {
      // Activate up to the highest imported lane index — not the lane *count*
      // —
      // so a non-contiguous set (a middle lane dropped on capture/decode)
      // does
      // not deactivate the top lane the imports just filled.
      final laneCount =
          track.lanes.map((l) => l.lane).reduce((a, b) => a > b ? a : b) + 1;
      restoredMix.counts.putIfAbsent(track.channel, () => laneCount);
      for (final lane in track.lanes) {
        // The lane's recorded image (slice 3): the balance gain before the
        // level push composes with it, the image before the track pan
        // below lands on top of it.
        restoredMix.balances[(track.channel, lane.lane)] = lane.balance;
        restoredMix.images[(track.channel, lane.lane)] = lane.pan;
        if (lane.recordedInput >= 0 && lane.recordedInput < kMaxSources) {
          sources[(track.channel, lane.lane)] = lane.recordedInput;
        }
        restoredMix.levels[(track.channel, lane.lane)] = lane.volume;
        _requireSessionSetting(
          setLaneMute(
            muted: lane.muted,
            channel: track.channel,
            lane: lane.lane,
          ),
        );
      }
    }

    _requireSessionSetting(
      setOneShotSnapshot(
        defaultOneShot: rig.defaultOneShot,
        trackOverrides: oneShotOverrides,
      ),
    );
    _requireSessionSetting(await settleOneShot());
    requireCurrent();

    // Settings have one content-independent owner. Empty tracks and custom
    // values equal to defaults restore through the same maps as recorded
    // ones.
    // Before device startup there is no native track array yet, but the eight
    // product tracks still own settings that must be replayed on first start.
    final settingsTrackCount = _intendRunning ? trackCount : 8;
    for (var channel = 0; channel < settingsTrackCount; channel++) {
      _requireSessionSetting(
        setTrackOverdubDecay(
          channel: channel,
          percent: overdubDecayOverrides[channel],
        ),
      );
    }

    // The loaded rig's chains land held (#1515): weighed one at a time
    // against the session they replace, a heavy chain of the old one could
    // switch a light one of the new one off. The holds are worked out for
    // the whole loaded rig once it is in (_admitRig below).
    _fxHeld.clear();
    _fxHoldUnpushed.clear();
    _fxHoldNotice = const [];
    // What this session uses is named even where the last one's was dismissed.
    _missingDismissed = _noPorts;
    _fxRestoring = true;
    try {
      _followPairs(restoredMix.input);
      // A loaded target receives exactly one final recipe. Clearing it first
      // would queue a second revision for the same target before the first one
      // reaches the callback, so the native owner would refuse the restore.
      for (final key in <(int, int)>{
        ...priorLaneKeys,
        ..._laneEffects.keys,
        ..._laneChainEnabled.keys,
        ...rig.laneChains.keys,
      }) {
        if (key.$1 < 0 || key.$1 >= settingsTrackCount) {
          _laneEffects.remove(key);
          _laneChainEnabled.remove(key);
          _laneChainMeta.remove(key);
          continue;
        }
        final chain = rig.laneChains[key];
        _requireSessionSetting(
          setLaneEffects(
            channel: key.$1,
            lane: key.$2,
            effects: chain?.entries ?? const [],
            chainEnabled: chain?.chainEnabled ?? true,
            allowUnavailable: true,
          ),
        );
        setLaneChainMeta(
          channel: key.$1,
          lane: key.$2,
          inheritedFrom: chain?.meta?.inheritedFrom ?? const [],
        );
        restoreLanePrinted(
          channel: key.$1,
          lane: key.$2,
          printed: chain?.meta?.printed,
        );
      }
      for (final channel in <int>{
        ..._trackEffects.keys,
        ..._trackChainEnabled.keys,
        ...rig.trackChains.keys,
      }) {
        if (channel < 0 || channel >= settingsTrackCount) {
          _trackEffects.remove(channel);
          _trackChainEnabled.remove(channel);
          continue;
        }
        final chain = rig.trackChains[channel];
        _requireSessionSetting(
          setTrackEffects(
            channel: channel,
            effects: chain?.entries ?? const [],
            chainEnabled: chain?.chainEnabled ?? true,
            allowUnavailable: true,
          ),
        );
      }
      for (final bus in <int>{
        ..._outputEffects.keys,
        ..._outputChainEnabled.keys,
        ...rig.outputChains.keys,
      }) {
        final chain = rig.outputChains[bus] ?? const FxChainEnvelope();
        _requireSessionSetting(
          setOutputEffects(
            bus: bus,
            effects: chain.entries,
            chainEnabled: chain.chainEnabled,
            allowUnavailable: true,
          ),
        );
      }
      _requireSessionSetting(
        setAllTracksEffects(
          effects: rig.allTracksChain.entries,
          chainEnabled: rig.allTracksChain.chainEnabled,
          allowUnavailable: true,
        ),
      );
      // Monitors: fully reset every remembered monitor the rig does not define
      // —
      // not just its chain but its enable / routing / mix too, or an input
      // enabled under session A would keep monitoring under session B (the F2
      // leftover class). Reset to the disabled defaults, then apply the rig's.
      final monitors = rig.monitorsFor(restoredMix.input);
      final definedMonitors = {for (final m in monitors) m.input};
      // Snapshot the configured inputs before the reset loop mutates the maps.
      // Resetting a monitor already at the disabled default is a no-op, so the
      // default-omitting `allMonitors()` covers every input that needs
      // clearing.
      final rememberedMonitors = allMonitors().keys.toList();
      for (final input in rememberedMonitors) {
        if (definedMonitors.contains(input)) continue;
        setMonitorInputMode(input: input, mode: MonitorMode.off);
        setMonitorOutput(input: input, mask: _defaultMonitorOutputMask);
        restoredMix.monitorLevels[input] = 1;
        _requireSessionSetting(setMonitorMute(input: input, muted: false));
        _requireSessionSetting(
          setMonitorEffects(
            input: input,
            effects: const [],
            chainEnabled: true,
          ),
        );
      }
      for (final monitor in monitors) {
        // Silence before enabling; unmute only after the destination is ready.
        if (monitor.muted) {
          _requireSessionSetting(
            setMonitorMute(input: monitor.input, muted: true),
          );
        }
        setMonitorInputMode(input: monitor.input, mode: monitor.mode);
        setMonitorOutput(input: monitor.input, mask: monitor.outputMask);
        if (!monitor.muted) {
          _requireSessionSetting(
            setMonitorMute(input: monitor.input, muted: false),
          );
        }
        restoredMix.monitorLevels[monitor.input] = monitor.volume;
        _requireSessionSetting(
          setMonitorEffects(
            input: monitor.input,
            effects: monitor.effects,
            chainEnabled: monitor.chainEnabled,
            allowUnavailable: true,
          ),
        );
      }
      _pushOwedChains();
    } finally {
      _fxRestoring = false;
      _admitRig(before: const {}, release: true);
    }
    // The input setup: trims to the engine, pans and balances onto
    // the monitors. After the monitors above, so their gains compose with
    // the pairs' balance; before the tracks' lanes are seeded by a later
    // record, which reads it.
    _requireSessionSetting(_requestMix(restoredMix, replay: true));
    _laneSource
      ..clear()
      ..addAll(sources);
    _requireSessionSetting(
      await settleMixSettings(
        pollInterval: clearPollInterval,
        attempts: clearPollAttempts,
      ),
    );
    requireCurrent();
    _requireSessionSetting(
      await settleFxRecipes(
        pollInterval: clearPollInterval,
        attempts: clearPollAttempts,
      ),
    );
    requireCurrent();
    if (rig.tracks.isNotEmpty && rig.transposeBypass) {
      _requireSessionSetting(await setTransposeBypass(bypassed: true));
      requireCurrent();
    }
    if (rig.tracks.isNotEmpty && rig.loopQuantizeBypass) {
      _requireSessionSetting(await setLoopQuantizeBypass(bypassed: true));
      requireCurrent();
    }

    _monitorThrough.addAll(rig.trackMonitorThrough);
    _reproject();

    // Last, after every import/commit that could throw: [rigReplaced]'s
    // contract is "a NEW rig is on the engine", not "a load was attempted".
    if (!_rigReplaced.isClosed) _rigReplaced.add(null);
  }

  Future<void> _importSessionAudio(
    SessionRig rig, {
    required int revision,
    required int generation,
    required Duration interval,
    required int attempts,
  }) async {
    if (rig.tracks.isEmpty) return;
    bool current() =>
        revision == _sessionRevision &&
        generation == _mixGeneration &&
        !_controller.isClosed;
    void requireCurrent() {
      if (!current()) throw StateError('session import was superseded');
    }

    requireCurrent();
    _importTracks = state.tracks;
    final deviceRate = _engine.snapshot().sampleRate;
    final room = _engine.sessionRoom();
    final tracks = room == null
        ? rig.tracks
        : fitSteps(rig.tracks, room: room, bytesOf: _importBytesAt(deviceRate));
    try {
      for (final track in tracks) {
        requireCurrent();
        // Stage every layer of every lane, then finalize to rebuild the shared
        // undo/redo stacks.
        for (final lane in track.lanes) {
          for (final (ordinal, layer) in lane.layers.indexed) {
            for (final (audio, heard) in [
              (layer, false),
              // The image's heard image (#1713) goes in right behind it.
              if (lane.heardAt(ordinal) case final heard?) (heard, true),
            ]) {
              await _importRecording(
                audio,
                recordedAt: _recordedAt(audio, deviceRate),
                heard: heard,
                channel: track.channel,
                lane: lane.lane,
                ordinal: ordinal,
                interval: interval,
                requireCurrent: requireCurrent,
              );
            }
          }
        }
        // The history is track-wide (shared across lanes) — take lane 0's,
        // with its images' lengths, which a length edit makes differ (#1168).
        final primary = track.lanes.first;
        final finalized = _engine.finalizeHistory(
          track.channel,
          primary.history.toEngine,
          imageLengths: [
            for (final layer in primary.layers) layer.lengthFrames,
          ],
        );
        if (!finalized.isOk) {
          throw StateError(
            'failed to finalize track ${track.channel}: ${finalized.name}',
          );
        }
        // A take laid down against another master than the recorded one
        // (#1179) commits over that span, at its own ratio.
        if (rig.retimed && track.spanFrames > 0) {
          final spanned = _engine.importSpan(track.channel, track.spanFrames);
          if (!spanned.isOk) {
            throw StateError(
              'failed to restore track ${track.channel} span: ${spanned.name}',
            );
          }
        }
        // The lap the take was played on (#854); the import cleared it.
        if (track.anchorLap > 0) {
          final anchored = _engine.importAnchor(track.channel, track.anchorLap);
          if (!anchored.isOk) {
            throw StateError(
              'failed to restore track ${track.channel} anchor: '
              '${anchored.name}',
            );
          }
        }
      }
      // Finalization queues a material reset. Its callback must publish the
      // new Fade generation before an image can target that imported material.
      var finalized = false;
      for (var attempt = 0; attempt < attempts; attempt++) {
        requireCurrent();
        if (_engine.commandsSettled) {
          finalized = true;
          break;
        }
        await Future<void>.delayed(interval);
      }
      if (!finalized) throw StateError('session material reset did not settle');
      requireCurrent();
      final imported = _engine.snapshot();
      for (final track in tracks) {
        requireCurrent();
        if (track.channel >= imported.tracks.length) {
          throw StateError('session Fade track is unavailable');
        }
        final identity = imported.tracks[track.channel].fade;
        final result = await installFade(
          channel: track.channel,
          image: FadeImage(
            amount: track.fadeAmount,
            target: track.fadeAmount,
            lifetime: identity.lifetime,
            generation: identity.generation,
          ),
        );
        requireCurrent();
        if (!result.isOk) {
          throw StateError('failed to install Session Fade: ${result.name}');
        }
      }
      // Direction is installed on the imported material before the stopped
      // commit, which parks the origin: Play starts at the lap start.
      for (final track in tracks) {
        if (!track.reversed) continue;
        requireCurrent();
        final result = await installReverse(
          channel: track.channel,
          reversed: true,
        );
        requireCurrent();
        if (!result.isOk) {
          throw StateError('failed to install Session Reverse: ${result.name}');
        }
      }
      // So is the pitch (#1179): the track is dry until its render lands.
      for (final track in tracks) {
        if (track.transposeSemitones == 0) continue;
        requireCurrent();
        final result = await installTranspose(
          channel: track.channel,
          semitones: track.transposeSemitones,
        );
        requireCurrent();
        if (!result.isOk) {
          throw StateError(
            'failed to install Session Transpose: ${result.name}',
          );
        }
      }
      // An empty session establishes no master: the engine stays free to define
      // a fresh loop length.
      // A retimed rig commits on its recorded master (#1179).
      // Free and Song have no shared loop (SEG-108): their takes commit on
      // their own clocks, with no base and no grid.
      final ownClocks = rig.ownClocks;
      final base = ownClocks
          ? 0
          : rig.retimed
          ? rig.recordedLengthFrames
          : rig.baseLengthFrames;
      if (ownClocks || base > 0) {
        final committed = _engine.commitSession(
          base,
          loopBeats: ownClocks ? 0 : rig.gridBeats,
        );
        // The engine refuses a rig that breaks its mode's lengths; the
        // session is refused as it is (SEG-200, D3). A saved quarter track,
        // which no mode allows, is refused earlier, when it is read.
        if (committed == engine.EngineResult.modeMismatch) {
          throw LooperModeMismatch(committed.name);
        }
        if (!committed.isOk) {
          throw StateError('failed to commit the session: ${committed.name}');
        }
      }

      for (var attempt = 0; attempt < attempts; attempt++) {
        requireCurrent();
        if (_engine.commandsSettled) {
          final snapshot = _engine.snapshot();
          final committed =
              snapshot.masterLengthFrames == base &&
              tracks.every((track) {
                if (track.channel >= snapshot.tracks.length) return false;
                final actual = snapshot.tracks[track.channel];
                final primary = track.lanes.first;
                return actual.state == engine.TrackState.stopped &&
                    actual.reversed == track.reversed &&
                    actual.transpose.stored == track.transposeSemitones &&
                    actual.lengthFrames == primary.live.lengthFrames &&
                    // A step can have gone since, for what asked for memory.
                    actual.undoDepth <= primary.undoCount &&
                    actual.redoDepth <= primary.redoCount;
              });
          if (!committed) throw StateError('session import commit was refused');
          _importTracks = null;
          // The rig was admitted before its takes came in: those playing
          // their image charge nothing, so what that held comes back (#1713).
          _admitRig(release: true);
          _reproject();
          return;
        }
        await Future<void>.delayed(interval);
      }
      throw StateError('session import commit did not settle');
    } catch (_) {
      if (current()) {
        var admitted = true;
        for (final track in tracks) {
          if (!_clearDestructive(channel: track.channel).isOk) admitted = false;
        }
        final cleared = admitted && await _awaitCleared(interval, attempts);
        if (current()) {
          if (cleared) {
            _importTracks = null;
            _reproject();
          } else {
            // A queued commit must not apply after failure. Keep staged audio
            // private even if the native stop retains its final raw snapshot.
            stopEngine();
          }
        }
      }
      rethrow;
    }
  }

  /// Gives the engine one image of a session, block by block, so that none of
  /// its audio is ever whole in the app's memory (SEG-288).
  ///
  /// The engine can refuse to begin one for a buffer or two: a clear is not
  /// acknowledged yet, or a heard image is still on its way. So that is tried
  /// again, a few times only: an image it does not take at all fails the load.
  Future<void> _importRecording(
    RecordedAudio audio, {
    required RecordedRate? recordedAt,
    required bool heard,
    required int channel,
    required int lane,
    required int ordinal,
    required Duration interval,
    required void Function() requireCurrent,
  }) async {
    void check(engine.EngineResult result) {
      if (result.isOk) return;
      throw StateError(
        'failed to import track $channel lane $lane '
        '${heard ? 'heard ' : ''}layer $ordinal: ${result.name}',
      );
    }

    engine.EngineResult begin() => _engine.beginLayer(
      channel,
      lane,
      ordinal,
      frames: audio.frames,
      recordedAt: recordedAt,
      heard: heard,
    );

    var begun = begin();
    for (
      var attempt = 0;
      !begun.isOk && attempt < _maxImportAckRetries;
      attempt++
    ) {
      await Future<void>.delayed(interval);
      requireCurrent();
      begun = begin();
    }
    check(begun);
    await for (final block in audio.blocks()) {
      requireCurrent();
      check(_engine.writeLayer(channel, lane, ordinal, block, heard: heard));
    }
    requireCurrent();
  }

  /// Gives back the memory of the loops just cleared, so that the session
  /// before and the one being opened are never in memory together (SEG-288).
  /// The audio thread is done with them within a buffer or two; what it still
  /// holds after [attempts] stays until the engine needs it.
  Future<void> _releaseLoops(
    Duration interval,
    int attempts,
    void Function() requireCurrent,
  ) async {
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (_engine.releaseLoops() != engine.EngineResult.notReady) return;
      await Future<void>.delayed(interval);
      requireCurrent();
    }
  }

  /// Moves a retimed rig, committed on its recorded master, to the session
  /// tempo (#1179): the engine retimes from the recorded pair, so the clock
  /// lands exactly on the saved master and every take at the ratio it had. The
  /// engine counts the length of the loop at its own rate, a few frames from
  /// the saved one where that was another (SEG-288). A retime it refuses, or
  /// that comes to another loop than the saved one, fails the recall.
  Future<void> _retimeSession(
    SessionRig rig, {
    required Duration interval,
    required int attempts,
  }) async {
    if (rig.tempoBpm != rig.recordedTempoBpm) {
      _requireSessionSetting(_engine.setTempo(rig.tempoBpm).toRepo);
    }
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (_engine.commandsSettled) {
        final now = _engine.snapshot();
        final off = (now.masterLengthFrames - rig.baseLengthFrames).abs();
        if ((now.tempoBpm - rig.tempoBpm).abs() >= 0.05 ||
            off * 1000 > now.sampleRate) {
          throw StateError('session retime was refused');
        }
        _reproject();
        return;
      }
      await Future<void>.delayed(interval);
    }
    throw StateError('session retime did not settle');
  }

  static bool _audioCleared(EngineSnapshot snapshot) =>
      snapshot.masterLengthFrames == 0 &&
      snapshot.tracks.every(
        (track) =>
            track.state == engine.TrackState.empty &&
            track.lengthFrames == 0 &&
            track.undoDepth == 0 &&
            track.redoDepth == 0 &&
            track.lanes.every((lane) => lane.lengthFrames == 0),
      );

  /// The default monitor output routing (the first stereo pair) an undefined
  /// monitor resets to on a session apply — matches [monitorOutput]'s default.
  static const int _defaultMonitorOutputMask = kDefaultMonitorOutputMask;

  /// The ceiling on how many times a session-import retries the posted-clear
  /// ack race (a few audio buffers). Bounds a genuinely-bad stem's failure so a
  /// load can't stall for seconds per track.
  static const int _maxImportAckRetries = 8;

  /// Polls until every track reports empty and the master is reset, returning
  /// whether the engine settled within [attempts].
  Future<bool> _awaitCleared(Duration interval, int attempts) async {
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (_intendRunning && !_engine.commandsSettled) {
        await Future<void>.delayed(interval);
        continue;
      }
      final snapshot = _engine.snapshot();
      if (_audioCleared(snapshot)) return true;
      await Future<void>.delayed(interval);
    }
    return false;
  }

  /// Every remembered Loop-stage chain as the persisted [FxChainEnvelope],
  /// keyed by `(channel, lane)` — what a session save captures (the live rig
  /// is the truth being saved).
  ///
  /// The key set is the UNION of the chain, chain-flag and provenance maps, not
  /// just the chain map: a lane whose chain is empty but whose flag is
  /// disabled (or that carries an inheritance marker) has state worth saving.
  /// A lane at every default appears in none of the three, so it is omitted —
  /// and an omitted lane is RESET on the next apply, never inherited (F2).
  Map<(int, int), FxChainEnvelope> allLaneChains() {
    final keys = <(int, int)>{
      ..._laneEffects.keys,
      ..._laneChainEnabled.keys,
      ..._laneChainMeta.keys,
      for (final key in {..._lanePrinted.keys, ..._laneHeard})
        if (lanePrintedWhenEdited(key.$1, key.$2) != null) key,
    };
    return {
      for (final key in keys)
        key: FxChainEnvelope(
          chainEnabled: laneChainEnabled(key.$1, key.$2),
          // Null — not an empty marker — when the chain was never inherited
          // and is the one its take was recorded through, matching
          // [FxChainEnvelope.meta]'s contract and `decodeFxChain`'s own
          // normalization, so an envelope read back here equals the one a
          // decode produces.
          meta: _metaOrNull(
            FxChainMeta(
              inheritedFrom: laneChainInheritedFrom(key.$1, key.$2),
              printed: lanePrintedWhenEdited(key.$1, key.$2),
            ),
          ),
          entries: laneEffects(key.$1, key.$2),
        ),
    };
  }

  static FxChainMeta? _metaOrNull(FxChainMeta meta) =>
      meta.isEmpty ? null : meta;

  /// Every remembered Track-stage (stereo bus) chain as the persisted
  /// envelope, keyed by track channel — the bus twin of [allLaneChains] (bus
  /// chains carry no inheritance provenance, so their envelopes have no meta).
  Map<int, FxChainEnvelope> allTrackChains() {
    final channels = <int>{..._trackEffects.keys, ..._trackChainEnabled.keys};
    return {
      for (final channel in channels)
        channel: FxChainEnvelope(
          chainEnabled: trackChainEnabled(channel),
          entries: trackEffects(channel),
        ),
    };
  }

  /// The destination chain as a persisted envelope, empty and enabled
  /// when the destination has never been configured.
  FxChainEnvelope outputChainEnvelope(int bus) => FxChainEnvelope(
    chainEnabled: outputChainEnabled(bus),
    entries: outputEffects(bus),
  );

  /// Every configured output destination, including an empty disabled chain.
  Map<int, FxChainEnvelope> allOutputChains() => {
    for (final bus in {..._outputEffects.keys, ..._outputChainEnabled.keys})
      bus: outputChainEnvelope(bus),
  };

  /// Every **configured** live monitor, keyed by input — the union of all
  /// remembered monitor state (enable / routing / mix / effects), not just
  /// inputs that carry an FX chain. A monitor equal to the disabled default is
  /// omitted, so an absent input reads back as the disabled default on load.
  ///
  /// The single monitor-enumeration source of truth: a session save captures
  /// this (so a dry-but-enabled monitor round-trips), the MonitorCubit
  /// re-projects from it after a session load, and [applySession]'s reset walks
  /// its keys.
  Map<int, InputMonitor> allMonitors() {
    final inputs = <int>{
      ..._monitorInputMode.keys,
      ..._monitorOutput.keys,
      ..._monitorVolume.keys,
      ..._monitorMute.keys,
      ..._monitorEffects.keys,
      ..._monitorChainEnabled.keys,
    };
    final result = <int, InputMonitor>{};
    for (final input in inputs) {
      final monitor = InputMonitor(
        input: input,
        mode: monitorMode(input),
        outputMask: monitorOutput(input),
        volume: monitorVolume(input),
        pan: _inputSetup.effectivePanOf(input),
        muted: monitorMuted(input),
        effects: monitorEffects(input),
        chainEnabled: monitorChainEnabled(input),
      );
      // Skip inputs equal to the disabled default (no state worth persisting).
      if (monitor != InputMonitor(input: input)) result[input] = monitor;
    }
    return result;
  }

  /// What hardware [input]'s live monitor is asked to do (remembered intent).
  MonitorMode monitorMode(int input) =>
      _monitorInputMode[input] ?? MonitorMode.off;

  /// Whether hardware [input] is monitoring **right now** — intent resolved
  /// against the record arm. This is the boolean the engine is given.
  ///
  /// [MonitorMode.auto] is a **fan-in**, not a 1:1: there is no "the input's
  /// track". A lane records one [Lane.inputChannel], and one input can feed
  /// lanes on several tracks, so the rule is *any* of them being armed.
  bool monitorResolved(int input) => switch (monitorMode(input)) {
    MonitorMode.off => false,
    MonitorMode.on => true,
    MonitorMode.auto => _autoArms(input),
  };

  /// Whether any lane fed by [input] sits on a track that is armed or
  /// capturing. `pending` is the waiting quantized arm; `isCapturing` is
  /// recording or overdubbing.
  ///
  /// Walks the PROJECTED lanes rather than [_laneInput]. Two reasons: the
  /// projection has already applied the `?? lane` default, so a lane that was
  /// never explicitly routed still counts (over half of them, in a default
  /// rig); and arm state and routing then come off the same object instead of
  /// being joined across an intent map and a snapshot that could disagree.
  ///
  /// No projection yet means nothing can be armed, so `auto` reads closed —
  /// which is also the right answer while the engine is stopped.
  bool _autoArms(int input) => _last?.autoMonitorArms(input) ?? false;

  /// Immediate record/arm fence, including accepted requests not yet published.
  bool recordingInputsLocked(int channel) {
    if (_pendingImages.containsKey(channel)) return true;
    final tracks = _engine.snapshot().tracks;
    if (channel < 0 || channel >= 8) return true;
    if (channel >= tracks.length) return false;
    final track = tracks[channel];
    return track.pending ||
        track.state == engine.TrackState.recording ||
        track.state == engine.TrackState.overdubbing;
  }

  /// Whether a new route or live control may name [source] (#1197, D3): a
  /// channel of the open device that the loopback does not exclude, or an
  /// instrument slot that holds an instrument. An empty or removed
  /// instrument's slot is refused, and so is a jack the device lacks.
  ///
  /// The one admission predicate for sources. A route the rig already holds
  /// is not re-checked: a session moved to a smaller interface keeps its
  /// stray physical routes, and a removed instrument keeps the routes that
  /// label its material, because the mix path takes any source below
  /// [kMaxSources] and the structural bounds ([MixSettingsSnapshot.isValid],
  /// [InputSetup.isValid]) stop there.
  bool isSource(int source) => _routable(source, _engine.snapshot());

  bool _routable(int source, EngineSnapshot device) {
    if (source >= 0 && source < kMaxChannels) {
      return source < device.inputChannels &&
          (device.excludedInputMask & (1 << source)) == 0;
    }
    return _instrumentSources.any(
      (s) => s.source == source && s.kind == LiveSourceKind.instrument,
    );
  }

  /// The instrument slots that hold an instrument, then the removed
  /// instruments whose labels are kept, as [setInstrumentSources] last gave
  /// them.
  List<LiveSource> _instrumentSources = const [];

  /// Which instrument slots hold an instrument, and which hold a removed
  /// instrument's label (#1197). The instruments' owner reports every change
  /// of its definitions here, so [isSource] and [LooperState.liveSources]
  /// follow them. Refused with [EngineResult.invalid] when an entry is a
  /// device channel, is outside the instrument slots, or repeats a slot.
  /// [areInstrumentSources] is the same check, for a caller that must know
  /// before it changes anything else.
  EngineResult setInstrumentSources(List<LiveSource> sources) {
    if (!areInstrumentSources(sources)) return EngineResult.invalid;
    int order(LiveSource a, LiveSource b) => a.kind == b.kind
        ? a.source.compareTo(b.source)
        : a.kind.index.compareTo(b.kind.index);
    final next = List<LiveSource>.unmodifiable(
      List<LiveSource>.of(sources)..sort(order),
    );
    if (_sameSources(next, _instrumentSources)) return EngineResult.ok;
    _instrumentSources = next;
    _reproject();
    return EngineResult.ok;
  }

  static bool _sameSources(List<LiveSource> a, List<LiveSource> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// The sources the last projection published. A projection whose sources
  /// have not changed reuses this list, so a view that selects
  /// [LooperState.liveSources] sees the same object and does not rebuild on
  /// every poll while a take grows.
  List<LiveSource> _publishedSources = const [];

  List<LiveSource> _liveSources(EngineSnapshot s) {
    final next = [
      for (var c = 0; c < s.inputChannels && c < kMaxChannels; c++)
        if ((s.excludedInputMask & (1 << c)) == 0) LiveSource.device(c),
      ..._instrumentSources,
    ];
    if (_sameSources(next, _publishedSources)) return _publishedSources;
    return _publishedSources = List.unmodifiable(next);
  }

  /// Whether a track fed by [source] is waiting to launch or capturing, so
  /// the source cannot be retired or re-paired under it.
  bool sourceCapturing(int source) => _inputPairLocked(source);

  /// Whether a lane holds a take recorded from [source]
  /// ([Lane.recordedInput]), whatever the lane is routed to now.
  bool holdsMaterialFrom(int source) => _materialTracks(source).isNotEmpty;

  /// Whether anything still names instrument slot [source]: a lane route, a
  /// take recorded from it, a level or pan the mix keeps for it, or a live
  /// monitor ([hasMonitor]). A removed instrument's slot stays reserved
  /// while this holds, so a later instrument never inherits what named the
  /// old one.
  bool sourceNamed(int source) {
    final mix = mixSettingsSnapshot;
    return mix.laneInputs.values.contains(source) ||
        mix.monitorLevels.containsKey(source) ||
        mix.inputSetup.pan.containsKey(source) ||
        hasMonitor(source) ||
        holdsMaterialFrom(source);
  }

  /// Whether the mix has nothing left to retire for instrument [source]
  /// ([prepareRetireSource] would change nothing). False while it cannot be
  /// retired (a track it feeds captures).
  bool sourceMixRetired(int source) {
    final mix = mixSettingsSnapshot;
    return prepareRetireSource(mix, source: source) == mix;
  }

  /// The tracks with a lane holding a take recorded from [source].
  Set<int> _materialTracks(int source) => {
    for (final track in state.tracks)
      if (track.lanes.any(
        (lane) => lane.recordedInput == source && lane.hasContent,
      ))
        track.channel,
  };

  /// [snapshot] with instrument [source] retired (#1197, D7): its live level
  /// and pan are forgotten, and every lane route to it is cleared, except,
  /// with [keepMaterialRoutes], the routes on a track holding a take recorded
  /// from it ([holdsMaterialFrom]), which keep labelling that track.
  ///
  /// Null (refused) for a source outside the instrument slots, and while a
  /// track fed by it is waiting to launch or capturing.
  MixSettingsSnapshot? prepareRetireSource(
    MixSettingsSnapshot snapshot, {
    required int source,
    bool keepMaterialRoutes = true,
  }) {
    if (!snapshot.isValid ||
        source < kInstrumentSourceBase ||
        source >= kMaxSources ||
        sourceCapturing(source)) {
      return null;
    }
    final kept = keepMaterialRoutes ? _materialTracks(source) : const <int>{};
    final inputs = Map<(int, int), int>.of(snapshot.laneInputs);
    for (var channel = 0; channel < 8; channel++) {
      if (kept.contains(channel)) continue;
      for (var lane = 0; lane < kMaxLanes; lane++) {
        if ((inputs[(channel, lane)] ?? lane) == source) {
          inputs[(channel, lane)] = -1;
        }
      }
    }
    return snapshot.copyWith(
      laneInputs: inputs,
      monitorLevels: Map.of(snapshot.monitorLevels)..remove(source),
      inputSetup: snapshot.inputSetup.withPan(source, 0),
    );
  }

  /// Forgets instrument [source]'s live monitor (#1197, D7): the engine is
  /// set to Hear live Off to the default outputs, unmuted, with no effects,
  /// and then the source has no monitor here at all ([hasMonitor] is
  /// false), so nothing a later instrument in the slot reads or saves comes
  /// from the removed one. One announce on [monitorChanges] follows. When
  /// the engine refuses a step, the monitor is kept (it is what the engine
  /// still plays) and the refusal returned. The level and pan are the mix's
  /// ([prepareRetireSource]). Refused with [EngineResult.invalid] outside
  /// the instrument slots.
  EngineResult retireSourceMonitor(int source) {
    if (source < kInstrumentSourceBase || source >= kMaxSources) {
      return EngineResult.invalid;
    }
    final results = [
      setMonitorInputMode(input: source, mode: MonitorMode.off),
      setMonitorOutput(input: source, mask: _defaultMonitorOutputMask),
      setMonitorMute(input: source, muted: false),
      if (_monitorEffects.containsKey(source) ||
          _monitorChainEnabled.containsKey(source))
        setMonitorEffects(input: source, effects: const [], chainEnabled: true),
    ];
    final refused = results.where((r) => !r.isOk).firstOrNull;
    if (refused != null) return refused;
    _monitorInputMode.remove(source);
    _monitorResolvedPushed.remove(source);
    _monitorOutput.remove(source);
    _monitorMute.remove(source);
    _monitorEffects.remove(source);
    _monitorChainEnabled.remove(source);
    _monitorChanged(source);
    return EngineResult.ok;
  }

  /// Opens instrument source [source]'s live monitor in the engine alone,
  /// to outputs 1-2 and unmuted, for the audition of an instrument that is
  /// not saved, or with [open] false puts the engine back to what this
  /// repository holds for it. Nothing is remembered, announced on
  /// [monitorChanges] or re-applied on a restart, so no monitor owner sees
  /// or saves it. [EngineResult.notRunning] while the engine is stopped.
  EngineResult setAuditionMonitor(int source, {required bool open}) {
    if (source < kInstrumentSourceBase || source >= kMaxSources) {
      return EngineResult.invalid;
    }
    if (!_intendRunning) return EngineResult.notRunning;
    final results = [
      _engine.setMonitorInputMute(
        input: source,
        muted: !open && monitorMuted(source),
      ),
      _engine.setMonitorInputOutput(
        input: source,
        mask: open ? 0x3 : monitorOutput(source),
      ),
      _engine.setMonitorInputEnabled(
        input: source,
        enabled: open || monitorResolved(source),
      ),
    ];
    return results.where((r) => !r.isOk).firstOrNull?.toRepo ?? EngineResult.ok;
  }

  /// Whether [input] has a live monitor this repository remembers: a mode,
  /// outputs, mute or effect chain was set for it and not forgotten
  /// ([retireSourceMonitor]). The level is the mix's and does not count.
  bool hasMonitor(int input) =>
      _monitorInputMode.containsKey(input) ||
      _monitorOutput.containsKey(input) ||
      _monitorMute.containsKey(input) ||
      _monitorEffects.containsKey(input) ||
      _monitorChainEnabled.containsKey(input);

  MixSettingsSnapshot? _assignSources(
    MixSettingsSnapshot snapshot,
    int channel,
    List<int> members,
    bool selected,
  ) {
    if (recordingInputsLocked(channel)) return null;
    if (selected && members.any((input) => !isSource(input))) {
      return null;
    }
    if (selected) {
      MixSettingsSnapshot? next = snapshot;
      for (final input in members) {
        next = next?.withRecordingInput(channel, input);
      }
      return next;
    }
    return snapshot.copyWith(
      laneInputs: {
        ...snapshot.laneInputs,
        for (var lane = 0; lane < (snapshot.laneCounts[channel] ?? 1); lane++)
          if (members.contains(snapshot.laneInputs[(channel, lane)] ?? lane))
            (channel, lane): -1,
      },
    );
  }

  /// Builds one admitted source selection without changing live or saved state.
  /// Explicit stereo membership expands either selected member to both.
  MixSettingsSnapshot? prepareRecordingInputs(
    MixSettingsSnapshot snapshot, {
    required int channel,
    required int input,
    required bool selected,
  }) {
    if (!snapshot.isValid ||
        channel < 0 ||
        channel >= 8 ||
        input < 0 ||
        input >= kMaxSources) {
      return null;
    }
    // Pairs are physical: an instrument source is always mono.
    final lower = input < kMaxChannels
        ? snapshot.inputSetup.pairOf(input)
        : null;
    return _assignSources(
      snapshot,
      channel,
      lower == null ? [input] : [lower, lower + 1],
      selected,
    );
  }

  /// Links every affected track as one proposal, or refuses all of them.
  /// Unlinking retains both source selections and the recorded lane identities.
  MixSettingsSnapshot? prepareInputPair(
    MixSettingsSnapshot snapshot, {
    required int input,
    required bool paired,
  }) {
    if (!snapshot.isValid ||
        input < 0 ||
        input + 1 >= kMaxChannels ||
        input.isOdd ||
        _inputPairLocked(input) ||
        _inputPairLocked(input + 1)) {
      return null;
    }
    if (paired && (!isSource(input) || !isSource(input + 1))) {
      return null;
    }
    var next = snapshot.copyWith(
      inputSetup: snapshot.inputSetup.withPair(input, paired: paired),
    );
    if (!paired) return next;
    for (var channel = 0; channel < 8; channel++) {
      final count = next.laneCounts[channel] ?? 1;
      final affected = [
        for (var lane = 0; lane < count; lane++)
          next.laneInputs[(channel, lane)] ?? lane,
      ].any((value) => value == input || value == input + 1);
      if (!affected) continue;
      final expanded = _assignSources(next, channel, [input, input + 1], true);
      if (expanded == null) return null;
      next = expanded;
    }
    return next;
  }

  /// Routes all current and future lane slots in one detached track edit.
  /// Remembered absent destinations can be removed but never newly added.
  MixSettingsSnapshot? prepareTrackOutput(
    MixSettingsSnapshot snapshot, {
    required int channel,
    required int mask,
  }) {
    if (!snapshot.isValid ||
        channel < 0 ||
        channel >= 8 ||
        mask < 0 ||
        mask > 0xffffffff) {
      return null;
    }
    final channels = _engine.snapshot().outputChannels;
    final available = channels >= kMaxChannels
        ? 0xffffffff
        : (1 << channels) - 1;
    final routes = Map<(int, int), int>.of(snapshot.laneOutputs);
    for (var lane = 0; lane < kMaxLanes; lane++) {
      final old = routes[(channel, lane)] ?? 3;
      if ((mask & ~old & ~available) != 0) return null;
      routes[(channel, lane)] = mask;
    }
    return snapshot.copyWith(laneOutputs: routes);
  }

  bool _inputPairLocked(int input) {
    if (_pendingImages.values.any(
      (pending) => pending.inputs.contains(input),
    )) {
      return true;
    }
    // The callback may be ahead of the UI projection, including when an
    // accepted arm has just become a recording or overdub.
    final snapshot = _engine.snapshot();
    for (var channel = 0; channel < snapshot.tracks.length; channel++) {
      final track = snapshot.tracks[channel];
      if (!track.pending &&
          track.state != engine.TrackState.recording &&
          track.state != engine.TrackState.overdubbing) {
        continue;
      }
      for (var lane = 0; lane < laneCount(channel); lane++) {
        if ((_laneInput[(channel, lane)] ?? lane) == input) return true;
      }
    }
    return _autoArms(input);
  }

  /// Re-pushes the resolved gate for every [MonitorMode.auto] input whose
  /// answer has changed since the last push.
  ///
  /// Called where the repository already recomputes on a state change, so
  /// `auto` needs no subscription and no lifecycle of its own. Only `auto`
  /// inputs are walked: `off` and `on` do not depend on the arm state, and
  /// their pushes stay where every other monitor write already is.
  void _reconcileAutoMonitors() {
    if (!_intendRunning) return;
    for (final entry in _monitorInputMode.entries) {
      if (entry.value != MonitorMode.auto) continue;
      final resolved = monitorResolved(entry.key);
      if (_monitorResolvedPushed[entry.key] == resolved) continue;
      _monitorResolvedPushed[entry.key] = resolved;
      _engine.setMonitorInputEnabled(input: entry.key, enabled: resolved);
    }
  }

  /// Monitor [input]'s remembered output mask (the default stereo pair if
  /// never set).
  int monitorOutput(int input) =>
      _monitorOutput[input] ?? _defaultMonitorOutputMask;

  /// Monitor [input]'s remembered output gain (unity if never set).
  double monitorVolume(int input) => _monitorVolume[input] ?? 1;

  /// Whether monitor [input] is muted (remembered intent).
  bool monitorMuted(int input) => _monitorMute[input] ?? false;

  /// The fingerprint of lane [lane] of track [channel]'s CACHED chain, computed
  /// with the same folding as the engine's [AudioEngine.laneFxFingerprint] —
  /// chain flag + per-slot enabled bits included — so the two can be compared
  /// for cache-vs-engine divergence (F6). An absent chain yields the
  /// empty-chain basis, matching an empty engine lane.
  int laneChainFingerprint(int channel, int lane) => fxChainFingerprint(
    _laneEffects[(channel, lane)] ?? const [],
    chainEnabled: laneChainEnabled(channel, lane),
  );

  /// The fingerprint of monitor [input]'s CACHED chain (see
  /// [laneChainFingerprint]).
  int monitorChainFingerprint(int input) => fxChainFingerprint(
    _monitorEffects[input] ?? const [],
    chainEnabled: monitorChainEnabled(input),
  );

  /// The fingerprint of track [channel]'s CACHED Track-stage chain (see
  /// [laneChainFingerprint]; pure-Dart — the engine publishes no native twin
  /// for the bus stages yet).
  int trackFxChainFingerprint(int channel) => fxChainFingerprint(
    _trackEffects[channel] ?? const [],
    chainEnabled: trackChainEnabled(channel),
  );

  /// The fingerprint of the CACHED output destination chain (see
  /// [trackFxChainFingerprint]).
  int outputFxChainFingerprint(int bus) => fxChainFingerprint(
    outputEffects(bus),
    chainEnabled: outputChainEnabled(bus),
  );

  /// Whether lane [lane] of track [channel]'s chain currently SOUNDS
  /// different from its routed input's monitor chain (A7). The domain query
  /// behind part 4's overdub "input ≠ loop chain" hint: overdub never
  /// re-inherits, so the two drift apart the moment the input chain is edited
  /// after the take. A lane with no monitorable routed input never diverges
  /// (there is nothing to diverge from).
  ///
  /// Audible-shape comparison, consistent with D-CHAINDIS (R18): a chain that
  /// is EMPTY, chain-DISABLED, or has EVERY slot individually disabled (each
  /// renders bit-exact passthrough, R16) is dry on either side — two dry
  /// chains never diverge (even if their raw fingerprints differ), a dry
  /// chain always diverges from an audible one, and two audible chains
  /// compare by sound fingerprint.
  ///
  /// Like [_inheritableChain], it covers instrument sources (#1197).
  bool laneChainDivergesFromInput(int channel, int lane) {
    final input = _laneInput[(channel, lane)] ?? lane;
    if (input < 0 || input >= kMaxMonitoredInputs) return false;
    final laneDry = _chainAudiblyDry(
      _laneEffects[(channel, lane)] ?? const [],
      chainEnabled: laneChainEnabled(channel, lane),
    );
    final source = inputChainSource(input);
    final monitorDry = _chainAudiblyDry(
      _monitorEffects[source] ?? const [],
      chainEnabled: monitorChainEnabled(source),
    );
    if (laneDry || monitorDry) return laneDry != monitorDry;
    return laneChainFingerprint(channel, lane) !=
        monitorChainFingerprint(input);
  }

  /// Whether a chain renders bit-exact passthrough: empty, chain-disabled,
  /// or every slot individually disabled (all three dry shapes; an empty
  /// chain trivially satisfies the `every`).
  static bool _chainAudiblyDry(
    List<TrackEffect> chain, {
    required bool chainEnabled,
  }) => !chainEnabled || chain.every((fx) => !fx.effectiveEnabled);

  /// Sets the track's independent playback gain after Pre and before Post.
  /// Part levels and the captured source image remain independent.
  EngineResult setVolume(double volume, {int channel = 0}) {
    if (channel < 0 || channel >= 8 || !volume.isFinite) {
      return _mixFailure(EngineResult.invalid);
    }
    final next = _mixIntent();
    next.trackLevels[channel] = volume.clamp(0.0, 2.0);
    return _requestMix(next);
  }

  /// Whether track [channel] is muted per the repository's remembered
  /// intent — **every lane of it**, the same whole-track reading [setMute]
  /// writes.
  ///
  /// Synchronous intent, not the polled snapshot, for the reason
  /// [trackChainEnabled] exists: a toggle resolved from a ~16 ms-stale
  /// snapshot mirror can read the pre-toggle value twice inside the echo
  /// window and re-apply the first flip instead of undoing it.
  bool trackMuted(int channel) {
    for (var lane = 0; lane < laneCount(channel); lane++) {
      if (!laneMuted(channel, lane)) return false;
    }
    return true;
  }

  /// Mutes or unmutes track [channel] — **every lane of it**. A track-level
  /// mute is a whole-track control, so a multi-lane track silences (or
  /// restores) all its lanes, not just lane 0. Returns the last failing lane's
  /// result, or [EngineResult.ok] if all lanes succeed. [byStop] as in
  /// [setLaneMute].
  EngineResult setMute({
    required bool muted,
    int channel = 0,
    bool byStop = false,
  }) {
    final lanes = [for (var l = 0; l < laneCount(channel); l++) l];
    if (_muteGoesFirst(channel, lanes, muted: muted, () {
      setMute(muted: muted, channel: channel, byStop: byStop);
    })) {
      return EngineResult.ok;
    }
    var result = EngineResult.ok;
    for (var lane = 0; lane < laneCount(channel); lane++) {
      final r = setLaneMute(
        muted: muted,
        channel: channel,
        lane: lane,
        byStop: byStop,
      );
      if (r != EngineResult.ok) result = r;
    }
    return result;
  }

  /// Routes track [channel]'s lane 0 record source to the input channels in
  /// [mask]. A lane records a single input, so the lowest set bit is used
  /// (`0` => record nothing); the full per-lane assignment UI lands in a later
  /// PR. Convenience for lane 0.
  EngineResult setInputMask({required int channel, required int mask}) =>
      setLaneInput(
        channel: channel,
        lane: 0,
        inputChannel: maskToInputChannel(mask),
      );

  /// Routes track [channel]'s lane 0 playback to the output channels in [mask].
  /// Convenience for lane 0.
  EngineResult setOutputMask({required int channel, required int mask}) =>
      setLaneOutput(channel: channel, lane: 0, mask: mask);

  /// Sets track [channel]'s active lane count (`>= 1`), lazily allocating the
  /// buffers for any newly added lanes. Remembered and re-applied on every
  /// (re)start; takes effect immediately only while running.
  EngineResult setLaneCount({required int channel, required int count}) {
    if (channel < 0 || channel >= 8 || count < 1 || count > kMaxLanes) {
      return EngineResult.invalid;
    }
    final levels = Map<(int, int), double>.of(_laneVolume);
    for (var lane = laneCount(channel); lane < count; lane++) {
      levels.putIfAbsent((channel, lane), () => 1);
    }
    return applyMixSettings(
      mixSettingsSnapshot.copyWith(
        laneCounts: {..._laneCount, channel: count},
        laneLevels: levels,
      ),
    );
  }

  /// Track [channel]'s remembered active lane count (`1` if unset).
  int laneCount(int channel) => _laneCount[channel] ?? 1;

  /// Lane [lane] of track [channel] records hardware input [inputChannel]
  /// (`-1` = none) into its own clean buffer. Remembered and re-applied on
  /// every (re)start.
  EngineResult setLaneInput({
    required int channel,
    required int lane,
    required int inputChannel,
  }) {
    return applyMixSettings(
      mixSettingsSnapshot.copyWith(
        laneInputs: {..._laneInput, (channel, lane): inputChannel},
      ),
    );
  }

  /// Routes lane [lane] of track [channel]'s playback to the output channels in
  /// [mask]. Remembered and re-applied on every (re)start.
  EngineResult setLaneOutput({
    required int channel,
    required int lane,
    required int mask,
  }) {
    return applyMixSettings(
      mixSettingsSnapshot.copyWith(
        laneOutputs: {..._laneOutput, (channel, lane): mask},
      ),
    );
  }

  /// Sets lane [lane] of track [channel]'s playback gain (`0..LE_MAX_GAIN`,
  /// 2.0, +6.02 dB headroom above unity). Remembered and re-applied on every
  /// (re)start.
  EngineResult setLaneVolume(
    double volume, {
    required int channel,
    required int lane,
  }) {
    if (channel < 0 ||
        channel >= 8 ||
        lane < 0 ||
        lane >= kMaxLanes ||
        !volume.isFinite) {
      return _mixFailure(EngineResult.invalid);
    }
    final next = _mixIntent();
    next.levels[(channel, lane)] = volume.clamp(0.0, 2.0);
    return _requestMix(next);
  }

  /// Track [channel]'s pan, `-1` (left) .. `1` (right); the repository's
  /// remembered intent.
  double trackPan(int channel) => _trackPan[channel] ?? 0;

  /// Confirmed pans, including empty tracks.
  Map<int, double> get trackPans => Map.unmodifiable(_trackPan);

  /// Sets track [channel]'s pan (accepted design, Mixer): every lane's
  /// recorded image moves by it. Remembered and re-applied on every
  /// (re)start; re-projects, since the pan is projected from the cache.
  EngineResult setTrackPan(double pan, {int channel = 0}) {
    if (channel < 0 || channel >= 8 || !pan.isFinite) {
      return _mixFailure(EngineResult.invalid);
    }
    final next = _mixIntent();
    next.pans[channel] = pan.clamp(-1.0, 1.0);
    return _requestMix(next);
  }

  /// Whether this track is soloed in the confirmed mix.
  bool trackSoloed(int channel) => _trackSolo[channel] ?? false;

  /// Changes only the track's solo flag, independently of mute.
  EngineResult setTrackSolo({required int channel, required bool solo}) {
    if (channel < 0 || channel >= 8) return _mixFailure(EngineResult.invalid);
    final next = _mixIntent();
    next.solos[channel] = solo;
    return _requestMix(next);
  }

  /// Clears every solo as one accepted change.
  EngineResult clearSolo() => _requestMix(_mixIntent()..solos.clear());

  /// Resets all track levels and pan together, preserving image balance,
  /// mute, solo, FX and PCM.
  EngineResult resetMixer() {
    final next = _mixIntent()
      ..pans.clear()
      ..trackLevels.clear();
    return _requestMix(next);
  }

  /// Confirmed output setup.
  OutputSetup get outputSetup => _outputSetup;

  /// Sets one destination level, retaining mute and balance.
  EngineResult setOutputLevel({required int bus, required double level}) =>
      _applyOutputBus(bus, _outputSetup.of(bus).copyWith(level: level));

  /// Changes mute without losing the retained level.
  EngineResult setOutputMute({required int bus, required bool muted}) =>
      _applyOutputBus(bus, _outputSetup.of(bus).copyWith(muted: muted));

  /// Changes Stereo/Mono without losing the retained balance.
  EngineResult setOutputMono({required int bus, required bool mono}) =>
      _applyOutputBus(bus, _outputSetup.of(bus).copyWith(mono: mono));

  /// Changes the balance retained while Mono is enabled.
  EngineResult setOutputBalance({required int bus, required double balance}) =>
      _applyOutputBus(bus, _outputSetup.of(bus).copyWith(balance: balance));

  /// Replaces every destination atomically through the shared mix transaction.
  EngineResult setOutputSetup(OutputSetup setup) =>
      applyMixSettings(mixSettingsSnapshot.copyWith(outputSetup: setup));

  EngineResult _applyOutputBus(int bus, OutputBus value) {
    if (bus < 0 || bus >= kMaxOutputBuses) return EngineResult.invalid;
    return setOutputSetup(_outputSetup.withBus(bus, value));
  }

  /// Stops audible recorded sources and clears effect tails, keeping settings.
  EngineResult cutSound() =>
      _intendRunning ? _engine.cutSound().toRepo : EngineResult.ok;

  /// The per-input capture setup, the repository's remembered intent.
  InputSetup get inputSetup => _inputSetup;

  /// Capture gain only. The UI chooses half-decibel increments.
  EngineResult setInputTrimDb({required int input, required double db}) {
    if (input < 0 || input >= kMaxChannels || !db.isFinite) {
      return _mixFailure(EngineResult.invalid);
    }
    return setInputSetup(
      _inputSetup.withTrim(input, db.clamp(kMinInputTrimDb, kMaxInputTrimDb)),
    );
  }

  /// Moves live monitoring and future recording images. A device channel's
  /// pan is kept even for a jack the device lacks; an instrument source's
  /// only while the slot holds an instrument ([isSource], #1197).
  EngineResult setInputPan({required int input, required double pan}) {
    if (input < 0 ||
        input >= kMaxSources ||
        (input >= kMaxChannels && !isSource(input)) ||
        !pan.isFinite) {
      return _mixFailure(EngineResult.invalid);
    }
    return setInputSetup(_inputSetup.withPan(input, pan.clamp(-1.0, 1.0)));
  }

  /// Whether the pairs [setup] links leave room for their chains on both
  /// inputs (SEG-256): what linking is checked against before it starts.
  /// Unlinking always may: an own chain that comes back and does not fit is
  /// held. A stopped engine has no budget; what does not fit when it starts
  /// is held.
  bool inputPairsFit(InputSetup setup) {
    if (!_intendRunning) return true;
    final pairs = {..._chainPairs, ...setup.pairs.keys};
    if (pairs.length == _chainPairs.length) return true;
    final rate = _fxRate;
    final period = _fxPeriod;
    // Without the tracks' effects heard on their inputs: those give way to the
    // pair (SEG-125).
    final now = _fxLoadAt(rate, period, through: const {});
    final next = _fxLoadAt(rate, period, pairs: pairs, through: const {});
    return next <= now || next <= fxBudgetNs(rate, period: period);
  }

  /// Pair membership cannot change while either source is armed/capturing.
  /// Refused with [EngineResult.capacity] when the pair's effects do not fit
  /// ([inputPairsFit]).
  EngineResult setInputPair({required int input, required bool paired}) {
    final next = prepareInputPair(
      mixSettingsSnapshot,
      input: input,
      paired: paired,
    );
    if (next == null) return _mixFailure(EngineResult.invalid);
    if (!inputPairsFit(next.inputSetup)) {
      return _mixFailure(EngineResult.capacity);
    }
    return applyMixSettings(next);
  }

  /// Changes both members' effective live mix atomically.
  EngineResult setPairBalance({required int input, required double balance}) {
    if (!_inputSetup.pairs.containsKey(input) || !balance.isFinite) {
      return _mixFailure(EngineResult.invalid);
    }
    return setInputSetup(
      _inputSetup.withBalance(input, balance.clamp(-1.0, 1.0)),
    );
  }

  /// Replaces the validated whole setup without changing confirmed intent on
  /// refusal. Call settleMixSettings before saving it.
  EngineResult setInputSetup(InputSetup setup) {
    if (!setup.isValid) return _mixFailure(EngineResult.invalid);
    var next = mixSettingsSnapshot.copyWith(inputSetup: setup);
    for (final lower in setup.pairs.keys) {
      if (_inputSetup.pairs.containsKey(lower)) continue;
      final expanded = prepareInputPair(next, input: lower, paired: true);
      if (expanded == null) return _mixFailure(EngineResult.invalid);
      next = expanded;
    }
    return applyMixSettings(next);
  }

  /// Whether the engine last showed lane [lane] of [channel] muted: a capture
  /// unmutes it without a word to [_laneMute].
  bool _laneShownMuted(int channel, int lane) =>
      _last?.tracks
          .elementAtOrNull(channel)
          ?.lanes
          .elementAtOrNull(lane)
          ?.muted ??
      false;

  /// Last admitted mute intent, including writes not yet in a polled snapshot.
  bool laneMuted(int channel, int lane) =>
      _mutesAfterBounce[(channel, lane)] ?? _laneMute[(channel, lane)] ?? false;

  /// Mutes or unmutes lane [lane] of track [channel]. Remembered and re-applied
  /// on every (re)start.
  ///
  /// [byStop] is the mute Stop sends in Record mode (SEG-125): it silences the
  /// loop, and an input heard through the track's effects
  /// ([setMonitorThrough]) goes on being heard. After a restart it is an
  /// ordinary mute.
  EngineResult setLaneMute({
    required bool muted,
    required int channel,
    required int lane,
    bool byStop = false,
  }) {
    if (channel < 0 || channel >= 8 || lane < 0 || lane >= kMaxLanes) {
      return EngineResult.invalid;
    }
    if (_muteGoesFirst(channel, [lane], muted: muted, () {
      setLaneMute(muted: muted, channel: channel, lane: lane, byStop: byStop);
    })) {
      return EngineResult.ok;
    }
    if (_intendRunning) {
      final result = _engine.setLaneMute(
        muted: muted,
        channel: channel,
        lane: lane,
        byStop: byStop,
      );
      if (!result.isOk) return result.toRepo;
    }
    if (!muted || !byStop) {
      _stopMuted.remove((channel, lane));
    } else if (!_laneShownMuted(channel, lane)) {
      _stopMuted[(channel, lane)] = true;
    }
    _laneMute[(channel, lane)] = muted;
    return EngineResult.ok;
  }

  /// Arms the chromatic tuner on hardware [input], or disarms it with `-1`.
  ///
  /// Remembered and re-applied on every (re)start, like the rest of this class
  /// — which does NOT mean a rig resumes analysing behind a closed face. The
  /// face disarms on its way out, so `-1` IS the remembered value whenever
  /// nobody is looking; the cache only carries an arm across a restart that
  /// happens WHILE the tuner is open (a reconnect, a device change), which is
  /// the one case where dropping it strands the face on a dead engine.
  ///
  /// Every call (arm, move or disarm) also drops the tuner's temporary mute,
  /// as the engine does: it belonged to the tuning this call ends, and
  /// [setTunerMute] sends the new one.
  EngineResult setTunerInput({required int input}) {
    _tunerInput = input;
    _tunerMuteMask = 0;
    if (!_intendRunning) return EngineResult.ok;
    return _engine.setTunerInput(input: input).toRepo;
  }

  /// Silences the live monitors of [inputs] while the tuner is armed — the
  /// foot Tuner's temporary mute of the input or pair it tunes (#1229).
  ///
  /// Not the monitor's own mute: nothing here is saved, captured into a
  /// Session or perf-logged, and [monitorMuted] never reports it. Refused
  /// with [EngineResult.invalid] while the tuner is disarmed or for an input
  /// outside `0..31`; an empty set ends the mute. Remembered with the arm and
  /// re-sent after it on every (re)start.
  EngineResult setTunerMute(Set<int> inputs) {
    if (_tunerInput < 0 || inputs.any((input) => input < 0 || input >= 32)) {
      return EngineResult.invalid;
    }
    var mask = 0;
    for (final input in inputs) {
      mask |= 1 << input;
    }
    if (_intendRunning) {
      final result = _engine.setTunerMute(inputMask: mask);
      if (!result.isOk) return result.toRepo;
    }
    _tunerMuteMask = mask;
    return EngineResult.ok;
  }

  /// Sets what hardware [input]'s live monitor is asked to do. The input-level
  /// gate; per-lane routing / mix / effects drive each lane. The monitored
  /// signal is never recorded. Remembered and re-applied on every (re)start;
  /// takes effect immediately only while running.
  EngineResult setMonitorInputMode({
    required int input,
    required MonitorMode mode,
  }) {
    _monitorInputMode[input] = mode;
    final resolved = monitorResolved(input);
    _monitorResolvedPushed[input] = resolved;
    _monitorChanged(input);
    if (!_intendRunning) return EngineResult.ok;
    _engine.setMonitorWhileRecording(
      input: input,
      enabled: mode == MonitorMode.auto,
    );
    return _engine
        .setMonitorInputEnabled(input: input, enabled: resolved)
        .toRepo;
  }

  /// Routes monitor [input]'s chain to the output channels in [mask].
  /// Remembered and re-applied on every (re)start; takes effect immediately
  /// only while running.
  EngineResult setMonitorOutput({required int input, required int mask}) {
    _monitorOutput[input] = mask;
    _monitorChanged(input);
    if (!_intendRunning) return EngineResult.ok;
    return _engine.setMonitorInputOutput(input: input, mask: mask).toRepo;
  }

  /// Sets monitor [input]'s output gain ([volume], silence to unity). Any
  /// source has a live monitor (#1197), and a saved level is restored before
  /// the instruments are, so the bound is structural ([kMaxSources]).
  /// Remembered and re-applied on every
  /// (re)start; takes effect immediately while running.
  EngineResult setMonitorVolume({required int input, required double volume}) {
    if (input < 0 ||
        input >= kMaxSources ||
        !volume.isFinite ||
        volume < 0 ||
        volume > 1) {
      return _mixFailure(EngineResult.invalid);
    }
    final next = _mixIntent();
    next.monitorLevels[input] = volume;
    return _requestMix(next);
  }

  /// Mutes or unmutes monitor [input]. Remembered and re-applied on every
  /// (re)start; takes effect immediately only while running. An instrument
  /// source (#1197, sources 32-39) has a monitor too, so the bound is
  /// [kMaxMonitoredInputs]; no caller passes one before Part 3c.
  EngineResult setMonitorMute({required int input, required bool muted}) {
    if (input < 0 || input >= kMaxMonitoredInputs) {
      return EngineResult.invalid;
    }
    if (_intendRunning) {
      final result = _engine.setMonitorInputMute(input: input, muted: muted);
      if (!result.isOk) return result.toRepo;
    }
    _monitorMute[input] = muted;
    _monitorChanged(input);
    return EngineResult.ok;
  }

  /// Turns hardware [output] on/off as a routing target (the structural output
  /// gate). A disabled output is removed from the mix while its lane/monitor
  /// route masks are preserved — re-enabling restores them. Default-on: only
  /// off entries are remembered, and they are re-applied on every (re)start.
  ///
  /// Re-projects, for the reason [setTrackRecordTiming] does: the gate
  /// lives in the
  /// map below and a stopped engine's snapshot cannot report it, so nothing
  /// else would tell a surface it had changed. A session load writes these with
  /// no user gesture to hang a re-read off.
  EngineResult setOutputEnabled({required int output, required bool enabled}) {
    if (enabled) {
      _outputEnabled.remove(output); // absence == enabled (default-on)
    } else {
      _outputEnabled[output] = false;
    }
    _reproject();
    if (!_intendRunning) return EngineResult.ok;
    return _engine.setOutputEnabled(output: output, enabled: enabled).toRepo;
  }

  /// Whether hardware [output] is currently enabled (a routing target). Reads
  /// the remembered gate (absence == enabled).
  bool outputEnabled(int output) => _outputEnabled[output] ?? true;

  /// Reads the loop waveform (peaks indexed by loop position, `0..1`) of the
  /// mixed output for the visualizer.
  Float32List readWaveform() => _engine.readVisual();

  /// Reads where the notes of track [channel]'s loop were played and are heard
  /// (SEG-306); empty for a track with no finished loop. Null while they are
  /// being looked for, after a new layer or an Undo: ask again soon.
  List<LoopNote>? readLoopNotes(int channel) {
    final track = lastState.tracks.elementAtOrNull(channel);
    if (track == null ||
        !track.hasContent ||
        track.state == TrackState.recording) {
      return const [];
    }
    final read = _engine.readLoopNotes(channel);
    if (read == null) return null;
    return [
      for (var i = 0; i + 1 < read.length; i += 2)
        LoopNote(played: read[i], heard: read[i + 1]),
    ];
  }

  /// Reads track [channel]'s loop waveform for a per-track thumbnail.
  ///
  /// The engine's buffer is a lazily swept tap, not a stored shape: each
  /// bucket holds the peak of the most recent pass over its slice of the
  /// loop, written as the sweeping playhead leaves it. So right after a
  /// content change (a finalize, an undo, a stop-then-play) the buffer still
  /// shows the previous pass until one full sweep has rewritten it, and while
  /// a take or a pass is captured it changes every block. Reading it across
  /// the engine boundary on every poll for every visible track is the cost
  /// the stage and the second display used to pay for that; this keeps one
  /// copy per track and re-reads only while the shape can still be changing:
  ///
  /// - on every call while the track's steady facts just changed, until the
  ///   sweep has passed a full lap beyond the change (that call included);
  /// - on every call while the track is capturing;
  /// - once per track lap thereafter, at the wrap, while the track plays;
  /// - never while the track stands still (its last shape is kept).
  ///
  /// While a take records, the buckets hold the take so far (#1936): all of
  /// them toward a target or over a master, else only the ones drawn.
  ///
  /// The native tap and playhead both span this track's entire loop, including
  /// multiples, divisions and independent Free/Song clocks.
  Float32List readTrackWaveform(int channel) {
    final rig = lastState;
    final track = channel >= 0 && channel < rig.tracks.length
        ? rig.tracks[channel]
        : null;
    if (track == null || !track.hasContent) {
      _waveforms.remove(channel);
      return Float32List(0);
    }
    final key = _WaveformKey.of(track);
    final progress = playhead.track(channel);
    final entry = _waveforms[channel];
    if (entry == null || entry.key != key) {
      final read = _WaveformRead(
        key,
        _engine.readTrackVisual(channel),
        sweepFrom: progress,
      );
      _waveforms[channel] = read;
      return track.state == TrackState.recording
          ? _takeShape(channel, read)
          : read.samples;
    }
    final wrapped = progress < entry.lastProgress;
    if (wrapped) entry.wraps++;
    entry.lastProgress = progress;
    final swept =
        entry.wraps >= 2 || (entry.wraps == 1 && progress >= entry.sweepFrom);
    // The call that completes the sweep reads too: the buckets between the
    // previous call and here were the last ones still holding the old pass.
    final justSwept = swept && !entry.swept;
    entry.swept = swept;
    final playing = track.state == TrackState.playing;
    if (track.isCapturing || (playing && (!swept || justSwept || wrapped))) {
      entry.samples = _engine.readTrackVisual(channel);
    }
    if (track.state == TrackState.recording) return _takeShape(channel, entry);
    return entry.samples;
  }

  /// A recording take's shape (#1936): toward a target, every bucket (the
  /// target's span); over a master too, where each frame is at its place in
  /// the loop (SEG-202); else the buckets drawn so far, which a painter
  /// spreads across the row as the take grows.
  Float32List _takeShape(int channel, _WaveformRead entry) {
    final capture = playhead.capture(channel);
    if (capture.targetFrames > 0) return entry.samples;
    final drawn = capture.vizPoints.clamp(0, entry.samples.length);
    return Float32List.sublistView(entry.samples, 0, drawn);
  }

  /// One copy of each track's waveform, see [readTrackWaveform].
  final _waveforms = <int, _WaveformRead>{};

  /// Drops the copies of tracks that lost their content, so a take recorded
  /// or restored later under the same steady facts starts its own sweep
  /// rather than inheriting a finished one. Called per projection; the
  /// readers only ask for tracks with content, so they never see the empty
  /// branch above themselves.
  void _forgetEmptyWaveforms(LooperState next) {
    if (_waveforms.isEmpty) return;
    // A stopped engine reports no tracks at all: those copies go too.
    _waveforms.removeWhere(
      (channel, _) =>
          channel >= next.tracks.length || !next.tracks[channel].hasContent,
    );
  }

  /// Sets the record-offset latency compensation in frames. Remembered and
  /// re-applied on every (re)start (device change / reconnect) so the
  /// compensation survives — a fresh engine start resets it to 0.
  ///
  /// Settles an owed offset ([EngineStatus.recordOffsetOwed], #1541): the
  /// outputs are heard and the transport opens again.
  EngineResult setRecordOffset(int frames) {
    _recordOffset = frames < 0 ? 0 : frames;
    final owed = _offsetOwed;
    _offsetOwed = false;
    if (!_intendRunning) {
      if (owed) _reproject();
      return EngineResult.ok;
    }
    final result = _engine.setRecordOffset(_recordOffset);
    if (owed) {
      _engine.setMasterGain(_engineMasterGain);
      _reproject();
    }
    return result.toRepo;
  }

  /// Sets track [channel]'s record timing override (accepted design, Length
  /// & quantize): `null` follows the default ([setRecordTiming]), else the
  /// timing this track's own record and overdub requests wait for — the
  /// engine's per-track quantize gate and division, set together. Remembered
  /// and re-applied on every (re)start.
  ///
  /// Re-projects, because the override is projected from the cache below:
  /// nothing else would tell a surface that it had changed. That matters
  /// beyond the tap that sets it — a session load writes these with no user
  /// gesture to hang a re-read off, and the console's Tracks face would
  /// otherwise go on showing the outgoing session's overrides.
  EngineResult setTrackRecordTiming({
    required int channel,
    required RecordTiming? timing,
    RecordTiming? releasedTiming,
  }) {
    if (channel < 0 || channel >= 8) return EngineResult.invalid;
    final live = Map.of(_trackRecordTiming);
    final durable = Map.of(_timing.restart.overrides);
    if (timing == null) {
      live.remove(channel);
      durable.remove(channel);
    } else {
      live[channel] = timing;
      durable[channel] = releasedTiming ?? timing;
    }
    return _requestTiming(
      _TimingIntent(defaultRecordTiming, _quantizeDiv, live),
      editMask: 2 << channel,
      restart: _TimingIntent(
        _timing.restart.defaultTiming,
        _timing.restart.rememberedDivision,
        durable,
      ),
    );
  }

  /// Sets track [channel]'s overdub decay override in percent (`0..100`;
  /// accepted design, Playback & overdub): `null` follows the default
  /// ([setOverdubDecay]). Live: the engine ramps a change during a pass at
  /// the write head. Remembered and re-applied on every (re)start;
  /// re-projects for the reason [setTrackRecordTiming] does.
  EngineResult setTrackOverdubDecay({
    required int channel,
    required int? percent,
  }) {
    if (channel < 0 || channel >= 8) return EngineResult.invalid;
    final clamped = percent?.clamp(0, 100);
    if (_intendRunning) {
      final result = _engine.setTrackOverdubFeedback(
        channel: channel,
        feedback: clamped == null ? null : feedbackOfDecay(clamped),
      );
      if (!result.isOk) return result.toRepo;
    }
    if (clamped == null) {
      _trackOverdubDecay.remove(channel);
      _restartTrackOverdubDecay.remove(channel);
    } else {
      _trackOverdubDecay[channel] = clamped;
      _restartTrackOverdubDecay[channel] = clamped;
    }
    _reproject();
    return EngineResult.ok;
  }

  /// The engine's feedback coefficient for a decay in percent: each overdub
  /// pass keeps `1 - percent / 100` of the existing layer.
  static double feedbackOfDecay(int percent) => 1 - percent.clamp(0, 100) / 100;

  /// Cancels track [channel]'s pending record arm, whatever armed it — the
  /// quantized loop-top arm, the signal-triggered one, or a Band section
  /// toggle. A no-op when the track is not armed, and nothing to remember
  /// across a restart (an arm does not survive one).
  ///
  /// The unconditional cancel, NOT [record]: a record press only retires an
  /// arm whose trigger it owns and only while the conditions that created the
  /// arm still hold — parked transport, or quantize since switched off, and
  /// the same press starts a capture instead. Callers that need "nothing may
  /// fire later" (the pedal's FX mode hands over a surface with no transport
  /// controls) must use this.
  EngineResult cancelArm({required int channel}) {
    _callOffRecord([channel]);
    if (!_intendRunning) return EngineResult.ok;
    return _engine.cancelArm(channel: channel).toRepo;
  }

  /// Rec Stop retires Count-in, otherwise finishing only a live capture.
  /// The callback resolves the intent without a snapshot-to-toggle race.
  EngineResult stopRecordControl({required int channel}) {
    _callOffRecord([channel]);
    if (!_intendRunning) return EngineResult.ok;
    return _engine.stopRecordControl(channel: channel).toRepo;
  }

  /// The Rec-mode Stop of the only audible loop (#1782): Rec Stop, then the
  /// engine parks the transport, now or at the grid end Record timing gives
  /// an overdub, and the mutes sent after it let the Post tail ring out. It
  /// reserves room for the [following] commands (the lane mutes) and refuses
  /// ([EngineResult.notReady]) when they would not all fit. Nothing to
  /// remember across a restart: an armed end does not survive one.
  EngineResult stopRecordPark({required int channel, int following = 0}) {
    _callOffRecord([channel]);
    if (!_intendRunning) return EngineResult.ok;
    return _engine
        .stopRecordPark(channel: channel, following: following)
        .toRepo;
  }

  /// Retires only Count-in membership/grace, preserving ordinary live work.
  /// The console's Stop of the whole rig starts with this, so a [record] that
  /// waits on any track is called off too. A Stop that goes track by track
  /// calls it off in [stopTrack].
  EngineResult cancelCountIn() {
    _waitingRecord = null;
    if (!_intendRunning) return EngineResult.ok;
    return _engine.cancelCountIn().toRepo;
  }

  /// Finalizes track [channel]'s live non-defining recording take NOW —
  /// [cancelArm]'s counterpart for the LIVE take (#405): the cancel retires
  /// an arm that has not fired, this ends a take already capturing, exactly
  /// as a quantize-off record press would (one loop in Multi; ½, 1, 2 or 4
  /// loops by the 7/8 rule in Sync and Band; otherwise rounded up to whole
  /// base loops, the tail staying silence — never off-grid) and without
  /// touching any arm machinery.
  ///
  /// The engine refuses for the DEFINING take (ending it would let a mode
  /// switch set the session's bar length mid-gesture) and while a pending
  /// arm is live on the channel; callers treat a refusal as "the capture
  /// survives". Pending Count-in uses [cancelArm]. No [record]-style snapshot
  /// side effects here: the
  /// take is already running, so its record-time lane FX snapshot was pushed
  /// when it started — and nothing to remember across a restart (a live take
  /// does not survive one).
  EngineResult finalizeTake({required int channel}) {
    _callOffRecord([channel]);
    if (!_intendRunning) return EngineResult.ok;
    return _engine.finalizeTake(channel: channel).toRepo;
  }

  /// Replaces lane [lane] of track [channel]'s effect chain with [effects]
  /// (clamped to [kTrackEffectMax]). Remembered and re-applied on every
  /// (re)start. Use this for structural edits (add / remove / reorder / type);
  /// it resets the affected entries' DSP state. For a live parameter tweak use
  /// [setLaneEffectParam], which does not.
  EngineResult setLaneEffects({
    required int channel,
    required int lane,
    required List<TrackEffect> effects,
    bool? chainEnabled,
    bool allowUnavailable = false,
  }) {
    // The repository write boundary mints stable slot ids (A9): any entry
    // arriving without one — a fresh insert, a legacy decode — gets a unique
    // id exactly once; entries that carry one keep it.
    final clamped = _clampAndMint(effects);
    final submitted = _submitFxRecipe(
      owner: FxOwner.lane,
      channel: channel,
      lane: lane,
      effects: clamped,
      enabled: chainEnabled ?? _laneChainEnabled[(channel, lane)] ?? true,
      allowUnavailable: allowUnavailable,
    );
    if (!submitted.result.isOk) return submitted.result;
    if (chainEnabled != null) {
      if (chainEnabled) {
        _laneChainEnabled.remove((channel, lane));
      } else {
        _laneChainEnabled[(channel, lane)] = false;
      }
    }
    if (submitted.effects.isEmpty) {
      _laneEffects.remove((channel, lane));
      // An empty chain is dry — no provenance to keep (the marker described
      // entries that no longer exist).
      _laneChainMeta.remove((channel, lane));
    } else {
      // Provenance follows the entries it describes (A9): when the incoming
      // chain keeps NONE of the previous entries' slot ids — a wholesale
      // replacement, not an edit/reorder (those carry ids through) — the
      // inheritance marker is as stale as on the empty branch and drops too.
      final previous = _laneEffects[(channel, lane)];
      if (previous != null && _laneChainMeta.containsKey((channel, lane))) {
        final kept = {for (final fx in previous) fx.slotId};
        if (!submitted.effects.any((fx) => kept.contains(fx.slotId))) {
          _laneChainMeta.remove((channel, lane));
        }
      }
      _laneEffects[(channel, lane)] = submitted.effects;
    }
    _laneSlots.removeWhere((key, _) => key.$1 == channel && key.$2 == lane);
    for (var i = 0; i < submitted.effects.length; i++) {
      final id = submitted.effects[i].slotId;
      final handle = id == null ? null : submitted.handles[id];
      if (handle != null) _laneSlots[(channel, lane, i)] = handle;
    }
    _reproject();
    // A restored chain whose plugin id wasn't in the (cold-start-empty) scan
    // cache lands here as unavailable — kick the one-shot recovery scan.
    if (_intendRunning) _recoverUnavailablePlugins();
    return submitted.result;
  }

  /// Sets parameter [param] of chain entry [index] on lane [lane] of track
  /// [channel] to [value] (`0..1`) without resetting DSP state. Remembered and
  /// re-applied on (re)start. No-op if [index] is out of range for the
  /// remembered chain.
  EngineResult setLaneEffectParam({
    required int channel,
    required int lane,
    required int index,
    required int param,
    required double value,
  }) {
    final effects = _laneEffects[(channel, lane)];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final fx = effects[index];
    // Built-in params only — a plugin's parameter surface arrives in part 5.
    if (fx is! BuiltInEffect) return EngineResult.invalid;
    if (param < 0 || param >= fx.type.params.length) {
      return EngineResult.invalid;
    }
    final writes = fxEntryWrites(fx, param, value);
    final next = List<TrackEffect>.of(effects)
      ..[index] = fxEntryWithSettings(fx, writes);
    if (_intendRunning) {
      _fitSetting(
        FxAddress(stage: FxStage.loop, index: channel, lane: lane),
        next,
        index,
      );
      for (final MapEntry(key: param, :value) in writes.entries) {
        final result = _engine.setLaneFxParam(
          channel: channel,
          lane: lane,
          index: index,
          param: param,
          value: value,
        );
        if (!result.isOk) return result.toRepo;
      }
    }
    // Replace the stored list with a fresh instance rather than mutating it in
    // place: `_project` puts this list into the emitted `LooperState` by
    // reference, so an in-place edit would also mutate the last-emitted state,
    // and the poll's `next == _last` check would then suppress the update.
    _laneEffects[(channel, lane)] = next;
    _reproject();
    return EngineResult.ok;
  }

  /// Sets hosted-plugin parameter [paramId] of lane [lane]'s chain entry
  /// [index] to the plain [value], routing it to the loaded plugin through the
  /// RT param queue. The value is remembered on the [PluginEffect] so it
  /// persists and re-applies when the plugin reloads. Returns [EngineResult
  /// .invalid] if the entry is not a plugin, or the running plugin has no live
  /// slot (e.g. its load failed).
  EngineResult setLanePluginParam({
    required int channel,
    required int lane,
    required int index,
    required int paramId,
    required double value,
  }) {
    final effects = _laneEffects[(channel, lane)];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final fx = effects[index];
    if (fx is! PluginEffect) return EngineResult.invalid;
    if (_fxTargetPending(FxOwner.lane, channel, lane)) {
      return EngineResult.notReady;
    }
    if (_intendRunning) {
      final handle = _laneSlots[(channel, lane, index)];
      if (handle == null) return EngineResult.invalid;
      final result = _engine.pluginParamSet(handle, paramId, value);
      if (!result.isOk) return result.toRepo;
    }
    final values = Map<int, double>.of(fx.paramValues)..[paramId] = value;
    _laneEffects[(channel, lane)] = List<TrackEffect>.of(effects)
      ..[index] = fx.copyWith(paramValues: values);
    _reproject();
    return EngineResult.ok;
  }

  /// [fx] pointed at [ref], keeping what still belongs to it.
  ///
  /// Power, placement, channels and slot identity belong to the entry. State
  /// bytes and parameter ids belong to the plugin and cannot be replayed to a
  /// different id.
  static PluginEffect _relinked(PluginEffect fx, PluginRef ref) =>
      fx.ref.id == ref.id
      ? fx.copyWith(ref: ref, unavailable: false)
      : PluginEffect(
          ref: ref,
          enabled: fx.enabled,
          slotId: fx.slotId,
          placement: fx.placement,
          channels: fx.channels,
          rack: fx.rack,
          module: fx.module,
        );

  /// Relinks lane [lane]'s chain entry [index] to plugin [ref] (umbrella
  /// D-MISS), keeping what still belongs to it — see [_relinked] — and
  /// clearing the unavailable flag, then reloads it. Use to resolve a
  /// placeholder (uninstalled/moved) or accept a version change. Returns
  /// [EngineResult.invalid] when the entry is not a plugin.
  EngineResult relinkLanePlugin({
    required int channel,
    required int lane,
    required int index,
    required PluginRef ref,
  }) {
    final effects = _laneEffects[(channel, lane)];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final fx = effects[index];
    if (fx is! PluginEffect) return EngineResult.invalid;
    final next = List<TrackEffect>.of(effects)..[index] = _relinked(fx, ref);
    return setLaneEffects(channel: channel, lane: lane, effects: next);
  }

  /// Relinks monitor [input]'s chain entry [index] to plugin [ref] (D-MISS),
  /// keeping its state + tweaks. Returns [EngineResult.invalid] when the entry
  /// is not a plugin.
  EngineResult relinkMonitorPlugin({
    required int input,
    required int index,
    required PluginRef ref,
  }) {
    final effects = _monitorEffects[input];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final fx = effects[index];
    if (fx is! PluginEffect) return EngineResult.invalid;
    final next = List<TrackEffect>.of(effects)..[index] = _relinked(fx, ref);
    return setMonitorEffects(input: input, effects: next);
  }

  /// Opens the native editor window for lane [lane]'s plugin chain entry
  /// [index] (umbrella D-WIN). Returns [EngineResult.invalid] when no plugin is
  /// loaded there.
  EngineResult openLanePluginEditor({
    required int channel,
    required int lane,
    required int index,
  }) {
    final handle = _laneSlots[(channel, lane, index)];
    if (handle == null) return EngineResult.invalid;
    return _engine.pluginEditorOpen(handle).toRepo;
  }

  /// Force-closes lane [lane] chain entry [index]'s editor window, then does a
  /// final read-back of its parameters so the editor's last state lands in the
  /// model (D-SYNC; the plugin is the source of truth on conflict).
  EngineResult closeLanePluginEditor({
    required int channel,
    required int lane,
    required int index,
  }) {
    final handle = _laneSlots[(channel, lane, index)];
    if (handle == null) return EngineResult.invalid;
    final result = _engine.pluginEditorClose(handle);
    refreshLanePluginParams(channel: channel, lane: lane, index: index);
    return result.toRepo;
  }

  /// Whether lane [lane] chain entry [index]'s plugin editor window is still
  /// open natively — false once the user closes the OS window, so the bloc's
  /// sync poll can self-terminate.
  bool isLanePluginEditorOpen({
    required int channel,
    required int lane,
    required int index,
  }) {
    final handle = _laneSlots[(channel, lane, index)];
    return handle != null && _engine.pluginEditorIsOpen(handle);
  }

  /// Reads the live values of lane [lane] chain entry [index]'s user-visible
  /// plugin params back into the model (D-SYNC inbound mirror). Returns whether
  /// anything changed — the bloc's ≤10 Hz editor poll calls this and re-emits
  /// only on a change. A no-op when the entry is not a loaded plugin.
  bool refreshLanePluginParams({
    required int channel,
    required int lane,
    required int index,
  }) {
    final effects = _laneEffects[(channel, lane)];
    if (effects == null || index < 0 || index >= effects.length) return false;
    final fx = effects[index];
    if (fx is! PluginEffect) return false;
    if (_fxTargetPending(FxOwner.lane, channel, lane)) return false;
    final handle = _laneSlots[(channel, lane, index)];
    if (handle == null) return false;
    final updated = _readBackParams(fx, handle);
    if (updated == null) return false;
    final key = (channel, lane);
    final next = List<TrackEffect>.of(effects)..[index] = updated;
    // A take playing what was heard (#1713): the first read of values its
    // copy did not name changes no sound, so it is not an edit.
    if (_lanePrinted.containsKey(key) &&
        _printMatches(key, effects) &&
        updated.paramValues.entries.every(
          (e) => (fx.paramValues[e.key] ?? e.value) == e.value,
        )) {
      _lanePrinted[key] = next;
    }
    _laneEffects[key] = next;
    _reproject();
    return true;
  }

  /// Reads every param of [fx] the user can SEE from its loaded [handle];
  /// returns a copy with the changed values, or null if nothing moved. Shared
  /// by the lane and monitor read-back paths.
  ///
  /// Not `isUserVisible` — that is `isAutomatable && !isHidden`, and a
  /// parameter can be shown without being automatable: a mode selector, a
  /// gain-reduction meter. The console draws those (read-only), and a drawn
  /// value that is never read back is frozen at the plugin's default forever
  /// — a live-looking number guaranteed to be wrong, including right after
  /// the user has changed it in the plugin's own window.
  ///
  /// The plugin is the source of truth (D-SYNC), so a value the plugin reports
  /// overwrites the model. One known transient: an in-app knob set is RT-queued
  /// and applies on the next process block, so a poll that ticks in that window
  /// reads the pre-change value and briefly snaps the knob back. Editor and
  /// in-app knobs are rarely driven at once, so this is accepted for now.
  PluginEffect? _readBackParams(PluginEffect fx, PluginSlotHandle handle) {
    final values = Map<int, double>.of(fx.paramValues);
    var changed = false;
    for (final p in fx.params) {
      if (p.isHidden) continue;
      final live = _engine.pluginParamGet(handle, p.id);
      // See [_bindPluginSlot]: a non-finite reading cannot be persisted, and
      // taking one poisons every later write of this chain.
      if (!live.isFinite) continue;
      if (values[p.id] != live) {
        values[p.id] = live;
        changed = true;
      }
    }
    return changed ? fx.copyWith(paramValues: values) : null;
  }

  /// Lane [lane] of track [channel]'s remembered effect chain (empty if none),
  /// in processing order.
  List<TrackEffect> laneEffects(int channel, int lane) =>
      List<TrackEffect>.unmodifiable(_laneEffects[(channel, lane)] ?? const []);

  /// Pushes lane [lane] of track [channel]'s remembered chain to the engine:
  /// each entry's type (which seeds default params), then its parameter values,
  /// then the active count. Called on (re)start and after a structural edit.
  EngineResult _applyLaneEffects(int channel, int lane) {
    final submitted = _submitFxRecipe(
      owner: FxOwner.lane,
      channel: channel,
      lane: lane,
      effects: _laneEffects[(channel, lane)] ?? const [],
      enabled: _laneChainEnabled[(channel, lane)] ?? true,
      allowUnavailable: true,
    );
    if (!submitted.result.isOk) return submitted.result;
    if (submitted.effects.isEmpty) {
      _laneEffects.remove((channel, lane));
    } else {
      _laneEffects[(channel, lane)] = submitted.effects;
    }
    _laneSlots.removeWhere((key, _) => key.$1 == channel && key.$2 == lane);
    for (var i = 0; i < submitted.effects.length; i++) {
      final id = submitted.effects[i].slotId;
      final handle = id == null ? null : submitted.handles[id];
      if (handle != null) _laneSlots[(channel, lane, i)] = handle;
    }
    _reproject();
    return submitted.result;
  }

  /// Reconciles a freshly-loaded plugin [handle] with its chain entry [fx]:
  /// enumerates the plugin's live parameter surface into [PluginEffect.params]
  /// and replays each persisted value in [PluginEffect.paramValues] through the
  /// RT param queue. A `null` handle (load failed / engine stopped) clears the
  /// stale metadata so the card renders the unresolved state.
  PluginEffect _bindPluginSlot(
    PluginSlotHandle? handle,
    PluginEffect fx, {
    bool prepared = false,
  }) {
    if (handle == null) {
      // The plugin failed to load on the running engine — flag the D-MISS
      // placeholder, preserving ref + state for relink (never a silent `none`).
      // A failed load whose id IS in the scan catalog means the plugin is
      // installed but rejected (instrument / multi-bus — D-BUS), as opposed to
      // simply missing; the card shows the right message. On a cold start the
      // catalog is still empty, so this reads as a plain unavailable — which
      // [_recoverUnavailablePlugins] catches, flips to "loading…", and rebinds
      // once its scan lands (F5); clearing `loading` here keeps that transition
      // one-way per apply.
      final installed = _descriptorFor(fx.ref.id) != null;
      return fx.copyWith(
        params: const [],
        unavailable: true,
        unsupported: installed,
        loading: false,
      );
    }
    // Restore the captured opaque state first (D-P1 frozen instance) — a
    // corrupt blob is ignored, never fatal (D-MISS) — then replay the user's
    // param tweaks on top.
    if (fx.state.isNotEmpty) {
      try {
        final result = _engine.pluginStateSet(handle, base64Decode(fx.state));
        if (prepared && !result.isOk) {
          throw _FxPreparationRefused(result.toRepo);
        }
      } on FormatException {
        // Corrupt blob: leave the plugin at its default state.
      }
    }
    final infos = _enrichParamLabels(
      handle,
      _engine.pluginParamInfos(handle).map(pluginParamInfoFromEngine).toList(),
    );
    // Everything except what the plugin SAYS the host may not set.
    // `paramValues` holds every parameter the console reads back, and
    // replaying one the host does not own writes a stale reading into the
    // plugin's own storage, or overrides with a captured value what the state
    // blob just restored.
    //
    // Stated as what to SKIP rather than what to keep: a plugin can enumerate
    // no parameters at all — a VST3 whose edit controller failed to
    // instantiate, a CLAP with no params extension — and a keep-list built
    // from that is empty, which would silently discard every saved value on
    // each engine start. No flags is no evidence, and no evidence is not a
    // refusal.
    final unwritable = {
      for (final info in infos)
        if (!info.isAutomatable || info.isReadOnly) info.id,
    };
    for (final entry in fx.paramValues.entries) {
      if (unwritable.contains(entry.key)) continue;
      final result = prepared
          ? _engine.preparePluginParam(handle, entry.key, entry.value)
          : _engine.pluginParamSet(handle, entry.key, entry.value);
      if (prepared && !result.isOk) throw _FxPreparationRefused(result.toRepo);
    }
    // And read back the drawn parameters the replay did NOT write, so a value
    // the console shows is true as of load. The refresh polls run only while
    // the plugin's own window is open — on the appliance, never — so without
    // this a drawn setting is whatever was last persisted, which is not what
    // the plugin is at once its state blob has been restored on top.
    //
    // ONLY the ones not just written. A param set is RT-queued and drained at
    // the next process block, while this read is synchronous and immediate:
    // read one back here and it still answers with its pre-replay value,
    // which would then overwrite the user's saved setting with the plugin's
    // default — and permanently on VST3, whose controller is never told what
    // the host set.
    final values = Map<int, double>.of(fx.paramValues);
    for (final info in infos) {
      if (info.isHidden || !unwritable.contains(info.id)) continue;
      final live = _engine.pluginParamGet(handle, info.id);
      // Finite only. A dB meter reads `-inf` at silence, which is ordinary
      // plugin behaviour and which the hosts pass through unclamped — and
      // `jsonEncode` throws on it, so a chain carrying one could never be
      // persisted again. That throw escapes from inside the bloc's own push,
      // so the failure is not this value: it is every later edit of the chain
      // going unsaved.
      if (live.isFinite) values[info.id] = live;
    }
    final descriptor = _descriptorFor(fx.ref.id);
    // The installed version differs from what the take saved (same id, new
    // version) — the plugin still loaded, but note the drift (D-MISS). Drift is
    // only detectable once the catalog has the descriptor, so a false flag here
    // means "no drift OR not yet scanned", never a hard "versions match".
    final versionDrift =
        descriptor != null &&
        fx.ref.version != 0 &&
        descriptor.version != 0 &&
        descriptor.version != fx.ref.version;
    return fx.copyWith(
      params: infos,
      paramValues: values,
      name: descriptor?.name ?? fx.name,
      unavailable: false,
      unsupported: false,
      versionChanged: versionDrift,
      loading: false,
    );
  }

  /// The scanned descriptor for plugin [id], or null when the catalog hasn't
  /// seen it (not yet scanned, or uninstalled).
  PluginDescriptor? _descriptorFor(String id) {
    // A failed-to-scan descriptor carries an EMPTY id and the offending
    // FILE's name, so an entry whose id decoded to nothing would match one
    // and take a broken bundle's filename as its display name.
    if (id.isEmpty) return null;
    for (final d in pluginCatalog.descriptors) {
      if (d.id == id) return d;
    }
    return null;
  }

  /// A discrete param with more steps than this stays a knob rather than
  /// becoming a dropdown — enumerating every step of, say, a 128-value param
  /// would be a wall of menu items, not a usable control.
  static const int _maxEnumSteps = 24;

  /// Enriches each small discrete param in [infos] with its per-step display
  /// labels (so the UI can render a switch / dropdown), by asking the plugin to
  /// format every step value. A param whose steps don't all resolve to text is
  /// left bare (it falls back to a knob). Continuous params are untouched.
  List<PluginParamInfo> _enrichParamLabels(
    PluginSlotHandle handle,
    List<PluginParamInfo> infos,
  ) => [
    for (final p in infos)
      if (p.stepCount >= 1 && p.stepCount <= _maxEnumSteps)
        _withStepLabels(handle, p)
      else
        p,
  ];

  PluginParamInfo _withStepLabels(PluginSlotHandle handle, PluginParamInfo p) {
    final labels = <String>[];
    for (var k = 0; k <= p.stepCount; k++) {
      final value = p.min + (p.max - p.min) * k / p.stepCount;
      final text = _engine.pluginParamValueText(handle, p.id, value);
      if (text == null || text.isEmpty) return p; // incomplete -> keep the knob
      labels.add(text);
    }
    return p.withValueTexts(labels);
  }

  /// The plugin's own display string for lane [lane] chain entry [index]'s
  /// parameter [paramId] at the plain [value] (e.g. `-6.0 dB`), or null when no
  /// plugin is loaded there or it offers no text. Drives live knob readouts.
  String? lanePluginParamText({
    required int channel,
    required int lane,
    required int index,
    required int paramId,
    required double value,
  }) {
    final handle = _laneSlots[(channel, lane, index)];
    if (handle == null) return null;
    return _engine.pluginParamValueText(handle, paramId, value);
  }

  /// Like [lanePluginParamText] for monitor [input]'s chain entry [index].
  String? monitorPluginParamText({
    required int input,
    required int index,
    required int paramId,
    required double value,
  }) {
    final handle = _monitorSlots[(input, index)];
    if (handle == null) return null;
    return _engine.pluginParamValueText(handle, paramId, value);
  }

  // ---- Track-stage (stereo bus) and output destination chains ----
  //
  // Every stage now submits the same complete recipe; the engine prepares
  // hosted plugins at lane, track, monitor and output targets alike.

  /// Replaces track [channel]'s Track-stage (stereo bus) chain with [effects]
  /// (clamped to [kTrackEffectMax]). Empty == the engine's bit-identical
  /// per-lane routing path. Remembered and re-applied on every (re)start.
  EngineResult setTrackEffects({
    required int channel,
    required List<TrackEffect> effects,
    bool? chainEnabled,
    bool allowUnavailable = false,
  }) {
    final submitted = _submitFxRecipe(
      owner: FxOwner.track,
      channel: channel,
      effects: _clampAndMint(effects),
      enabled: chainEnabled ?? _trackChainEnabled[channel] ?? true,
      allowUnavailable: allowUnavailable,
    );
    if (!submitted.result.isOk) return submitted.result;
    if (chainEnabled != null) {
      if (chainEnabled) {
        _trackChainEnabled.remove(channel);
      } else {
        _trackChainEnabled[channel] = false;
      }
    }
    if (submitted.effects.isEmpty) {
      _trackEffects.remove(channel);
    } else {
      _trackEffects[channel] = submitted.effects;
    }
    _reproject();
    if (_intendRunning) _recoverUnavailablePlugins();
    return submitted.result;
  }

  /// Track [channel]'s remembered Track-stage chain (empty if none), in
  /// processing order.
  List<TrackEffect> trackEffects(int channel) =>
      List<TrackEffect>.unmodifiable(_trackEffects[channel] ?? const []);

  /// Replaces the output destination chain with [effects] (clamped to
  /// [kTrackEffectMax]). Empty == bit-identical output. Remembered and
  /// re-applied on every (re)start.
  EngineResult setOutputEffects({
    required int bus,
    required List<TrackEffect> effects,
    bool? chainEnabled,
    bool allowUnavailable = false,
  }) {
    if (bus < 0 || bus >= kMaxOutputBuses) return EngineResult.invalid;
    // An output chain's stage is fixed after its mix, so the accepted design
    // omits the Pre/Post control here and states that output chains always
    // resolve to Post. Forcing it at the write boundary makes that a stored
    // fact rather than a convention the surfaces have to remember: a chain
    // pasted or restored from a destination that DID carry Pre entries lands
    // wholly Post, and the engine is never told a Pre count it cannot honour.
    final submitted = _submitFxRecipe(
      owner: FxOwner.output,
      channel: bus,
      effects: _clampAndMint([
        for (final fx in effects) _placed(fx, FxPlacement.post),
      ]),
      enabled: chainEnabled ?? outputChainEnabled(bus),
      allowUnavailable: allowUnavailable,
    );
    if (!submitted.result.isOk) return submitted.result;
    if (chainEnabled != null) {
      if (chainEnabled) {
        _outputChainEnabled.remove(bus);
      } else {
        _outputChainEnabled[bus] = false;
      }
    }
    if (submitted.effects.isEmpty) {
      _outputEffects.remove(bus);
    } else {
      _outputEffects[bus] = submitted.effects;
    }
    _reproject();
    if (_intendRunning) _recoverUnavailablePlugins();
    return submitted.result;
  }

  /// The destination chain (empty if none), in processing order.
  List<TrackEffect> outputEffects(int bus) =>
      List<TrackEffect>.unmodifiable(_outputEffects[bus] ?? const []);

  /// Pushes track [channel]'s remembered Track-stage chain to the engine —
  /// the bus twin of [_applyLaneEffects]: each entry's type + params, its
  /// per-slot enabled bit (every slot, every apply — R16), then the count.
  EngineResult _applyTrackEffects(int channel) {
    final submitted = _submitFxRecipe(
      owner: FxOwner.track,
      channel: channel,
      effects: _trackEffects[channel] ?? const [],
      enabled: _trackChainEnabled[channel] ?? true,
      allowUnavailable: true,
    );
    if (submitted.result.isOk) {
      if (submitted.effects.isEmpty) {
        _trackEffects.remove(channel);
      } else {
        _trackEffects[channel] = submitted.effects;
      }
      _reproject();
    }
    return submitted.result;
  }

  /// Sets built-in parameter [param] of entry [index] of track [channel]'s
  /// Track-stage chain — the bus twin of [setLaneEffectParam].
  ///
  /// Granular ON PURPOSE: the whole-chain [setTrackEffects] path re-pushes
  /// every slot's TYPE, and `LE_CMD_SET_TRACK_FX` unconditionally resets that
  /// slot's DSP state on the audio thread. Routing a knob through it would
  /// clear every reverb tail and delay line on the bus at pointer-move rate.
  /// This writes the cached entry and pokes the one parameter, which is a
  /// direct atomic store with no ring command and no reset.
  EngineResult setTrackEffectParam({
    required int channel,
    required int index,
    required int param,
    required double value,
  }) {
    final effects = _trackEffects[channel];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final fx = effects[index];
    if (fx is! BuiltInEffect) return EngineResult.invalid;
    if (param < 0 || param >= fx.type.params.length) {
      return EngineResult.invalid;
    }
    final writes = fxEntryWrites(fx, param, value);
    final next = List<TrackEffect>.of(effects)
      ..[index] = fxEntryWithSettings(fx, writes);
    if (_intendRunning) {
      _fitSetting(FxAddress(stage: FxStage.track, index: channel), next, index);
      for (final MapEntry(key: param, :value) in writes.entries) {
        final result = _engine.setTrackFxParam(
          channel: channel,
          index: index,
          param: param,
          value: value,
        );
        if (!result.isOk) return result.toRepo;
      }
    }
    // A fresh list instance, not an in-place edit — see [setLaneEffectParam].
    _trackEffects[channel] = next;
    _reproject();
    return EngineResult.ok;
  }

  /// Sets hosted-plugin parameter [paramId] of entry [index] of track
  /// [channel]'s Track-stage chain to the plain [value] — the bus twin of
  /// [setLanePluginParam].
  ///
  /// Granular for the same reason as [setTrackEffectParam]: the whole-chain
  /// [setTrackEffects] path re-pushes every slot's TYPE, and
  /// `LE_CMD_SET_TRACK_FX` resets that slot's DSP on the audio thread — so a
  /// plugin knob routed through it would clear the reverb tails and delay
  /// lines of the BUILT-INS sharing the bus, at pointer-move rate.
  ///
  /// Sends the live parameter to the hosted Track-stage instance, then
  /// remembers it only if the engine accepts the value.
  EngineResult setTrackPluginParam({
    required int channel,
    required int index,
    required int paramId,
    required double value,
  }) {
    final effects = _trackEffects[channel];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final fx = effects[index];
    if (fx is! PluginEffect) return EngineResult.invalid;
    if (_intendRunning) {
      final id = fx.slotId;
      final handle = id == null
          ? null
          : _fxSlots[(FxOwner.track, channel, 0)]?[id];
      if (handle == null) return EngineResult.invalid;
      final result = _engine.pluginParamSet(handle, paramId, value);
      if (!result.isOk) return result.toRepo;
    }
    final values = Map<int, double>.of(fx.paramValues)..[paramId] = value;
    // A fresh list instance, not an in-place edit — see [setLaneEffectParam].
    _trackEffects[channel] = List<TrackEffect>.of(effects)
      ..[index] = fx.copyWith(paramValues: values);
    _reproject();
    return EngineResult.ok;
  }

  /// Sets built-in parameter [param] of output destination entry [index] (see
  /// [setTrackEffectParam] for why this is granular).
  EngineResult setOutputEffectParam({
    required int bus,
    required int index,
    required int param,
    required double value,
  }) {
    final effects = _outputEffects[bus];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final fx = effects[index];
    if (fx is! BuiltInEffect) return EngineResult.invalid;
    if (param < 0 || param >= fx.type.params.length) {
      return EngineResult.invalid;
    }
    final writes = fxEntryWrites(fx, param, value);
    final next = List<TrackEffect>.of(effects)
      ..[index] = fxEntryWithSettings(fx, writes);
    if (_intendRunning) {
      _fitSetting(FxAddress(stage: FxStage.output, index: bus), next, index);
      for (final MapEntry(key: param, :value) in writes.entries) {
        final result = _engine.setOutputFxParam(
          bus: bus,
          index: index,
          param: param,
          value: value,
        );
        if (!result.isOk) return result.toRepo;
      }
    }
    _outputEffects[bus] = next;
    _reproject();
    return EngineResult.ok;
  }

  /// Sets hosted-plugin parameter [paramId] of output destination entry [index]
  /// (see [setTrackPluginParam] for why this is granular).
  EngineResult setOutputPluginParam({
    required int bus,
    required int index,
    required int paramId,
    required double value,
  }) {
    final effects = _outputEffects[bus];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final fx = effects[index];
    if (fx is! PluginEffect) return EngineResult.invalid;
    if (_intendRunning) {
      final id = fx.slotId;
      final handle = id == null
          ? null
          : _fxSlots[(FxOwner.output, bus, 0)]?[id];
      if (handle == null) return EngineResult.invalid;
      final result = _engine.pluginParamSet(handle, paramId, value);
      if (!result.isOk) return result.toRepo;
    }
    final values = Map<int, double>.of(fx.paramValues)..[paramId] = value;
    _outputEffects[bus] = List<TrackEffect>.of(effects)
      ..[index] = fx.copyWith(paramValues: values);
    _reproject();
    return EngineResult.ok;
  }

  /// Pushes the remembered output destination chain to the engine (see
  /// [_applyTrackEffects]).
  EngineResult _applyOutputEffects(int bus) {
    final submitted = _submitFxRecipe(
      owner: FxOwner.output,
      channel: bus,
      effects: outputEffects(bus),
      enabled: outputChainEnabled(bus),
      allowUnavailable: true,
    );
    if (submitted.result.isOk) {
      if (submitted.effects.isEmpty) {
        _outputEffects.remove(bus);
      } else {
        _outputEffects[bus] = submitted.effects;
      }
      _reproject();
    }
    return submitted.result;
  }

  /// Replaces the All tracks recorded-mix chain with [effects] (clamped to
  /// [kTrackEffectMax]). Empty == the tracks route straight to their outputs,
  /// bit-identically. Remembered and re-applied on every (re)start.
  ///
  /// Wholly Post, like an output chain: this stage processes a sum computed
  /// live from the tracks, so it has no dry original to print a Pre entry
  /// from.
  EngineResult setAllTracksEffects({
    required List<TrackEffect> effects,
    bool? chainEnabled,
    bool allowUnavailable = false,
  }) {
    final submitted = _submitFxRecipe(
      owner: FxOwner.allTracks,
      effects: _clampAndMint([
        for (final fx in effects) _placed(fx, FxPlacement.post),
      ]),
      enabled: chainEnabled ?? _allTracksChainEnabled,
      allowUnavailable: allowUnavailable,
    );
    if (!submitted.result.isOk) return submitted.result;
    if (chainEnabled != null) _allTracksChainEnabled = chainEnabled;
    _allTracksEffects = submitted.effects;
    if (_intendRunning) _recoverUnavailablePlugins();
    // As setOutputEffects does: the projected state carries the chain.
    _reproject();
    return submitted.result;
  }

  /// The remembered All tracks chain (empty if none), in processing order.
  List<TrackEffect> get allTracksEffects =>
      List<TrackEffect>.unmodifiable(_allTracksEffects);

  /// Whether the All tracks chain is engaged as a whole (R15).
  bool get allTracksChainEnabled => _allTracksChainEnabled;

  /// The All tracks chain as a persisted envelope.
  FxChainEnvelope allTracksChainEnvelope() => FxChainEnvelope(
    chainEnabled: _allTracksChainEnabled,
    entries: _allTracksEffects,
  );

  /// Sets parameter [param] of All tracks chain entry [index] to [value]
  /// (`0..1`) without resetting DSP state.
  EngineResult setAllTracksEffectParam({
    required int index,
    required int param,
    required double value,
  }) {
    if (index < 0 || index >= _allTracksEffects.length) {
      return EngineResult.invalid;
    }
    final fx = _allTracksEffects[index];
    if (fx is! BuiltInEffect) return EngineResult.invalid;
    if (param < 0 || param >= fx.type.params.length) {
      return EngineResult.invalid;
    }
    final writes = fxEntryWrites(fx, param, value);
    final next = List<TrackEffect>.of(_allTracksEffects)
      ..[index] = fxEntryWithSettings(fx, writes);
    if (_intendRunning) {
      _fitSetting(const FxAddress(stage: FxStage.allTracks), next, index);
      for (final MapEntry(key: param, :value) in writes.entries) {
        final result = _engine.setAllTracksFxParam(
          index: index,
          param: param,
          value: value,
        );
        if (!result.isOk) return result.toRepo;
      }
    }
    _allTracksEffects = next;
    return EngineResult.ok;
  }

  /// Enables/disables All tracks chain entry [index].
  EngineResult setAllTracksEffectEnabled({
    required int index,
    required bool enabled,
  }) {
    if (index < 0 || index >= _allTracksEffects.length) {
      return EngineResult.invalid;
    }
    final next = _withEnabled(_allTracksEffects[index], enabled);
    final chain = List<TrackEffect>.of(_allTracksEffects)..[index] = next;
    if (_intendRunning) {
      _fitNotes(replaced: {const FxAddress(stage: FxStage.allTracks): chain});
      final result = _engine.setAllTracksFxEnabled(
        index: index,
        enabled: next.effectiveEnabled,
      );
      if (!result.isOk) return result.toRepo;
    }
    _allTracksEffects = chain;
    return EngineResult.ok;
  }

  /// Enables/disables the whole All tracks chain, leaving the per-entry flags
  /// intact.
  EngineResult setAllTracksChainEnabled({required bool enabled}) {
    const address = FxAddress(stage: FxStage.allTracks);
    final released = _fxReleaseFor(address, enabled: enabled);
    if (released != null) return released;
    if (_intendRunning) {
      final result = _engine.setAllTracksFxChainEnabled(enabled: enabled);
      if (!result.isOk) return result.toRepo;
    }
    _fxReleaseAfter(address, enabled: enabled);
    _allTracksChainEnabled = enabled;
    // The projected state carries the flag (allTracksChain), and the Effects
    // page reads it from there.
    _reproject();
    return EngineResult.ok;
  }

  /// The All tracks chain's fingerprint, for divergence detection.
  int allTracksFxChainFingerprint() => fxChainFingerprint(
    _allTracksEffects,
    chainEnabled: _allTracksChainEnabled,
  );

  /// Pushes the remembered All tracks chain to the engine — the master twin:
  /// each entry's type + params, the count, then every per-slot enabled bit
  /// (R16 ordering, see [_applyLaneEffects]).
  EngineResult _applyAllTracksEffects() {
    final submitted = _submitFxRecipe(
      owner: FxOwner.allTracks,
      effects: _allTracksEffects,
      enabled: _allTracksChainEnabled,
      allowUnavailable: true,
    );
    if (submitted.result.isOk) _allTracksEffects = submitted.effects;
    return submitted.result;
  }

  /// Sets the channel handling and level of the entry with [slotId] on lane
  /// [lane] of track [channel] (slice 3e).
  ///
  /// By identity, not index, for the same reason the placement setters are:
  /// these are per-instance settings, and an index is what a reorder or a
  /// placement move changes. Returns [EngineResult.invalid] when no entry on
  /// that chain carries [slotId].
  EngineResult setLaneEffectChannels({
    required int channel,
    required int lane,
    required String slotId,
    required FxChannels channels,
  }) {
    final effects = _laneEffects[(channel, lane)];
    if (effects == null) return EngineResult.invalid;
    final index = effects.indexWhere((fx) => fx.slotId == slotId);
    if (index < 0) return EngineResult.invalid;
    return setLaneEffects(
      channel: channel,
      lane: lane,
      effects: List<TrackEffect>.of(effects)
        ..[index] = _withChannels(effects[index], channels),
    );
  }

  /// Sets the channel handling and level of the entry with [slotId] on
  /// monitor [input]'s chain — see [setLaneEffectChannels].
  EngineResult setMonitorEffectChannels({
    required int input,
    required String slotId,
    required FxChannels channels,
  }) {
    final effects = _monitorEffects[input];
    if (effects == null) return EngineResult.invalid;
    final index = effects.indexWhere((fx) => fx.slotId == slotId);
    if (index < 0) return EngineResult.invalid;
    return setMonitorEffects(
      input: input,
      effects: List<TrackEffect>.of(effects)
        ..[index] = _withChannels(effects[index], channels),
    );
  }

  // ---- per-slot + per-chain enable, all four stages (R15/R16) ----
  //
  // Every setter updates the cache and calls the engine's direct-atomic
  // enable bindings in the same call, so `cache == engine` always holds. The
  // bindings work while stopped (no ring command), so unlike the chain
  // setters these do NOT gate on the engine running — the flag lands
  // immediately and a later (re)start replays it.

  /// Enables/disables entry [index] of lane [lane] of track [channel]'s chain
  /// without losing its type or parameters (click-free ramp engine-side).
  EngineResult setLaneEffectEnabled({
    required int channel,
    required int lane,
    required int index,
    required bool enabled,
  }) {
    final effects = _laneEffects[(channel, lane)];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final next = _withEnabled(effects[index], enabled);
    final chain = List<TrackEffect>.of(effects)..[index] = next;
    if (_intendRunning) {
      _fitNotes(
        replaced: {
          FxAddress(stage: FxStage.loop, index: channel, lane: lane): chain,
        },
      );
      final result = _engine.setLaneFxEnabled(
        channel: channel,
        lane: lane,
        index: index,
        enabled: next.effectiveEnabled,
      );
      if (!result.isOk) return result.toRepo;
    }
    _laneEffects[(channel, lane)] = chain;
    _reproject();
    return EngineResult.ok;
  }

  // ---- per-instance placement, the three switchable stages (slice 3e) ----
  //
  // Placement rides the ENTRY, not the [FxAddress], so a move preserves every
  // binding that names the instance — bindings persist the address plus the
  // slot id, and neither changes. Each setter names the instance by slot id
  // for the same reason: an index would be the one thing the move invalidates.
  //
  // A live input, a recorded part and a whole track have a switchable
  // placement. An output chain and the All-tracks recorded mix do not: they
  // process every source routed to them, which is not a fixed combination the
  // engine can render, so their stage is fixed after their own mix and their
  // write boundary forces Post.
  //
  // A whole track's Pre run is rendered over the COMBINATION of its parts —
  // each part's own printed material at its level, mute and pan, summed —
  // which the engine can build from originals. It renders only while every
  // part's chain is wholly Pre; a part carrying a Post entry keeps the
  // track's Pre run live, sounding the same, because a render would have to
  // bake that Post entry and a baked tail cannot drain past a Stop.

  /// Moves the entry with [slotId] on lane [lane] of track [channel] to
  /// [placement], to the end of that stage's run, keeping its identity,
  /// parameters, enable state and every binding that names it.
  ///
  /// Returns [EngineResult.invalid] when no entry on that chain carries
  /// [slotId]; a move to the placement the entry already has succeeds and
  /// changes nothing, including the stored order.
  EngineResult setLaneEffectPlacement({
    required int channel,
    required int lane,
    required String slotId,
    required FxPlacement placement,
  }) {
    final effects = _laneEffects[(channel, lane)];
    if (effects == null || !effects.any((fx) => fx.slotId == slotId)) {
      return EngineResult.invalid;
    }
    final moved = _withPlacement(effects, slotId, placement);
    if (identical(moved, effects)) return EngineResult.ok;
    return setLaneEffects(channel: channel, lane: lane, effects: moved);
  }

  /// Moves the entry with [slotId] on track [channel]'s Track-stage chain to
  /// [placement] — see [setLaneEffectPlacement].
  ///
  /// A whole track's Pre run processes the combination of its parts as one
  /// signal, which is what makes it different from putting the same effect on
  /// each part: a compressor or a distortion sounds different on a sum than
  /// on the parts separately.
  EngineResult setTrackEffectPlacement({
    required int channel,
    required String slotId,
    required FxPlacement placement,
  }) {
    final effects = _trackEffects[channel];
    if (effects == null || !effects.any((fx) => fx.slotId == slotId)) {
      return EngineResult.invalid;
    }
    final moved = _withPlacement(effects, slotId, placement);
    if (identical(moved, effects)) return EngineResult.ok;
    return setTrackEffects(channel: channel, effects: moved);
  }

  /// Moves the entry with [slotId] on monitor [input]'s chain to [placement]
  /// — see [setLaneEffectPlacement]. A live input's Pre entries are the ones a
  /// take records; its Post entries are copied onto the lane at record and run
  /// after that take's player.
  EngineResult setMonitorEffectPlacement({
    required int input,
    required String slotId,
    required FxPlacement placement,
  }) {
    final effects = _monitorEffects[input];
    if (effects == null || !effects.any((fx) => fx.slotId == slotId)) {
      return EngineResult.invalid;
    }
    final moved = _withPlacement(effects, slotId, placement);
    if (identical(moved, effects)) return EngineResult.ok;
    return setMonitorEffects(input: input, effects: moved);
  }

  /// Enables/disables entry [index] of monitor [input]'s chain. No
  /// `_reproject()`: monitor chains are not part of the projected
  /// [LooperState] (the MonitorCubit owns and emits them).
  EngineResult setMonitorEffectEnabled({
    required int input,
    required int index,
    required bool enabled,
  }) {
    final effects = _monitorEffects[input];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final next = _withEnabled(effects[index], enabled);
    final chain = List<TrackEffect>.of(effects)..[index] = next;
    if (_intendRunning) {
      _fitNotes(
        replaced: {FxAddress(stage: FxStage.input, index: input): chain},
      );
      final result = _onPlayers(
        input,
        (player) => _engine.setMonitorInputFxEnabled(
          input: player,
          index: index,
          enabled: next.effectiveEnabled,
        ),
      );
      if (!result.isOk) return result;
    }
    _monitorEffects[input] = chain;
    _monitorChanged(input);
    return EngineResult.ok;
  }

  /// Enables/disables entry [index] of track [channel]'s Track-stage chain.
  EngineResult setTrackEffectEnabled({
    required int channel,
    required int index,
    required bool enabled,
  }) {
    final effects = _trackEffects[channel];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final next = _withEnabled(effects[index], enabled);
    final chain = List<TrackEffect>.of(effects)..[index] = next;
    if (_intendRunning) {
      _fitNotes(
        replaced: {FxAddress(stage: FxStage.track, index: channel): chain},
      );
      final result = _engine.setTrackFxEnabled(
        channel: channel,
        index: index,
        enabled: next.effectiveEnabled,
      );
      if (!result.isOk) return result.toRepo;
    }
    _trackEffects[channel] = chain;
    _reproject();
    return EngineResult.ok;
  }

  /// Enables/disables entry [index] of the output destination chain.
  EngineResult setOutputEffectEnabled({
    required int bus,
    required int index,
    required bool enabled,
  }) {
    final effects = _outputEffects[bus];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final next = _withEnabled(effects[index], enabled);
    final chain = List<TrackEffect>.of(effects)..[index] = next;
    if (_intendRunning) {
      _fitNotes(
        replaced: {FxAddress(stage: FxStage.output, index: bus): chain},
      );
      final result = _engine.setOutputFxEnabled(
        bus: bus,
        index: index,
        enabled: next.effectiveEnabled,
      );
      if (!result.isOk) return result.toRepo;
    }
    _outputEffects[bus] = chain;
    _reproject();
    return EngineResult.ok;
  }

  /// Switches the rack [rackId] in the chain at [address] on or off as a
  /// whole (#1711), leaving each module's own switch as it is
  /// ([fxWithRackEnabled]).
  ///
  /// The rack's switch lives on its entries (`FxRack.bypassed`) and is saved
  /// with the chain, as each entry's own switch is. The engine has no rack
  /// switch: each module's flag there is its EFFECTIVE state
  /// ([TrackEffect.effectiveEnabled]), written through the same per-entry
  /// atomic stores (with their click-free ramp) the per-effect setters use,
  /// so no DSP state is reset and every engine reader (the callback, the wet
  /// cache, the fingerprints, the performance log) sees the rack's switch
  /// without knowing racks. Only entries whose effective state changes are
  /// written.
  ///
  /// [EngineResult.invalid] when [address] names no chain or the chain holds
  /// no such rack.
  EngineResult setRackEnabled({
    required FxAddress address,
    required String rackId,
    required bool enabled,
  }) {
    // A lane-less Loop address names no chain (A9).
    if (address.stage == FxStage.loop && address.lane == null) {
      return EngineResult.invalid;
    }
    final current = _chainAt(address);
    final next = fxWithRackEnabled(current, rackId, enabled: enabled);
    if (next == null) return EngineResult.invalid;
    if (_intendRunning) {
      _fitNotes(replaced: {address: next});
      final written = <int>[];
      for (var i = 0; i < next.length; i++) {
        final on = next[i].effectiveEnabled;
        if (on == current[i].effectiveEnabled) continue;
        final result = _setEngineEntryEnabled(address, i, enabled: on);
        if (!result.isOk) {
          // Put back what this call already switched, so the engine never
          // holds half a rack switch the repository did not take.
          for (final j in written) {
            _setEngineEntryEnabled(
              address,
              j,
              enabled: current[j].effectiveEnabled,
            );
          }
          return result;
        }
        written.add(i);
      }
    }
    switch (address.stage) {
      case FxStage.input:
        _monitorEffects[address.index] = next;
        _monitorChanged(address.index);
        return EngineResult.ok;
      case FxStage.loop:
        _laneEffects[(address.index, address.lane!)] = next;
      case FxStage.track:
        _trackEffects[address.index] = next;
      case FxStage.allTracks:
        _allTracksEffects = next;
      case FxStage.output:
        _outputEffects[address.index] = next;
    }
    _reproject();
    return EngineResult.ok;
  }

  /// The engine's per-entry flag for entry [index] of the chain at [address].
  EngineResult _setEngineEntryEnabled(
    FxAddress address,
    int index, {
    required bool enabled,
  }) => switch (address.stage) {
    FxStage.input => _onPlayers(
      address.index,
      (player) => _engine.setMonitorInputFxEnabled(
        input: player,
        index: index,
        enabled: enabled,
      ),
    ),
    FxStage.loop =>
      _engine
          .setLaneFxEnabled(
            channel: address.index,
            lane: address.lane!,
            index: index,
            enabled: enabled,
          )
          .toRepo,
    FxStage.track =>
      _engine
          .setTrackFxEnabled(
            channel: address.index,
            index: index,
            enabled: enabled,
          )
          .toRepo,
    FxStage.allTracks =>
      _engine.setAllTracksFxEnabled(index: index, enabled: enabled).toRepo,
    FxStage.output =>
      _engine
          .setOutputFxEnabled(
            bus: address.index,
            index: index,
            enabled: enabled,
          )
          .toRepo,
  };

  /// Enables/disables lane [lane] of track [channel]'s WHOLE chain in one
  /// atomic flip without touching the per-entry flags (R15).
  EngineResult setLaneChainEnabled({
    required int channel,
    required int lane,
    required bool enabled,
  }) {
    final address = FxAddress(stage: FxStage.loop, index: channel, lane: lane);
    final released = _fxReleaseFor(address, enabled: enabled);
    if (released != null) return released;
    if (_intendRunning) {
      final result = _engine.setLaneFxChainEnabled(
        channel: channel,
        lane: lane,
        enabled: enabled,
      );
      if (!result.isOk) return result.toRepo;
    }
    _fxReleaseAfter(address, enabled: enabled);
    if (enabled) {
      _laneChainEnabled.remove((channel, lane)); // absence == enabled
    } else {
      _laneChainEnabled[(channel, lane)] = false;
    }
    _reproject();
    return EngineResult.ok;
  }

  /// Whether lane [lane] of track [channel]'s chain is engaged (remembered
  /// intent; absence == enabled).
  bool laneChainEnabled(int channel, int lane) =>
      _laneChainEnabled[(channel, lane)] ?? true;

  /// Enables/disables monitor [input]'s WHOLE chain in one atomic flip. A
  /// chain-disabled monitor is treated as dry — it also stops being
  /// snapshot-copied onto recording lanes (D-CHAINDIS, R18).
  EngineResult setMonitorChainEnabled({
    required int input,
    required bool enabled,
  }) {
    final address = FxAddress(stage: FxStage.input, index: input);
    final released = _fxReleaseFor(address, enabled: enabled);
    if (released != null) return released;
    if (_intendRunning) {
      final result = _onPlayers(
        input,
        (player) => _engine.setMonitorInputFxChainEnabled(
          input: player,
          enabled: enabled,
        ),
      );
      if (!result.isOk) return result;
    }
    _fxReleaseAfter(address, enabled: enabled);
    if (enabled) {
      _monitorChainEnabled.remove(input);
    } else {
      _monitorChainEnabled[input] = false;
    }
    _monitorChanged(input);
    return EngineResult.ok;
  }

  /// Whether monitor [input]'s chain is engaged (remembered intent).
  bool monitorChainEnabled(int input) => _monitorChainEnabled[input] ?? true;

  /// Enables/disables track [channel]'s WHOLE Track-stage chain. Disabling
  /// yields dry through the bus, NOT a return to per-lane routing (only
  /// emptying the chain does that).
  EngineResult setTrackChainEnabled({
    required int channel,
    required bool enabled,
  }) {
    final address = FxAddress(stage: FxStage.track, index: channel);
    final released = _fxReleaseFor(address, enabled: enabled);
    if (released != null) return released;
    if (_intendRunning) {
      final result = _engine.setTrackFxChainEnabled(
        channel: channel,
        enabled: enabled,
      );
      if (!result.isOk) return result.toRepo;
    }
    _fxReleaseAfter(address, enabled: enabled);
    if (enabled) {
      _trackChainEnabled.remove(channel);
    } else {
      _trackChainEnabled[channel] = false;
    }
    _reproject();
    return EngineResult.ok;
  }

  /// Whether track [channel]'s Track-stage chain is engaged.
  bool trackChainEnabled(int channel) => _trackChainEnabled[channel] ?? true;

  /// Enables/disables the WHOLE output destination chain.
  EngineResult setOutputChainEnabled({
    required int bus,
    required bool enabled,
  }) {
    if (bus < 0 || bus >= kMaxOutputBuses) return EngineResult.invalid;
    final address = FxAddress(stage: FxStage.output, index: bus);
    final released = _fxReleaseFor(address, enabled: enabled);
    if (released != null) return released;
    if (_intendRunning) {
      final result = _engine.setOutputFxChainEnabled(
        bus: bus,
        enabled: enabled,
      );
      if (!result.isOk) return result.toRepo;
    }
    _fxReleaseAfter(address, enabled: enabled);
    if (enabled) {
      _outputChainEnabled.remove(bus);
    } else {
      _outputChainEnabled[bus] = false;
    }
    _reproject();
    return EngineResult.ok;
  }

  /// Whether the output destination chain is engaged.
  bool outputChainEnabled(int bus) => _outputChainEnabled[bus] ?? true;

  /// Sets lane [lane] of track [channel]'s inheritance provenance (R13/A8) —
  /// the boot-restore counterpart of the record-time stamp in
  /// the record-time image, and part 4's detach path (an empty
  /// list clears the marker).
  void setLaneChainMeta({
    required int channel,
    required int lane,
    required List<int> inheritedFrom,
  }) {
    if (inheritedFrom.isEmpty) {
      _laneChainMeta.remove((channel, lane));
    } else {
      _laneChainMeta[(channel, lane)] = List<int>.unmodifiable(inheritedFrom);
    }
    _reproject();
  }

  /// Restores the chain lane [lane] of track [channel]'s take was recorded
  /// through (#1713) as saved: [printed], or the lane's chain as it is when
  /// the save names none (the two were the same). Call after the lane's
  /// chain is restored.
  void restoreLanePrinted({
    required int channel,
    required int lane,
    List<TrackEffect>? printed,
  }) {
    _lanePrinted[(channel, lane)] = List<TrackEffect>.unmodifiable(
      printed ?? laneEffects(channel, lane),
    );
    _reproject();
  }

  /// The chain lane [lane] of track [channel]'s take was recorded through
  /// (#1713), when it is not the lane's chain (the chain was edited, so the
  /// take is re-amped): what [FxChainMeta.printed] persists. Null when the
  /// two are the same, or the lane has none.
  List<TrackEffect>? lanePrintedWhenEdited(int channel, int lane) {
    final key = (channel, lane);
    final printed =
        _lanePrinted[key] ??
        (_laneHeard.contains(key) ? const <TrackEffect>[] : null);
    if (printed == null) return null;
    final chain = _laneEffects[key] ?? const <TrackEffect>[];
    return _preWireOf(chain) == _preWireOf(printed) ? null : printed;
  }

  /// Lane [lane] of track [channel]'s inheritance provenance: the inputs its
  /// chain was copied from at record time, in input order; empty when never
  /// inherited.
  List<int> laneChainInheritedFrom(int channel, int lane) =>
      _laneChainMeta[(channel, lane)] ?? const [];

  /// Flips one entry's enabled flag, dispatching over the sealed hierarchy
  /// (each subtype owns its `copyWith`).
  static TrackEffect _withEnabled(TrackEffect fx, bool enabled) => switch (fx) {
    BuiltInEffect() => fx.copyWith(enabled: enabled),
    PluginEffect() => fx.copyWith(enabled: enabled),
  };

  /// Sets one entry's channel handling, dispatching over the sealed hierarchy.
  static TrackEffect _withChannels(TrackEffect fx, FxChannels channels) =>
      switch (fx) {
        BuiltInEffect() => fx.copyWith(channels: channels),
        PluginEffect() => fx.copyWith(channels: channels),
      };

  /// Sets one entry's placement, dispatching over the sealed hierarchy.
  static TrackEffect _placed(TrackEffect fx, FxPlacement placement) =>
      switch (fx) {
        BuiltInEffect() => fx.copyWith(placement: placement),
        PluginEffect() => fx.copyWith(placement: placement),
      };

  /// The shared write-boundary step of all four chain setters: partitions
  /// [effects] Pre-first, clamps to [kTrackEffectMax] and mints stable slot
  /// ids for any id-less entry, exactly once (A9).
  ///
  /// Partition BEFORE clamp, so an over-long chain loses its trailing Post
  /// entries rather than whichever entries happened to sit last: the engine is
  /// told one boundary index, and a clamp that cut across the partition would
  /// name a Pre count larger than the chain it describes.
  static List<TrackEffect> _clampAndMint(List<TrackEffect> effects) {
    final ordered = partitionByPlacement(effects);
    return withMintedSlotIds(
      ordered.length > kTrackEffectMax
          ? ordered.sublist(0, kTrackEffectMax)
          : ordered,
    );
  }

  /// [effects] as native recipe slots, with the entries as they loaded and
  /// their plugin handles. A plugin equal to its entry in [reusable] keeps its
  /// handle in [reused]; every other one is loaded and added to [prepared],
  /// which the caller discards when the engine refuses the recipe. Throws
  /// [_FxPreparationRefused] when a plugin does not load, unless
  /// [allowUnavailable]. In a [pairCopy], the copy a linked pair's right input
  /// plays, one that will not take its settings counts as not loaded.
  ({
    List<FxRecipeSlot> slots,
    List<TrackEffect> effects,
    Map<String, PluginSlotHandle> handles,
  })
  _buildFxSlots({
    required FxOwner owner,
    required List<TrackEffect> effects,
    required Map<String, PluginEffect> reusable,
    required Map<String, PluginSlotHandle> reused,
    required bool allowUnavailable,
    required List<PluginSlotHandle> prepared,
    bool pairCopy = false,
  }) {
    final handles = <String, PluginSlotHandle>{};
    final loaded = <TrackEffect>[];
    final slots = <FxRecipeSlot>[];
    final edges = fxRackEdges(effects);
    final paths = fxRackPathsToEngine(effects);
    for (final (index, fx) in effects.indexed) {
      if (fx is BuiltInEffect) {
        loaded.add(fx);
        slots.add(
          FxRecipeSlot(
            type: trackEffectTypeToEngine(fx.type),
            params: fx.params,
            enabled: fx.effectiveEnabled,
            channels: fxChannelsToEngine(fx.channels),
            rack: edges[index],
            path: paths[index],
            instance: fxInstanceId(fx.slotId),
          ),
        );
        continue;
      }
      final plugin = fx as PluginEffect;
      if (owner != FxOwner.lane && owner != FxOwner.monitor) {
        // Native hosts plugins only on parts and live inputs. Keep a bus
        // entry as an explicit unsupported placeholder and an inert native
        // slot, so recall never fails the rest of an otherwise valid chain.
        loaded.add(
          plugin.copyWith(
            name: _descriptorFor(plugin.ref.id)?.name ?? plugin.name,
            params: const [],
            unavailable: true,
            unsupported: true,
            loading: false,
          ),
        );
        // Inert, but still in its rack: a rack ending here keeps its
        // output side.
        slots.add(
          FxRecipeSlot(
            type: trackEffectTypeToEngine(TrackEffectType.none),
            enabled: plugin.effectiveEnabled,
            channels: fxChannelsToEngine(plugin.channels),
            rack: edges[index],
            instance: fxInstanceId(plugin.slotId),
          ),
        );
        continue;
      }
      final id = plugin.slotId;
      final previous = id == null ? null : reusable[id];
      final existing =
          previous != null &&
              previous.ref == plugin.ref &&
              previous.state == plugin.state &&
              previous.paramValues.length == plugin.paramValues.length &&
              previous.paramValues.entries.every(
                (entry) => plugin.paramValues[entry.key] == entry.value,
              )
          ? reused[id]
          : null;
      var handle = existing ?? _engine.preparePlugin(pluginId: plugin.ref.id);
      if (handle == null && !allowUnavailable) {
        throw const _FxPreparationRefused(EngineResult.invalid);
      }
      if (handle != null && existing == null) prepared.add(handle);
      PluginEffect bound;
      try {
        bound = existing != null
            ? plugin
            : _bindPluginSlot(handle, plugin, prepared: handle != null);
      } on _FxPreparationRefused {
        // A second instance that will not take the first one's settings is
        // left out, as one that does not load: refused, it would be owed for
        // good.
        if (!pairCopy || handle == null) rethrow;
        prepared.remove(handle);
        _engine.discardPreparedPlugin(handle);
        handle = null;
        bound = _bindPluginSlot(null, plugin);
      }
      loaded.add(bound);
      if (id != null && handle != null) handles[id] = handle;
      slots.add(
        FxRecipeSlot(
          type: trackEffectTypeToEngine(TrackEffectType.none),
          plugin: handle,
          enabled: plugin.effectiveEnabled,
          channels: fxChannelsToEngine(plugin.channels),
          rack: edges[index],
          instance: fxInstanceId(plugin.slotId),
        ),
      );
    }
    return (slots: slots, effects: loaded, handles: handles);
  }

  /// Prepares a complete chain off the audio thread, then submits one native
  /// command. Remembered state is changed by the caller only after admission.
  ({
    EngineResult result,
    List<TrackEffect> effects,
    Map<String, PluginSlotHandle> handles,
  })
  _submitFxRecipe({
    required FxOwner owner,
    required List<TrackEffect> effects,
    required bool enabled,
    bool allowUnavailable = false,
    int channel = 0,
    int lane = 0,
    List<TrackEffect>? replacing,
  }) {
    // Only the copy a linked pair's right input plays replaces a chain that
    // is not the one remembered for its target.
    final pairCopy = replacing != null;
    if (!_intendRunning) {
      return (result: EngineResult.ok, effects: effects, handles: {});
    }
    final key = (owner, channel, lane);
    final pending = _fxPending[key];
    if (pending != null) {
      // Once the engine has taken every command, a recipe that did not apply
      // was dropped, and the chain takes the next one. Read before the
      // revision: the callback may apply it in between.
      final idle = _engine.commandsSettled;
      if (_engine.fxRecipeRevision(
                owner: owner,
                channel: channel,
                lane: lane,
              ) !=
              pending &&
          !idle) {
        return (result: EngineResult.notReady, effects: effects, handles: {});
      }
      _fxPending.remove(key);
    }
    if (_bounceTracks.contains(channel) &&
        (owner == FxOwner.track ||
            owner == FxOwner.lane &&
                !_historyFx.containsKey((channel, lane)))) {
      return (result: EngineResult.notReady, effects: effects, handles: {});
    }
    // R2 (#1515): a restore that would put the rig over budget holds chains
    // off before this recipe goes out. Both of a linked pair are held as
    // their left input.
    final incoming = _fxAddressOf(
      owner,
      owner == FxOwner.monitor ? inputChainSource(channel) : channel,
      lane,
    );
    final fitted = _fitRig(
      incoming: incoming,
      chain: effects,
      incomingOn: enabled,
    );
    final oldHandles = _fxSlots[key] ?? const <String, PluginSlotHandle>{};
    // What the target plays now, whose plugins it keeps.
    final oldEffects =
        replacing ??
        switch (owner) {
          FxOwner.lane =>
            _laneEffects[(channel, lane)] ?? const <TrackEffect>[],
          FxOwner.track => _trackEffects[channel] ?? const <TrackEffect>[],
          FxOwner.monitor => _monitorEffects[channel] ?? const <TrackEffect>[],
          FxOwner.allTracks => _allTracksEffects,
          FxOwner.output => _outputEffects[channel] ?? const <TrackEffect>[],
        };
    final reusable = {
      for (final fx in oldEffects)
        if (fx is PluginEffect && fx.slotId != null) fx.slotId!: fx,
    };
    final prepared = <PluginSlotHandle>[];
    var refusal = EngineResult.invalid;
    try {
      final built = _buildFxSlots(
        owner: owner,
        effects: effects,
        reusable: reusable,
        reused: oldHandles,
        allowUnavailable: allowUnavailable,
        prepared: prepared,
        pairCopy: pairCopy,
      );
      _fxRevision = (_fxRevision + 1) & 0xffffffff;
      if (_fxRevision == 0) _fxRevision = 1;
      refusal = _engine
          .setFxRecipe(
            owner: owner,
            channel: channel,
            lane: lane,
            recipe: FxRecipe(
              slots: built.slots,
              // The live monitor processes its whole chain; a take records its
              // Pre run, and its Post entries run live on the take's lane
              // (#1741).
              preCount: fxPreCount(effects),
              // A chain held off because it did not fit stays off on the engine
              // whatever its saved switch says (#1515).
              enabled: _engineOn(incoming, enabled),
            ),
            revision: _fxRevision,
          )
          .toRepo;
      if (refusal.isOk) {
        _fxPending[key] = _fxRevision;
        _fxSlots[key] = built.handles;
        return (
          result: refusal,
          effects: built.effects,
          handles: built.handles,
        );
      }
    } on _FxPreparationRefused catch (failure) {
      refusal = failure.result;
    } finally {
      if (!refusal.isOk) {
        prepared.forEach(_engine.discardPreparedPlugin);
        _unfitRig(fitted, incoming);
      }
    }
    return (result: refusal, effects: effects, handles: {});
  }

  /// Returns [effects] with the entry whose [TrackEffect.slotId] is [slotId]
  /// moved to [placement], or [effects] unchanged when no entry carries that
  /// id or it is already there.
  ///
  /// The accepted design: an explicit placement change "moves that instance to
  /// the end of the destination stage and preserves its identity, parameters,
  /// channels, enable state and pedal assignment". Removing the entry and
  /// appending it is exactly that — [_clampAndMint]'s stable partition puts
  /// the re-placed entry last within its new stage, and the id rides the entry
  /// so every binding that names it still resolves.
  static List<TrackEffect> _withPlacement(
    List<TrackEffect> effects,
    String slotId,
    FxPlacement placement,
  ) {
    final index = effects.indexWhere((fx) => fx.slotId == slotId);
    if (index < 0 || effects[index].placement == placement) return effects;
    final fx = effects[index];
    final moved = switch (fx) {
      BuiltInEffect() => fx.copyWith(placement: placement),
      PluginEffect() => fx.copyWith(placement: placement),
    };
    return [
      for (var i = 0; i < effects.length; i++)
        if (i != index) effects[i],
      moved,
    ];
  }

  /// Replaces monitor [input]'s effect chain with [effects] (clamped to
  /// [kTrackEffectMax]). An empty chain is the clean (dry) path. Remembered and
  /// re-applied on every (re)start; this is the chain snapshot-copied onto a
  /// lane on record. A structural edit resets the affected entries' DSP state.
  /// For a live parameter tweak use [setMonitorEffectParam].
  EngineResult setMonitorEffects({
    required int input,
    required List<TrackEffect> effects,
    bool? chainEnabled,
    bool allowUnavailable = false,
  }) {
    // Repository write boundary: mint slot ids exactly once (A9), same as
    // [setLaneEffects].
    final result = _landMonitorChain(
      input,
      _clampAndMint(effects),
      chainEnabled: chainEnabled,
      allowUnavailable: allowUnavailable,
    );
    if (!result.isOk) return result;
    _monitorChanged(input);
    // Same cold-start recovery as setLaneEffects: a restored monitor chain
    // whose plugin wasn't yet scanned lands unavailable — rescan and rebind.
    if (_intendRunning) _recoverUnavailablePlugins();
    return result;
  }

  /// The input whose remembered chain [input] plays: itself, or the left of
  /// the linked pair it is the right of.
  int inputChainSource(int input) => inputChainRests(input) ? input - 1 : input;

  /// Whether [input]'s own chain rests, kept but not heard: it is the right
  /// of a linked pair, which plays the left's.
  bool inputChainRests(int input) => _chainPairs.contains(input - 1);

  /// The live inputs that have settings or play a chain, the right of a
  /// linked pair included: [allMonitors] as heard, for a record of what
  /// sounded rather than for a save.
  Map<int, InputMonitor> monitorsAsHeard() {
    final own = allMonitors();
    return {
      for (final input in {
        ...own.keys,
        for (final left in _chainPairs)
          if (own.containsKey(left)) left + 1,
      })
        input: (own[input] ?? InputMonitor(input: input)).copyWith(
          effects: monitorEffects(inputChainSource(input)),
          chainEnabled: monitorChainEnabled(inputChainSource(input)),
        ),
    };
  }

  /// Runs [write] for every input that plays [input]'s remembered chain:
  /// itself, both of a pair for its left, none for a chain at rest. Both of a
  /// pair or neither: one with a recipe in flight or owed refuses first.
  EngineResult _onPlayers(
    int input,
    engine.EngineResult Function(int player) write,
  ) {
    if (inputChainRests(input)) return EngineResult.ok;
    if (_chainPairs.contains(input)) {
      if (_pairChainBusy(input)) return EngineResult.notReady;
      final right = write(input + 1).toRepo;
      if (!right.isOk) return right;
    }
    return write(input).toRepo;
  }

  bool _pairChainBusy(int left) =>
      _chainOwed.contains(left + 1) ||
      _fxTargetPending(FxOwner.monitor, left, 0) ||
      _fxTargetPending(FxOwner.monitor, left + 1, 0);

  /// Sends [effects] to every input that plays [input]'s chain, and remembers
  /// them once the engine took them. A chain at rest is only remembered.
  EngineResult _landMonitorChain(
    int input,
    List<TrackEffect> effects, {
    bool? chainEnabled,
    bool allowUnavailable = false,
  }) {
    var landed = effects;
    final previous = _monitorEffects[input] ?? const [];
    final paired = _chainPairs.contains(input);
    final enabled = chainEnabled ?? monitorChainEnabled(input);
    if (!inputChainRests(input)) {
      if (paired &&
          _intendRunning &&
          _fxTargetPending(FxOwner.monitor, input + 1, 0)) {
        return EngineResult.notReady;
      }
      final submitted = _submitFxRecipe(
        owner: FxOwner.monitor,
        channel: input,
        effects: effects,
        enabled: enabled,
        allowUnavailable: allowUnavailable,
      );
      if (!submitted.result.isOk) return submitted.result;
      _chainOwed.remove(input);
      landed = submitted.effects;
      _monitorSlots.removeWhere((key, _) => key.$1 == input);
      for (var i = 0; i < landed.length; i++) {
        final id = landed[i].slotId;
        final handle = id == null ? null : submitted.handles[id];
        if (handle != null) _monitorSlots[(input, i)] = handle;
      }
    }
    if (chainEnabled != null) {
      if (chainEnabled) {
        _monitorChainEnabled.remove(input);
      } else {
        _monitorChainEnabled[input] = false;
      }
    }
    if (landed.isEmpty) {
      _monitorEffects.remove(input);
    } else {
      _monitorEffects[input] = landed;
    }
    if (paired) _sendPairCopy(input, replacing: previous);
    return EngineResult.ok;
  }

  /// Sends the chain of the pair whose left input is [left] to its right
  /// input, which plays [replacing] now, with plugins of its own. The left
  /// has it already, so a copy the engine does not take now is owed.
  void _sendPairCopy(int left, {List<TrackEffect>? replacing}) {
    if (!_intendRunning) return;
    final at = FxAddress(stage: FxStage.input, index: left);
    final wasHeld = _fxHeld.contains(at);
    final chain = _monitorEffects[left] ?? const <TrackEffect>[];
    final copied = _submitFxRecipe(
      owner: FxOwner.monitor,
      channel: left + 1,
      // A pair just linked: plugins that have been running, as they are now.
      effects: replacing == null ? _withLiveSettings(left) : chain,
      enabled: monitorChainEnabled(left),
      allowUnavailable: true,
      replacing: replacing ?? const [],
    );
    if (!copied.result.isOk) {
      _chainOwed.add(left + 1);
      // Its next copy loads plugins of its own again, at the values of then.
      _fxSlots.remove((FxOwner.monitor, left + 1, 0));
      return;
    }
    // Held to make room for this copy, which went out off: so does the left's.
    if (!wasHeld && _fxHeld.contains(at)) {
      _chainOwed.add(left + 1);
      _pushChainSwitch(at, on: false);
    }
    _chainOwed.remove(left + 1);
    _markPairPlugins(left, copied.effects);
  }

  /// [input]'s chain with each running plugin's own state as it is now. Its
  /// parameters stay as remembered, which is what the app set them to: a
  /// plugin does not report every one it was sent ([_bindPluginSlot]).
  List<TrackEffect> _withLiveSettings(int input) => [
    for (final (index, fx)
        in (_monitorEffects[input] ?? const <TrackEffect>[]).indexed)
      if ((fx, _monitorSlots[(input, index)]) case (
        final PluginEffect plugin,
        final handle?,
      ))
        _withLiveState(plugin, handle)
      else
        fx,
  ];

  PluginEffect _withLiveState(PluginEffect fx, PluginSlotHandle handle) {
    final state = _engine.pluginStateGet(handle);
    return state.isEmpty ? fx : fx.copyWith(state: base64Encode(state));
  }

  /// Marks the plugins of the pair whose left input is [left] that did not
  /// load for its right one, as [copy] says: a pair plays an effect on both
  /// sides or shows that it does not. Without a [copy] (the pair is no longer
  /// linked) the left's stand on their own again.
  void _markPairPlugins(int left, [List<TrackEffect>? copy]) {
    final chain = _monitorEffects[left];
    if (chain == null) return;
    final marked = [...chain];
    var changed = false;
    for (final (index, fx) in chain.indexed) {
      if (fx is! PluginEffect || !_monitorSlots.containsKey((left, index))) {
        continue;
      }
      final other = copy?.elementAtOrNull(index);
      final unavailable = other is PluginEffect && other.unavailable;
      if (fx.unavailable == unavailable) continue;
      marked[index] = fx.copyWith(unavailable: unavailable);
      changed = true;
    }
    if (!changed) return;
    _monitorEffects[left] = marked;
    _monitorChanged(left);
  }

  /// Makes the live chains follow the pairs of [setup]. A right input whose
  /// pair changed gets the chain it plays now.
  void _followPairs(InputSetup setup) {
    final next = setup.pairs.keys.toSet();
    final linked = next.difference(_chainPairs);
    final unlinked = _chainPairs.difference(next);
    if (linked.isEmpty && unlinked.isEmpty) return;
    // What a chain's plugins were set to comes back with it.
    for (final left in linked) {
      final own = _withLiveSettings(left + 1);
      if (own.isNotEmpty) _monitorEffects[left + 1] = own;
    }
    _chainPairs = next;
    unlinked.forEach(_markPairPlugins);
    for (final left in {...linked, ...unlinked}) {
      final at = FxAddress(stage: FxStage.input, index: left + 1);
      _fxHeld.remove(at);
      _fxHoldUnpushed.remove(at);
      // Its plugins go with the chain it played.
      _fxSlots.remove((FxOwner.monitor, left + 1, 0));
      _monitorSlots.removeWhere((key, _) => key.$1 == left + 1);
      if (_intendRunning) _chainOwed.add(left + 1);
    }
    if (!_intendRunning || _fxRestoring) return;
    // An own chain that comes back and does not fit is held itself, rather
    // than have another chain held to make room for it. The tracks' effects
    // heard on their inputs give way before it is (SEG-125).
    final rate = _fxRate;
    final period = _fxPeriod;
    final budget = fxBudgetNs(rate, period: period);
    for (final left in unlinked) {
      final at = FxAddress(stage: FxStage.input, index: left + 1);
      if (_chainAt(at).isEmpty ||
          _fxLoadAt(rate, period, through: const {}) <= budget) {
        continue;
      }
      _fxHeld.add(at);
      if (_chainSwitchAt(at)) _fxHoldNotice = [..._fxHoldNotice, at];
    }
    _pruneFxHoldNotice();
    _fitThrough();
    _pushOwedChains();
  }

  /// Sends the chains [_chainOwed] names, each once its last recipe landed.
  void _pushOwedChains() {
    if (_chainOwed.isEmpty || !_intendRunning) return;
    for (final input in _chainOwed.toList()) {
      if (_fxTargetPending(FxOwner.monitor, input, 0)) continue;
      if (inputChainRests(input)) {
        _sendPairCopy(input - 1);
      } else {
        _applyMonitorEffects(input);
        _recoverUnavailablePlugins();
      }
    }
  }

  /// The right input's own copy of plugin [slotId] of the pair whose left
  /// input is [input], or null when there is none.
  PluginSlotHandle? _pairPluginSlot(int input, String? slotId) {
    if (!_chainPairs.contains(input)) return null;
    final handles = _fxSlots[(FxOwner.monitor, input + 1, 0)];
    return handles == null ? null : handles[slotId];
  }

  /// Sets parameter [param] of monitor [input]'s chain entry [index] to [value]
  /// (`0..1`) without resetting DSP state. Remembered and re-applied on
  /// (re)start. No-op if [index] is out of range for the remembered chain.
  EngineResult setMonitorEffectParam({
    required int input,
    required int index,
    required int param,
    required double value,
  }) {
    final effects = _monitorEffects[input];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final fx = effects[index];
    // Built-in params only — a plugin's parameter surface arrives in part 5.
    if (fx is! BuiltInEffect) return EngineResult.invalid;
    if (param < 0 || param >= fx.type.params.length) {
      return EngineResult.invalid;
    }
    final writes = fxEntryWrites(fx, param, value);
    final next = List<TrackEffect>.of(effects)
      ..[index] = fxEntryWithSettings(fx, writes);
    if (_intendRunning) {
      _fitSetting(FxAddress(stage: FxStage.input, index: input), next, index);
      for (final MapEntry(key: param, :value) in writes.entries) {
        final result = _onPlayers(
          input,
          (player) => _engine.setMonitorInputFxParam(
            input: player,
            index: index,
            param: param,
            value: value,
          ),
        );
        if (!result.isOk) return result;
      }
    }
    // Replace with a fresh list rather than mutating in place — the same
    // invariant as `setLaneEffectParam`. No `_reproject()` here: monitor
    // chains are not part of the projected `LooperState` (the MonitorCubit
    // owns them and emits optimistically), so there is nothing to re-emit.
    _monitorEffects[input] = next;
    // The throttled param announce, not [_monitorChanged]: this is the write
    // that arrives at controller rate, and the structural stream's listeners
    // persist what they read (#605).
    _monitorParamChanged(input);
    return EngineResult.ok;
  }

  /// Sets hosted-plugin parameter [paramId] of monitor [input]'s chain entry
  /// [index] to the plain [value], routing it through the RT param queue and
  /// remembering it on the [PluginEffect]. No `_reproject()`: monitor chains
  /// are not part of the projected `LooperState`. Returns
  /// [EngineResult.invalid] if the entry is not a plugin, or its slot is gone.
  EngineResult setMonitorPluginParam({
    required int input,
    required int index,
    required int paramId,
    required double value,
  }) {
    final effects = _monitorEffects[input];
    if (effects == null || index < 0 || index >= effects.length) {
      return EngineResult.invalid;
    }
    final fx = effects[index];
    if (fx is! PluginEffect) return EngineResult.invalid;
    if (_chainPairs.contains(input)
        ? _pairChainBusy(input)
        : _fxTargetPending(FxOwner.monitor, input, 0)) {
      return EngineResult.notReady;
    }
    if (_intendRunning && !inputChainRests(input)) {
      final handle = _monitorSlots[(input, index)];
      if (handle == null) return EngineResult.invalid;
      final result = _engine.pluginParamSet(handle, paramId, value);
      if (!result.isOk) return result.toRepo;
      final copy = _pairPluginSlot(input, fx.slotId);
      if (copy != null) _engine.pluginParamSet(copy, paramId, value);
    }
    final values = Map<int, double>.of(fx.paramValues)..[paramId] = value;
    _monitorEffects[input] = List<TrackEffect>.of(effects)
      ..[index] = fx.copyWith(paramValues: values);
    return EngineResult.ok;
  }

  /// Opens the native editor window for monitor [input]'s plugin chain entry
  /// [index] (D-WIN). Returns [EngineResult.invalid] when no plugin is loaded.
  EngineResult openMonitorPluginEditor({
    required int input,
    required int index,
  }) {
    final handle = _monitorSlots[(input, index)];
    if (handle == null) return EngineResult.invalid;
    return _engine.pluginEditorOpen(handle).toRepo;
  }

  /// Force-closes monitor [input] chain entry [index]'s editor, then reads back
  /// its params so the editor's final state lands in the model (D-SYNC).
  EngineResult closeMonitorPluginEditor({
    required int input,
    required int index,
  }) {
    final handle = _monitorSlots[(input, index)];
    if (handle == null) return EngineResult.invalid;
    final result = _engine.pluginEditorClose(handle);
    refreshMonitorPluginParams(input: input, index: index);
    // What its window set that is no parameter, on the right input's too.
    final copy = _pairPluginSlot(input, _monitorEffects[input]?[index].slotId);
    if (copy != null) {
      final state = _engine.pluginStateGet(handle);
      if (state.isNotEmpty) _engine.pluginStateSet(copy, state);
    }
    return result.toRepo;
  }

  /// Whether monitor [input] chain entry [index]'s plugin editor window is
  /// still open natively (false once the user closes the OS window).
  bool isMonitorPluginEditorOpen({required int input, required int index}) {
    final handle = _monitorSlots[(input, index)];
    return handle != null && _engine.pluginEditorIsOpen(handle);
  }

  /// Reads monitor [input] chain entry [index]'s live plugin param values back
  /// into the model (D-SYNC). Returns whether anything changed. Monitor chains
  /// are not projected, so no `_reproject()` — the MonitorCubit re-reads
  /// [monitorEffects] to emit.
  bool refreshMonitorPluginParams({required int input, required int index}) {
    final effects = _monitorEffects[input];
    if (effects == null || index < 0 || index >= effects.length) return false;
    final fx = effects[index];
    if (fx is! PluginEffect) return false;
    if (_chainPairs.contains(input)
        ? _pairChainBusy(input)
        : _fxTargetPending(FxOwner.monitor, input, 0)) {
      return false;
    }
    final handle = _monitorSlots[(input, index)];
    if (handle == null) return false;
    final updated = _readBackParams(fx, handle);
    if (updated == null) return false;
    // What its editor changed, on the right input's own plugin too.
    final copy = _pairPluginSlot(input, fx.slotId);
    if (copy != null) {
      for (final param in fx.params) {
        // A reading of the plugin's own, a meter say, is not the host's to set.
        if (!param.isAutomatable || param.isReadOnly) continue;
        final value = updated.paramValues[param.id];
        if (value != null && value != fx.paramValues[param.id]) {
          _engine.pluginParamSet(copy, param.id, value);
        }
      }
    }
    _monitorEffects[input] = List<TrackEffect>.of(effects)..[index] = updated;
    return true;
  }

  /// The running sample rate, or the last config's while the engine reports
  /// none (a device lost, an apply), so the rig's verdict does not move with
  /// the device, or 96 kHz before any: the setting the charges
  /// ([fxCostSetting]) and the budget are taken at.
  int get _fxRate => _fxRateOf(_engine.snapshot());

  int _fxRateOf(EngineSnapshot snapshot) {
    final rate = snapshot.sampleRate;
    if (rate > 0) return rate;
    final last = _lastEngineConfig?.sampleRate ?? 0;
    return last > 0 ? last : kFxBenchRate;
  }

  /// The running block length, or the bench's when the engine is stopped.
  int get _fxPeriod => _fxPeriodOf(_engine.snapshot());

  int _fxPeriodOf(EngineSnapshot snapshot) {
    // A warm-up's budget is its target's (#1533): what is held off then is
    // what the player's own buffer will hold off.
    final target = _warmUpTarget?.bufferFrames ?? 0;
    final frames = target > 0 ? target : snapshot.bufferFrames;
    if (frames > 0) return frames;
    final last = _lastEngineConfig?.bufferFrames ?? 0;
    return last > 0 ? last : kFxBenchPeriod;
  }

  /// What the effects charge the audio thread's worst block ([fxLoadNs]), in
  /// nanoseconds per frame at the running block length: the live inputs'
  /// chains (#1515) and each track's lanes' and own chains (#1729) shared
  /// with the effects workers the engine runs, and All tracks and the
  /// destinations on the callback. A lane counts in full: its print stands
  /// in for its Pre entries only between edits, overdubs, evictions and
  /// renders, and the worst block is the one in between. A lane playing its
  /// take's heard image (#1713) charges its Post entries only: the image
  /// stands for its Pre run (#1741).
  ///
  /// An effect is charged when it runs or a control can make it run (#1723):
  /// its own switch, its rack's and its chain's are each on, or a control
  /// reaches it ([setFxReach]), so a press is never refused. An effect that
  /// is off and that no control reaches charges nothing; switching it on
  /// from the screen is weighed then ([fxGrowthNs]). Switches one control
  /// alternates charge their larger side ([FxReach.states]). A chain switched
  /// off because it did not fit charges nothing, and switching it back on is
  /// weighed ([fxHeldChainFits]).
  int get fxCostNs => _fxLoadAt(_fxRate, _fxPeriod);

  /// How much [fxCostNs] would grow, in nanoseconds per frame, with the
  /// chain at each address of [chains] replaced by its value (an empty one
  /// removes it) and the chain switch at each address of [chainSwitches]
  /// set to its value; negative when it would shrink. What an edit is
  /// weighed by against [fxRoomNs]: one chain for an effects edit or for a
  /// switch the screen turns on, several for a New session template.
  int fxGrowthNs(
    Map<FxAddress, List<TrackEffect>> chains, {
    Map<FxAddress, bool> chainSwitches = const {},
  }) {
    final period = _fxPeriod;
    final rate = _fxRate;
    return _fxLoadAt(rate, period, replaced: chains, switches: chainSwitches) -
        _fxLoadAt(rate, period);
  }

  /// What the rig's controls can turn on (#1723): the console bindings,
  /// MIDI mappings and external switches, as the control layer works them
  /// out. [fxCostNs] reserves room for it.
  FxReach _fxReach = FxReach.none;

  /// Takes what the rig's controls can now turn on ([FxReach]) and charges
  /// for it from now on ([fxCostNs]).
  ///
  /// A new binding that would not fit is refused before it gets here
  /// ([fxReachFits]); a reach that comes in over budget anyway (a session's
  /// bindings) is admitted as a restore is, holding chains off until the
  /// rest fits (R2), and one that shrank brings back what it held off.
  void setFxReach(Iterable<FxControlReach> controls) {
    final next = FxReach(controls);
    if (next == _fxReach) return;
    _fxReach = next;
    if (!_intendRunning) return;
    // Worked out again from nothing: a reach that shrank brings back what
    // it had held off.
    _admitRig(release: true);
    _reproject();
  }

  /// The chains one control's press is writing (#1723), with each chain's
  /// switch: [_fitRig] weighs them as landed, so the side an A/B press
  /// switches on is admitted beside the side it switches off, not on top of
  /// it.
  Map<FxAddress, ({List<TrackEffect> entries, bool on})> _fxPress = const {};

  /// Runs [write], the chain writes of one control's [press], with every
  /// chain of the press weighed as landed ([_fxPress]).
  T fxPress<T>(
    Map<FxAddress, ({List<TrackEffect> entries, bool on})> press,
    T Function() write,
  ) {
    _fxPress = press;
    try {
      return write();
    } finally {
      _fxPress = const {};
    }
  }

  /// Whether the controls [controls] could turn on would fit the effects
  /// budget: what binding a control checks before it is saved (#1723).
  /// Reach that adds no charge always fits.
  bool fxReachFits(Iterable<FxControlReach> controls) {
    final period = _fxPeriod;
    final rate = _fxRate;
    // Without the tracks' effects heard on their inputs: those give way to a
    // new assignment (SEG-125).
    final now = _fxLoadAt(rate, period, through: const {});
    final next = _fxLoadAt(
      rate,
      period,
      reach: FxReach(controls),
      through: const {},
    );
    return next <= now || next <= fxBudgetNs(rate, period: period);
  }

  /// The effects workers the engine runs beside the callback (#1515): 0 on
  /// the desktop, and fewer than asked for when the kernel refused them,
  /// which shows a rig admitted with them as over budget rather than
  /// dropping any effect. While the engine is stopped (a device lost, an
  /// audio-settings apply) the count it asked for, so the rig's verdict does
  /// not flip with the device.
  int _fxWorkers([EngineSnapshot? snapshot]) {
    final workers = _engine.fxWorkersTelemetry();
    final live =
        workers.running > 0 ||
        (_intendRunning && (snapshot ?? _engine.snapshot()).isRunning);
    return live ? workers.running : workers.requested;
  }

  /// [fxLoadNs] for every chain as it is, or with the chains at the
  /// addresses of [replaced] replaced by its values and the chain switches
  /// at the addresses of [switches] set to its values, charging what the
  /// controls [reach] (by default the rig's, [setFxReach]) can turn on. A
  /// chain in [held] (the chains switched off because they did not fit,
  /// unless the caller asks about another set) charges nothing: it uses no
  /// audio-thread time. The chain of each of [pairs] (by default the linked
  /// ones) is charged for both its inputs, and the one resting under it for
  /// none. The waiting takes of the [leaving] tracks count for nothing.
  ///
  /// An effect is charged when its own switch, its rack's and its chain's
  /// are each on or reachable. The switches one control alternates take each
  /// of [FxReach.states] in turn, and the load is the largest.
  ///
  /// [through] is the tracks charged for having their effects heard on the
  /// inputs they record (SEG-125; by default those with the setting on and
  /// room for it): the track's job waits for its inputs' jobs, so the two are
  /// one path ([fxLoadNs]). Only a track whose own chain runs an effect, or
  /// can be made to, makes its inputs wait.
  ///
  /// [workers] is by default what [_fxWorkers] reads now.
  int _fxLoadAt(
    int rate,
    int period, {
    Map<FxAddress, List<TrackEffect>> replaced = const {},
    Set<FxAddress>? held,
    Map<FxAddress, bool> switches = const {},
    FxReach? reach,
    Set<int>? pairs,
    Set<int> leaving = const {},
    Set<int>? through,
    int? workers,
  }) {
    fxWeighings++;
    final helpers = workers ?? _fxWorkers();
    final linked = pairs ?? _chainPairs;
    bool rests(FxAddress at) =>
        at.stage == FxStage.input && linked.contains(at.index - 1);
    final heardThrough = through ?? _throughOn;
    final off = held ?? _fxHeld;
    final controls = reach ?? _fxReach;
    final pending = _takeChargesPending(leaving);
    final chains = <FxAddress, List<TrackEffect>>{
      ..._fxChains(),
      ...pending,
      for (final MapEntry(key: at, :value) in replaced.entries)
        if (at.stage == FxStage.loop)
          FxAddress(stage: FxStage.loop, index: at.index, lane: at.lane ?? 0):
              value
        else
          at: value,
    }..removeWhere((at, _) => rests(at));
    bool chainOn(FxAddress at) =>
        switches[at] ?? (pending.containsKey(at) || _chainSwitchAt(at));
    bool isOn(FxSwitchKey key) {
      final chain = chains[key.address] ?? const <TrackEffect>[];
      if (key.slotId case final slot?) {
        return chain.any((fx) => fx.slotId == slot && fx.enabled);
      }
      if (key.rackId case final rack?) {
        return chain.any((fx) => fx.rack?.id == rack && !fx.rack!.bypassed);
      }
      return chainOn(key.address);
    }

    final (:states, on: sidesOn) = controls.states(isOn);
    List<_FxCharge> chargesOf(FxAddress at, List<TrackEffect> chain) =>
        _fxCharges(
          at,
          chain,
          rate: rate,
          period: period,
          chainOn: chainOn(at),
          sidesOn: sidesOn,
          reach: controls,
          // A hold the engine has not taken yet still runs the chain.
          held: off.contains(at) && _fxHoldUnpushed[at] != false,
        );
    // An input's chain is a job (#1515), and so are a track's lanes' chains
    // and its own chain together (#1729): every one with an effect in it. A
    // held chain is still part of a job (the engine releases one for any
    // chain with an effect in it), one that runs nothing, and so is a chain
    // whose effects are all off. All tracks and the outputs run on the
    // callback.
    final serial = _FxCost();
    final inputJobs = <int, _FxCost>{};
    final trackJobs = <int, _FxCost>{};
    final paths =
        <({_FxCost track, List<_FxCharge> own, List<_FxCost> inputs})>[];
    final ownCharges = <int, List<_FxCharge>>{};
    for (final MapEntry(key: at, value: chain) in chains.entries) {
      if (chain.isEmpty) continue;
      final charges = chargesOf(at, chain);
      switch (at.stage) {
        case FxStage.input:
          final cost = _FxCost()..add(charges);
          inputJobs[at.index] = cost;
          // Both of a linked pair run it, each as a job of its own.
          if (linked.contains(at.index)) inputJobs[at.index + 1] = cost;
        case FxStage.loop:
          (trackJobs[at.index] ??= _FxCost()).add(charges);
        case FxStage.track:
          (trackJobs[at.index] ??= _FxCost()).add(charges);
          if (!off.contains(at)) ownCharges[at.index] = charges;
        case FxStage.allTracks || FxStage.output:
          serial.add(charges);
      }
    }
    for (final channel in heardThrough) {
      final own = ownCharges[channel];
      if (own == null || own.isEmpty) continue;
      paths.add((
        track: trackJobs[channel]!,
        own: own,
        inputs: [
          for (var lane = 0; lane < laneCount(channel); lane++)
            ?inputJobs[_laneInput[(channel, lane)] ?? lane],
        ],
      ));
    }
    var worst = 0;
    for (final state in states) {
      int? throughPath;
      for (final (:track, :own, :inputs) in paths) {
        if (!own.any((charge) => charge.runsIn(state))) continue;
        final path =
            track.at(state) +
            inputs.fold<int>(
              0,
              (most, input) => math.max(most, input.at(state)),
            );
        throughPath = math.max(throughPath ?? path, path);
      }
      final load = fxLoadNs(
        serial: serial.at(state),
        jobs: [
          for (final job in inputJobs.values) job.at(state),
          for (final job in trackJobs.values) job.at(state),
        ],
        workers: helpers,
        period: period,
        trackJobs: trackJobs.length,
        throughPath: throughPath,
      );
      if (load > worst) worst = load;
    }
    return worst;
  }

  /// How many times the effects were weighed ([_fxLoadAt]).
  @visibleForTesting
  int fxWeighings = 0;

  /// What the chain [entries] at [address] charges, its switch [chainOn]:
  /// each effect whose own switch, rack's and chain's are each on or reached
  /// by a control of [reach], with the settings [reach] moves at their
  /// costliest. A switch in [sidesOn] ([FxStates]) alternates: the effect
  /// charges in the states that have it on.
  List<_FxCharge> _fxCharges(
    FxAddress address,
    List<TrackEffect> entries, {
    required int rate,
    required int period,
    required bool chainOn,
    required Map<FxSwitchKey, int> sidesOn,
    required FxReach reach,
    required bool held,
  }) {
    final live = _liveEntries(address, entries, chainOn: chainOn);
    if (held) {
      // Held, its effects stop: what still runs are the tails already
      // draining, not the effects it was running (#1733).
      final draining = _fxDrainingHeld[address] ?? const <String?>{};
      return [
        for (final fx in live)
          if (fxDrains(fx) && draining.contains(fx.slotId))
            _FxCharge(fxEntryCostNs(fx, period: period, sampleRate: rate)),
      ];
    }
    final reached = reach.reaches(address);
    final draining = _fxDrainingCharged[address] ?? const <String?>{};
    final charges = <_FxCharge>[];
    for (final fx in live) {
      final drains = fxDrains(fx);
      final when = <int>[];
      // An effect that drains its tail keeps running after its side goes
      // off (le_fx_type_drains): it is charged in every state, as a press
      // can leave it draining beside the side going on.
      bool runs(FxSwitchKey Function() key, {required bool now}) {
        if (!reached) return now;
        final at = key();
        final sides = sidesOn[at];
        if (sides == null) return now || reach.free.contains(at);
        if (!drains) when.add(sides);
        return true;
      }

      if (!(runs(() => FxSwitchKey.chain(address), now: chainOn) &&
          (fx.rack == null ||
              runs(
                () => FxSwitchKey.rack(address, fx.rack!.id),
                now: !fx.rack!.bypassed,
              )) &&
          (fx.slotId == null
              ? fx.enabled
              : runs(
                  () => FxSwitchKey.slot(address, fx.slotId!),
                  now: fx.enabled,
                )))) {
        // Switched off, and its tail still running (#1733).
        if (!drains || !draining.contains(fx.slotId)) continue;
        when.clear();
      }
      charges.add(
        _FxCharge(
          fxEntryCostNs(
            fx,
            period: period,
            sampleRate: rate,
            bound: reached ? _fxMoved(address, fx, reach) : const {},
          ),
          when,
        ),
      );
    }
    return charges;
  }

  /// The rows of [fx], in the chain at [address], that a control of [reach]
  /// moves. A binding saved on a row the entry no longer shows (a Para EQ's
  /// old bell rows) moves nothing. A row that is moved moves the one its
  /// variant ties to it too.
  Set<int> _fxMoved(FxAddress address, TrackEffect fx, FxReach reach) {
    if (fx is! BuiltInEffect) return const {};
    final moved = reach.moved(address, fx.slotId);
    if (moved.isEmpty) return const {};
    return {
      for (final param in moved.intersection(
        fxEntryControls(fx).params.toSet(),
      ))
        ...fxEntryWrites(fx, param, 0).keys,
    };
  }

  /// The entries of the chain [entries] at [address] that play. A take
  /// playing its heard image runs no Pre run (#1713): only its Post entries
  /// play, over the image (#1741).
  List<TrackEffect> _liveEntries(
    FxAddress address,
    List<TrackEffect> entries, {
    required bool chainOn,
  }) => _playsImage(address, entries, chainOn: chainOn)
      ? entries.sublist(fxPreCount(entries))
      : entries;

  /// Every chain the rig holds, by address, those at rest included.
  Map<FxAddress, List<TrackEffect>> _fxChains() => {
    for (final MapEntry(:key, :value) in _monitorEffects.entries)
      FxAddress(stage: FxStage.input, index: key): value,
    for (final MapEntry(:key, :value) in _laneEffects.entries)
      FxAddress(stage: FxStage.loop, index: key.$1, lane: key.$2): value,
    for (final MapEntry(:key, :value) in _trackEffects.entries)
      FxAddress(stage: FxStage.track, index: key): value,
    const FxAddress(stage: FxStage.allTracks): _allTracksEffects,
    for (final MapEntry(:key, :value) in _outputEffects.entries)
      FxAddress(stage: FxStage.output, index: key): value,
  };

  /// The ids of the effects whose tails the engine reported still draining
  /// at the last snapshot, by chain (#1733): a delay, echo, Mode delay or
  /// reverb switched off keeps running until its tail is quiet, so it keeps
  /// its charge until then. The engine's slot bits are read against the
  /// chains as they stood at that snapshot.
  Map<FxAddress, Set<String?>> _fxEngineDraining = const {};

  /// [_fxEngineDraining] for [draining], against the chains now. A chain
  /// whose recipe the engine has not adopted yet still has the old layout
  /// there: its ids stay as they were read last.
  Map<FxAddress, Set<String?>> _fxDrainingIds(FxDraining draining) {
    if (draining.isEmpty) return const {};
    final ids = <FxAddress, Set<String?>>{};
    for (final (:owner, :channel, :lane, :mask) in draining.chains) {
      // A tail on either of a linked pair is on the chain both play.
      final at = _fxAddressOf(
        owner,
        owner == FxOwner.monitor ? inputChainSource(channel) : channel,
        lane,
      );
      if (_fxTargetPending(owner, channel, lane)) {
        if (_fxEngineDraining[at] case final kept?) {
          ids[at] = {...?ids[at], ...kept};
        }
        continue;
      }
      final chain = _chainAt(at);
      final slots = {
        for (var s = 0; s < chain.length && s < kTrackEffectMax; s++)
          if (mask & (1 << s) != 0) chain[s].slotId,
      };
      if (slots.isNotEmpty) ids[at] = {...?ids[at], ...slots};
    }
    return ids;
  }

  /// The effects of a draining kind running at the last snapshot, by chain:
  /// switched on with their racks and their chain, the chain not held.
  Map<FxAddress, Set<String?>> _fxRunningLast = const {};

  /// Effects of a draining kind one snapshot saw running and a later one saw
  /// off, with the frames the engine had processed at that later snapshot
  /// and its count. Until the engine has run two blocks past it, it may not
  /// have started the drain, so the effect counts as draining whatever the
  /// engine says. An engine that processes nothing meanwhile runs no tail:
  /// two snapshots then settle it.
  final Map<(FxAddress, String?), ({int frames, int poll})> _fxSwitchedOff = {};

  /// The snapshots [_noteFxSwitchOffs] has seen.
  int _fxPolls = 0;

  /// What a held chain is charged for, by chain: the tails the engine
  /// reports draining and the effects switched off too recently for it to
  /// report on ([_fxSwitchedOff]).
  Map<FxAddress, Set<String?>> _fxDrainingHeld = const {};

  /// What any other chain is charged for as draining, by chain: those of
  /// [_fxDrainingHeld] and the effects running at the last snapshot, one of
  /// which may have been switched off since.
  Map<FxAddress, Set<String?>> _fxDrainingCharged = const {};

  /// Notes, at each snapshot (a poll, and every write's re-projection),
  /// which draining-kind effects stopped running since the last one, and
  /// forgets those the engine has had time to report on.
  void _noteFxSwitchOffs(EngineSnapshot snapshot) {
    final running = <FxAddress, Set<String?>>{
      for (final MapEntry(key: at, value: chain) in _fxChains().entries)
        if (!_fxHeld.contains(at) &&
            !(at.stage == FxStage.input && inputChainRests(at.index)) &&
            _chainSwitchAt(at))
          at: {
            // A take playing its heard image runs its Post entries alone
            // (#1713, #1741).
            for (final fx
                in _playsImage(at, chain)
                    ? chain.sublist(fxPreCount(chain))
                    : chain)
              if (fxDrains(fx) && fx.effectiveEnabled) fx.slotId,
          },
    }..removeWhere((_, ids) => ids.isEmpty);
    bool runs((FxAddress, String?) key) =>
        running[key.$1]?.contains(key.$2) ?? false;
    final frames = snapshot.framesProcessed;
    final poll = ++_fxPolls;
    for (final MapEntry(key: at, value: ids) in _fxRunningLast.entries) {
      for (final id in ids) {
        if (!runs((at, id))) {
          _fxSwitchedOff.putIfAbsent((
            at,
            id,
          ), () => (frames: frames, poll: poll));
        }
      }
    }
    final block = snapshot.bufferFrames > 0
        ? snapshot.bufferFrames
        : kFxBenchPeriod;
    _fxSwitchedOff.removeWhere(
      (key, since) =>
          !snapshot.isRunning ||
          runs(key) ||
          frames - since.frames >= 2 * block ||
          (frames == since.frames && poll - since.poll >= 2),
    );
    _fxRunningLast = running;
    final held = <FxAddress, Set<String?>>{
      for (final MapEntry(:key, :value) in _fxEngineDraining.entries)
        key: {...value},
    };
    for (final (at, id) in _fxSwitchedOff.keys) {
      (held[at] ??= {}).add(id);
    }
    final charged = <FxAddress, Set<String?>>{
      for (final MapEntry(:key, :value) in held.entries) key: {...value},
    };
    for (final MapEntry(:key, :value) in running.entries) {
      (charged[key] ??= {}).addAll(value);
    }
    _fxDrainingHeld = held;
    _fxDrainingCharged = charged;
  }

  /// Whether the lane at [at] would play its heard image with [chain] as its
  /// chain (#1713): it holds one, and [chain] is the one it was recorded
  /// through (its Pre run, #1741). Such a lane runs only its Post entries,
  /// so it charges those; an edit that re-amps it is weighed like any other.
  bool _playsImage(FxAddress at, List<TrackEffect> chain, {bool? chainOn}) {
    if (at.stage != FxStage.loop) return false;
    final key = (at.index, at.lane ?? 0);
    return _laneHeard.contains(key) &&
        _printMatches(key, chain, chainOn: chainOn);
  }

  // ---- Chains that do not fit (#1515, the owner's R1 and R2) ----

  /// The chains switched off because they did not fit the effects budget:
  /// chains the rig could not run when it came up (R2). A take playing its
  /// heard image runs its Post entries alone (#1713, #1741), and is held only
  /// for those. Runtime state
  /// only, never saved: each chain keeps its entries and its saved switch,
  /// plays as off and charges nothing, and switching it on is refused until
  /// the rig has room for it.
  final Set<FxAddress> _fxHeld = {};

  /// The chains the standing notice names (R2), in the order they were
  /// switched off; empty when no notice stands.
  List<FxAddress> _fxHoldNotice = const [];

  /// Whether the chain at [address] is switched off because it did not fit.
  bool fxChainHeld(FxAddress address) =>
      _fxHeld.contains(address) && _chainAt(address).isNotEmpty;

  /// The inputs and outputs whose missing notice the player took down, and the
  /// device (by name and size) that was open then
  /// ([dismissMissingPortsNotice]): a reopen of the same device keeps them
  /// dismissed. Another device, or another session, names them again.
  ({Set<int> inputs, Set<int> outputs}) _missingDismissed = _noPorts;
  static const ({Set<int> inputs, Set<int> outputs}) _noPorts = (
    inputs: {},
    outputs: {},
  );
  (String, int, int)? _missingDismissedOn;

  (String, int, int) _portsDevice(EngineSnapshot s) =>
      (_engine.deviceName, s.inputChannels, s.outputBusCount);

  ({Set<int> inputs, Set<int> outputs}) _missingDismissedFor(
    EngineSnapshot s,
  ) => _missingDismissedOn == _portsDevice(s) ? _missingDismissed : _noPorts;

  /// The inputs the rig uses that the open device lacks, in order, but those
  /// dismissed on it: a track records one, it is always heard live, or it has
  /// effects. All of it is kept, and works again on a device that has the
  /// input (each start replays the routes and the chains). A device with no
  /// inputs names none: every track is made to record the first one, so that
  /// is not a choice to keep.
  List<int> _missingInputs(EngineSnapshot s) {
    if (!s.isRunning || s.inputChannels <= 0) return const [];
    final dismissed = _missingDismissedFor(s).inputs;
    final used = {
      for (final input in _monitorInputMode.keys)
        if (monitorMode(input) == MonitorMode.on) input,
      for (final MapEntry(:key, :value) in _monitorEffects.entries)
        if (value.isNotEmpty) key,
      for (var channel = 0; channel < s.tracks.length; channel++)
        for (var lane = 0; lane < laneCount(channel); lane++)
          _laneInput[(channel, lane)] ?? lane,
    };
    return [
      for (var input = s.inputChannels; input < kMaxChannels; input++)
        if (used.contains(input) && !dismissed.contains(input)) input,
    ];
  }

  /// The output destinations the rig uses that the open device lacks, as
  /// [_missingInputs]: a track, a live input or the click plays through one,
  /// or it has effects (#1421).
  List<int> _missingOutputs(EngineSnapshot s) {
    if (!s.isRunning || s.outputBusCount <= 0) return const [];
    final dismissed = _missingDismissedFor(s).outputs;
    // A click that is off plays nowhere.
    var mask = _clickMode.live == ClickMode.off ? 0 : _clickMask;
    for (final input in _monitorInputMode.keys) {
      if (monitorMode(input) != MonitorMode.off) mask |= monitorOutput(input);
    }
    for (var channel = 0; channel < s.tracks.length; channel++) {
      for (var lane = 0; lane < laneCount(channel); lane++) {
        mask |= _laneOutput[(channel, lane)] ?? const Lane().outputMask;
      }
    }
    return [
      for (var bus = s.outputBusCount; bus < kMaxOutputBuses; bus++)
        if ((outputMaskDrivesBus(mask, bus) ||
                (_outputEffects[bus]?.isNotEmpty ?? false)) &&
            !dismissed.contains(bus))
          bus,
    ];
  }

  /// Takes down the notice about inputs and outputs the open device lacks;
  /// what uses them stays as it is.
  void dismissMissingPortsNotice() {
    final s = _engine.snapshot();
    final inputs = _missingInputs(s);
    final outputs = _missingOutputs(s);
    if (inputs.isEmpty && outputs.isEmpty) return;
    final before = _missingDismissedFor(s);
    _missingDismissed = (
      inputs: {...before.inputs, ...inputs},
      outputs: {...before.outputs, ...outputs},
    );
    _missingDismissedOn = _portsDevice(s);
    _reproject();
  }

  /// Takes down the standing notice (R2); the chains it named stay off.
  void dismissFxHoldNotice() {
    if (_fxHoldNotice.isEmpty) return;
    _fxHoldNotice = const [];
    _reproject();
  }

  /// What the engine is told about the chain at [address] whose saved switch
  /// is [enabled]: off while it is held.
  bool _engineOn(FxAddress address, bool enabled) =>
      enabled && !_fxHeld.contains(address);

  static FxAddress _fxAddressOf(FxOwner owner, int channel, int lane) =>
      switch (owner) {
        FxOwner.lane => FxAddress(
          stage: FxStage.loop,
          index: channel,
          lane: lane,
        ),
        FxOwner.track => FxAddress(stage: FxStage.track, index: channel),
        FxOwner.monitor => FxAddress(stage: FxStage.input, index: channel),
        FxOwner.allTracks => const FxAddress(stage: FxStage.allTracks),
        FxOwner.output => FxAddress(stage: FxStage.output, index: channel),
      };

  /// The chain remembered at [address], empty when there is none.
  List<TrackEffect> _chainAt(FxAddress address) => switch (address.stage) {
    FxStage.input => _monitorEffects[address.index] ?? const [],
    FxStage.loop =>
      _laneEffects[(address.index, address.lane ?? 0)] ?? const [],
    FxStage.track => _trackEffects[address.index] ?? const [],
    FxStage.allTracks => _allTracksEffects,
    FxStage.output => _outputEffects[address.index] ?? const [],
  };

  /// The saved switch of the chain at [address].
  bool _chainSwitchAt(FxAddress address) => switch (address.stage) {
    FxStage.input => monitorChainEnabled(address.index),
    FxStage.loop => laneChainEnabled(address.index, address.lane ?? 0),
    FxStage.track => trackChainEnabled(address.index),
    FxStage.allTracks => _allTracksChainEnabled,
    FxStage.output => outputChainEnabled(address.index),
  };

  /// Switching a held chain on (R2): refused with [EngineResult.capacity]
  /// while the rig has no room for it; null when the switch may go ahead.
  /// A switch off, or a chain that is not held, always may (a held chain
  /// stays held when switched off). The hold itself is released by
  /// [_fxReleaseAfter], once the engine took the switch.
  EngineResult? _fxReleaseFor(FxAddress address, {required bool enabled}) {
    if (!enabled) return null;
    if (!fxHeldChainFits(address)) return EngineResult.capacity;
    _fitNotes(switches: {address: true}, held: {..._fxHeld}..remove(address));
    return null;
  }

  /// Releases the hold on the chain at [address] after a switch on landed.
  void _fxReleaseAfter(FxAddress address, {required bool enabled}) {
    if (!enabled || !_fxHeld.remove(address)) return;
    _fxHoldUnpushed.remove(address);
    _fxHoldNotice = [
      for (final named in _fxHoldNotice)
        if (named != address) named,
    ];
    _syncLaneSources();
  }

  /// Whether switching the held chain at [address] on would fit: what the
  /// Effects page asks before it tries.
  bool fxHeldChainFits(FxAddress address) {
    if (!_fxHeld.contains(address)) return true;
    final period = _fxPeriod;
    final rate = _fxRate;
    // Switching it on also switches on its saved switch, if that was off.
    final grows =
        _fxLoadAt(
          rate,
          period,
          held: {..._fxHeld}..remove(address),
          switches: {address: true},
        ) -
        _fxLoadAt(rate, period);
    return grows <= 0 || grows <= fxRoomNs;
  }

  /// Chains whose engine switch could not be set yet, and to what: a chain
  /// with a recipe still in flight refuses a granular write until the
  /// callback publishes it. Retried on every poll.
  final Map<FxAddress, bool> _fxHoldUnpushed = {};

  /// A session's rig is landing (#1515): every chain comes in held, and the
  /// holds are worked out for the whole rig once it is in.
  bool _fxRestoring = false;

  /// R2 when the rig comes up (a start, a reopen, workers that did not
  /// start): the holds are worked out again from nothing, so a rig with more
  /// room brings back what an earlier one could not run.
  ///
  /// [before] is what counts as already held for the notice (default: what
  /// is held now). With [release], chains held now that the rig turns out to
  /// have room for are switched back on (a session's rig lands held).
  void _admitRig({Set<FxAddress>? before, bool release = false}) {
    // Which takes play their image (and so charge nothing), as the engine
    // holds them now (#1713).
    _laneHeard = _heardLanesOf(_engine.snapshot());
    final previous = {..._fxHeld};
    _fxHeld.clear();
    _fxHoldUnpushed.clear();
    _fitRig(before: before ?? previous);
    if (release) {
      for (final at in previous.difference(_fxHeld)) {
        if (_chainSwitchAt(at)) _pushChainSwitch(at, on: true);
      }
    }
    _pruneFxHoldNotice();
    _syncLaneSources();
  }

  /// R2: while the chains (with [incoming] replaced by [chain], when given)
  /// are over budget, chains are held off, the newest stage first: lane
  /// chains, then track, All tracks, output and monitor chains, the highest
  /// index first within a stage, until the rest fits. A take playing its
  /// image is never held (#1713): its Post entries play with it. Every chain
  /// keeps its entries and its saved switch. A chain held here that was not
  /// held [before] and that the player had on joins the standing notice.
  ///
  /// The boot restore lands chain by chain after the device has started,
  /// and a reopen replays the rig, so this runs before every recipe goes to
  /// the engine ([_submitFxRecipe]). An edit the Effects page admitted never
  /// gets here over budget; what does is a restore: the saved settings, a
  /// replay at another rate, fewer workers than the rig was saved with.
  ({Set<FxAddress> held, bool dropped}) _fitRig({
    FxAddress? incoming,
    List<TrackEffect>? chain,
    bool? incomingOn,
    Set<FxAddress>? before,
  }) {
    const nothing = (held: <FxAddress>{}, dropped: false);
    if (!_intendRunning) return nothing;
    final replaced = {
      for (final MapEntry(:key, :value) in _fxPress.entries) key: value.entries,
      if (incoming != null && chain != null) incoming: chain,
    };
    final switches = {
      for (final MapEntry(:key, :value) in _fxPress.entries) key: value.on,
      if (incoming != null && incomingOn != null) incoming: incomingOn,
    };
    // A chain that goes empty has nothing left to hold.
    var dropped = false;
    if (incoming != null && chain != null && chain.isEmpty) {
      dropped = _fxHeld.remove(incoming);
      _fxHoldUnpushed.remove(incoming);
    }
    if (_fxRestoring) {
      if (incoming == null || chain == null || chain.isEmpty) return nothing;
      if (!_fxHeld.add(incoming)) return nothing;
      return (held: {incoming}, dropped: false);
    }
    final rate = _fxRate;
    final period = _fxPeriod;
    final budget = fxBudgetNs(rate, period: period);
    // The tracks' effects heard on their inputs give way before any chain
    // does (SEG-125), so the chains are weighed without them.
    int load() => _fxLoadAt(
      rate,
      period,
      replaced: replaced,
      switches: switches,
      through: const {},
    );
    if (load() <= budget) {
      _pruneFxHoldNotice();
      _fitThrough(replaced: replaced, switches: switches);
      return (held: <FxAddress>{}, dropped: dropped);
    }
    List<TrackEffect> chainOf(FxAddress at) => replaced[at] ?? _chainAt(at);
    bool switchOf(FxAddress at) =>
        at == incoming && incomingOn != null ? incomingOn : _chainSwitchAt(at);
    final lanes = {
      ..._laneEffects.keys,
      for (final at in replaced.keys)
        if (at.stage == FxStage.loop) (at.index, at.lane ?? 0),
    }.toList()..sort((a, b) => a.$1 != b.$1 ? b.$1 - a.$1 : b.$2 - a.$2);
    List<int> descending(Iterable<int> keys, FxStage stage) => {
      ...keys,
      for (final at in replaced.keys)
        if (at.stage == stage) at.index,
    }.toList()..sort((a, b) => b - a);
    final stages = [
      for (final (track, lane) in lanes)
        FxAddress(stage: FxStage.loop, index: track, lane: lane),
      for (final channel in descending(_trackEffects.keys, FxStage.track))
        FxAddress(stage: FxStage.track, index: channel),
      const FxAddress(stage: FxStage.allTracks),
      for (final bus in descending(_outputEffects.keys, FxStage.output))
        FxAddress(stage: FxStage.output, index: bus),
      for (final input in descending(_monitorEffects.keys, FxStage.input))
        if (!inputChainRests(input))
          FxAddress(stage: FxStage.input, index: input),
    ];
    // Chains the player has off go first: holding one changes no sound.
    final order = [
      for (final at in stages)
        if (!switchOf(at)) at,
      for (final at in stages)
        if (switchOf(at)) at,
    ];
    final sidesOn = _fxReach.states((_) => true).on;
    final previously = before ?? {..._fxHeld};
    final named = <FxAddress>[];
    final held = <FxAddress>{};
    for (final at in order) {
      if (load() <= budget) break;
      if (_fxHeld.contains(at) || chainOf(at).isEmpty) continue;
      // A take playing its image keeps its Post entries on (#1713): holding
      // them would play it without effects the player heard.
      if (_playsImage(at, chainOf(at), chainOn: switchOf(at))) continue;
      // A chain whose hold frees nothing in any state stays as it is: one
      // that charges nothing (off, and no control reaches it, #1723), or
      // only for tails that drain whether it is held or not (#1733).
      int chargeOf({required bool held}) => _fxCharges(
        at,
        chainOf(at),
        rate: rate,
        period: period,
        chainOn: switches[at] ?? _chainSwitchAt(at),
        sidesOn: sidesOn,
        reach: _fxReach,
        held: held,
      ).fold(0, (sum, charge) => sum + charge.ns);
      if (chargeOf(held: false) <= chargeOf(held: true)) continue;
      _fxHeld.add(at);
      held.add(at);
      if (at != incoming) _pushChainSwitch(at, on: false);
      if (!previously.contains(at) && switchOf(at)) named.add(at);
    }
    _pruneFxHoldNotice();
    _fxHoldNotice = [
      ..._fxHoldNotice,
      for (final at in named)
        if (!_fxHoldNotice.contains(at)) at,
    ];
    // Once the holds are final (SEG-341): weighed with a chain that is held
    // after all, the notes would lose time they need not.
    _fitThrough(replaced: replaced, switches: switches);
    // A held re-amped take plays what was heard instead.
    _syncLaneSources();
    return (held: held, dropped: dropped);
  }

  // ---- A track's effects heard on the inputs it records (SEG-125) ----

  /// The tracks whose effects are heard on their inputs, and when; absent is
  /// [MonitorThrough.off]. Remembered, and sent on every (re)start.
  final Map<int, MonitorThrough> _monitorThrough = {};

  /// The tracks of [_monitorThrough] ignored because the effects budget has
  /// no room for them. Runtime state only: the setting stays, and applies
  /// again when there is room.
  final Set<int> _throughHeld = {};

  /// What the engine was last told for each track, since it started.
  final Map<int, MonitorThrough> _throughSent = {};

  /// The tracks of [_monitorThrough] in force.
  Set<int> get _throughOn => _monitorThrough.isEmpty
      ? const {}
      : _monitorThrough.keys.toSet().difference(_throughHeld);

  /// When track [channel]'s effects are heard on the inputs it records.
  MonitorThrough monitorThrough(int channel) =>
      _monitorThrough[channel] ?? MonitorThrough.off;

  /// Every track whose [monitorThrough] is not [MonitorThrough.off].
  Map<int, MonitorThrough> allMonitorThrough() =>
      Map.unmodifiable(_monitorThrough);

  /// Whether track [channel]'s [monitorThrough] is ignored for now, because
  /// the effects budget has no room for it.
  bool monitorThroughHeld(int channel) => _throughHeld.contains(channel);

  /// Sets when track [channel]'s effects are heard on the inputs it records.
  /// The recording does not change.
  ///
  /// Turning it on is refused with [EngineResult.capacity] when the effects
  /// budget has no room for it, or an effect is already off for lack of room.
  /// With [restoring] (saved settings coming back) it is taken all the same,
  /// and ignored until there is room.
  EngineResult setMonitorThrough({
    required int channel,
    required MonitorThrough mode,
    bool restoring = false,
  }) {
    if (channel < 0 || channel >= 8) return EngineResult.invalid;
    if (!restoring &&
        mode != MonitorThrough.off &&
        !_monitorThrough.containsKey(channel) &&
        !_throughFits(channel)) {
      return EngineResult.capacity;
    }
    if (mode == MonitorThrough.off) {
      _monitorThrough.remove(channel);
      _throughHeld.remove(channel);
    } else {
      _monitorThrough[channel] = mode;
    }
    _reproject();
    return EngineResult.ok;
  }

  /// Whether the rig fits the effects budget with track [channel]'s effects
  /// heard on its inputs. Never while a chain is off for lack of room: the
  /// loops' effects come first. The charge is the longest path, so tracks that
  /// each fit also fit together.
  bool _throughFits(
    int channel, {
    Map<FxAddress, List<TrackEffect>> replaced = const {},
    Map<FxAddress, bool> switches = const {},
    _FxSetting? at,
  }) {
    if (_fxHeld.any(fxChainHeld)) return false;
    final (:rate, :period, :workers) = at ?? _fxSettingOf(_engine.snapshot());
    return _fxLoadAt(
          rate,
          period,
          workers: workers,
          replaced: {
            for (final MapEntry(:key, :value) in _fxPress.entries)
              key: value.entries,
            ...replaced,
          },
          switches: {
            for (final MapEntry(:key, :value) in _fxPress.entries)
              key: value.on,
            ...switches,
          },
          through: {channel},
        ) <=
        fxBudgetNs(rate, period: period);
  }

  /// The time the engine was last told the notes have, in nanoseconds per
  /// frame, since it started (SEG-341).
  int? _notesRoomSent;

  /// The chains and chain switches a Bounce's Undo or Redo puts on its track,
  /// from before the engine has them until it answers.
  ({Map<FxAddress, List<TrackEffect>> chains, Map<FxAddress, bool> switches})?
  _bounceFx;

  /// The time the effects leave the notes of the instruments
  /// ([notesRoomNs]), with the edit in [replaced], [switches] and [held] as
  /// [_fxLoadAt] takes them.
  int _notesRoomWith({
    required _FxSetting at,
    Map<FxAddress, List<TrackEffect>> replaced = const {},
    Map<FxAddress, bool> switches = const {},
    Set<FxAddress>? held,
  }) {
    final (:rate, :period, :workers) = at;
    var chains = replaced;
    int load({Set<int>? through}) => _fxLoadAt(
      rate,
      period,
      replaced: chains,
      switches: switches,
      held: held,
      through: through,
      workers: workers,
    );
    var most = load();
    // A take whose image the edit no longer matches plays it on when its
    // effects do not fit live ([_syncLaneSources]).
    final reamped = [
      for (final MapEntry(key: lane, value: chain) in replaced.entries)
        if (_playsImage(lane, _chainAt(lane)) && !_playsImage(lane, chain))
          lane,
    ];
    final budget = fxBudgetNs(rate, period: period);
    if (reamped.isNotEmpty &&
        most > budget &&
        load(through: const {}) > budget) {
      chains = {...replaced}..removeWhere((lane, _) => reamped.contains(lane));
      most = load();
    }
    if (_bounceFx case final coming?) {
      // Either side of the Bounce can be the one running.
      most = math.max(
        most,
        _fxLoadAt(
          rate,
          period,
          replaced: {...coming.chains, ...replaced},
          switches: {...coming.switches, ...switches},
          held: held,
          workers: workers,
        ),
      );
    }
    return notesRoomNs(most, sampleRate: rate, period: period);
  }

  /// Gives the notes [room]. More time waits for the poll, which passes
  /// [settled] once the engine has every chain: until then an effect that
  /// leaves still runs. Refused, it is sent again from the poll.
  void _sendNotesRoom(int room, {required bool settled}) {
    final sent = _notesRoomSent;
    if (room == sent || (sent != null && !settled && room > sent)) return;
    if (_engine.setNotesRoom(room).isOk) _notesRoomSent = room;
  }

  /// Gives the notes of the instruments the time the effects leave with an
  /// edit ([_notesRoomWith]), before the edit reaches the engine, so the
  /// notes give way first.
  void _fitNotes({
    Map<FxAddress, List<TrackEffect>> replaced = const {},
    Map<FxAddress, bool> switches = const {},
    Set<FxAddress>? held,
  }) {
    if (!_intendRunning) return;
    final room = _notesRoomWith(
      at: _fxSettingOf(_engine.snapshot()),
      replaced: replaced,
      switches: switches,
      held: held,
    );
    _sendNotesRoom(room, settled: false);
  }

  /// [_fitNotes] before a setting of entry [index] of the chain at [address]
  /// moves, which makes the chain [next]. Only a setting that makes the entry
  /// dearer needs it, or one that makes a take run its chain live instead of
  /// playing its image: a knob being turned moves its setting many times a
  /// second. Compared at 44.1 kHz, where every step dearer shows: from 48 kHz
  /// up the EQ's first section costs what none does.
  void _fitSetting(FxAddress address, List<TrackEffect> next, int index) {
    final now = _chainAt(address);
    int cost(TrackEffect fx) => fxEntryCostNs(
      fx,
      sampleRate: 44100,
      bound: _fxMoved(address, fx, _fxReach),
    );
    if (cost(next[index]) <= cost(now[index]) &&
        (!_playsImage(address, now) || _playsImage(address, next))) {
      return;
    }
    _fitNotes(replaced: {address: next});
  }

  /// What the effects are weighed at, read from the engine once.
  _FxSetting _fxSettingOf(EngineSnapshot snapshot) => (
    rate: _fxRateOf(snapshot),
    period: _fxPeriodOf(snapshot),
    workers: _fxWorkers(snapshot),
  );

  /// The time for the notes [_fitThrough] last worked out, and everything it
  /// worked from. While that is unchanged there is nothing to weigh: it runs
  /// at every poll, and the weighing is most of what a poll costs.
  ({List<Object?> inputs, int room})? _fitted;

  /// What [_fitThrough] works from, at [at], the chains each with its address
  /// ([_sameInputs]).
  List<Object?> _fitInputs(_FxSetting at) => [
    at,
    _bounceFx,
    _fxReach,
    _chainPairs,
    _allTracksChainEnabled,
    (const FxAddress(stage: FxStage.allTracks), _allTracksEffects),
    for (final MapEntry(:key, :value) in _monitorEffects.entries)
      (FxAddress(stage: FxStage.input, index: key), value),
    for (final MapEntry(:key, :value) in _laneEffects.entries)
      (FxAddress(stage: FxStage.loop, index: key.$1, lane: key.$2), value),
    for (final MapEntry(:key, :value) in _trackEffects.entries)
      (FxAddress(stage: FxStage.track, index: key), value),
    for (final MapEntry(:key, :value) in _outputEffects.entries)
      (FxAddress(stage: FxStage.output, index: key), value),
    for (final (channel, lane) in _laneHeard)
      _playsImage(
        FxAddress(stage: FxStage.loop, index: channel, lane: lane),
        _laneEffects[(channel, lane)] ?? const [],
      ),
    for (final set in <Set<Object>>[_fxHeld, _throughHeld, _laneHeard]) ...[
      set.length,
      ...set,
    ],
    for (final map in <Map<Object, Object>>[
      _monitorChainEnabled,
      _laneChainEnabled,
      _lanePrinted,
      _laneInput,
      _laneCount,
      _trackChainEnabled,
      _outputChainEnabled,
      _pendingImages,
      _fxHoldUnpushed,
      _monitorThrough,
    ]) ...[
      map.length,
      for (final MapEntry(:key, :value) in map.entries) ...[key, value],
    ],
    for (final draining in [_fxDrainingHeld, _fxDrainingCharged]) ...[
      draining.length,
      for (final MapEntry(key: at, value: ids) in draining.entries) ...[
        at,
        ids.length,
        ...ids,
      ],
    ],
  ];

  /// Whether [b] weighs what [a] did, both from [_fitInputs]. Two chains are
  /// the same when every effect in them is charged alike: a knob being turned
  /// replaces its chain many times a second, and rarely changes what it costs.
  bool _sameInputs(List<Object?>? a, List<Object?> b) {
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < b.length; i++) {
      if (identical(a[i], b[i]) || a[i] == b[i]) continue;
      if ((a[i], b[i])
          case (
            (final FxAddress was, final List<TrackEffect> before),
            (final FxAddress at, final List<TrackEffect> now),
          )
          when was == at && before.length == now.length) {
        final setting = b.first! as _FxSetting;
        Object charged(TrackEffect fx) => (
          fx.slotId,
          fx.enabled,
          fx.rack?.id,
          fx.rack?.bypassed,
          fx.placement,
          fxDrains(fx),
          fxEntryCostNs(
            fx,
            period: setting.period,
            sampleRate: setting.rate,
            bound: _fxMoved(at, fx, _fxReach),
          ),
        );
        if (now.indexed.every(
          (entry) =>
              identical(before[entry.$1], entry.$2) ||
              charged(before[entry.$1]) == charged(entry.$2),
        )) {
          continue;
        }
      }
      return false;
    }
    return true;
  }

  /// Works out again which tracks' [monitorThrough] the budget has room for
  /// and the time the notes have ([_fitNotes]), and tells the engine what
  /// changed.
  /// [replaced] and [switches] are the edit on its way in, as [_fxLoadAt]
  /// takes them. [snapshot] is the engine's state, when it was just read.
  void _fitThrough({
    Map<FxAddress, List<TrackEffect>> replaced = const {},
    Map<FxAddress, bool> switches = const {},
    bool settled = false,
    EngineSnapshot? snapshot,
  }) {
    if (!_intendRunning || _fxRestoring) return;
    final at = _fxSettingOf(snapshot ?? _engine.snapshot());
    final asItIs = replaced.isEmpty && switches.isEmpty && _fxPress.isEmpty;
    var room = asItIs && _sameInputs(_fitted?.inputs, _fitInputs(at))
        ? _fitted?.room
        : null;
    if (room == null) {
      final held = {
        for (final channel in _monitorThrough.keys)
          if (!_throughFits(
            channel,
            replaced: replaced,
            switches: switches,
            at: at,
          ))
            channel,
      };
      _throughHeld
        ..clear()
        ..addAll(held);
      room = _notesRoomWith(at: at, replaced: replaced, switches: switches);
      if (asItIs) _fitted = (inputs: _fitInputs(at), room: room);
    }
    _sendNotesRoom(room, settled: settled);
    for (final channel in {..._throughSent.keys, ..._monitorThrough.keys}) {
      final mode = _throughHeld.contains(channel)
          ? MonitorThrough.off
          : monitorThrough(channel);
      if ((_throughSent[channel] ?? MonitorThrough.off) == mode) continue;
      final result = _engine.setTrackMonitorThrough(
        channel: channel,
        mode: mode.toEngine,
      );
      if (result.isOk) _throughSent[channel] = mode;
    }
  }

  /// The armed track, for [MonitorThrough.armed]; null for none.
  int? _armedTrack;

  /// Sets the armed track: the one selected in Record mode, null for none.
  /// The control layer owns the selection and the mode. Remembered and
  /// re-applied on every (re)start.
  void setArmedTrack(int? channel) {
    if (channel == _armedTrack) return;
    _armedTrack = channel;
    if (_intendRunning) _engine.setArmedTrack(channel);
  }

  /// The balance and pan of their input for each lane of [mix] that holds no
  /// take, on the tracks whose effects are heard on their inputs. A take
  /// brings its own when it starts, and the live input would move there. A
  /// track an Undo or a Redo can still fill keeps the balance and pan of the
  /// take that would come back.
  /// A track of a Bounce on its way in keeps its own too: they would land on
  /// the result.
  Map<(int, int), StereoMix> _emptyLaneImages(
    EngineSnapshot snapshot,
    _MixIntent mix,
  ) {
    final images = <(int, int), StereoMix>{};
    for (final channel in _monitorThrough.keys) {
      if (channel >= snapshot.tracks.length ||
          _pendingImages.containsKey(channel) ||
          _bounceTracks.contains(channel)) {
        continue;
      }
      final track = snapshot.tracks[channel];
      if (track.state != engine.TrackState.empty ||
          track.undoDepth > 0 ||
          track.redoDepth > 0 ||
          track.clearRestore ||
          _engine.clearRestorePending(channel: channel)) {
        continue;
      }
      for (var lane = 0; lane < (mix.counts[channel] ?? 1); lane++) {
        final key = (channel, lane);
        final input = mix.inputs[key] ?? lane;
        final image = (
          gain: mix.input.balanceGainOf(input),
          pan: mix.input.effectivePanOf(input),
        );
        if (image != mix.laneImage(key)) images[key] = image;
      }
    }
    return images;
  }

  /// Puts [_emptyLaneImages] into [next], a mix edit about to be sent.
  void _imageEmptyLanes(_MixIntent next) {
    // With a command in flight a track that reads empty may hold a take by
    // now; [_sendEmptyLaneImages] follows once it has landed.
    if (_monitorThrough.isEmpty ||
        !_intendRunning ||
        !_engine.commandsSettled) {
      return;
    }
    final images = _emptyLaneImages(_engine.snapshot(), next);
    for (final MapEntry(:key, :value) in images.entries) {
      next.images[key] = value.pan;
      next.balances[key] = value.gain;
    }
  }

  /// Sends [_emptyLaneImages] for the mix as it stands. It asks for no
  /// receipt, so a Record press or a mix edit right after it never waits.
  void _sendEmptyLaneImages(EngineSnapshot snapshot) {
    if (_monitorThrough.isEmpty ||
        !_intendRunning ||
        !_mix.settled ||
        _mix.recoveryRequired) {
      return;
    }
    final mix = _mixIntent();
    if (_emptyLaneImages(snapshot, mix).isEmpty) return;
    if (!_engine.commandsSettled) return;
    // Read again after the commands settled: [snapshot] may be older.
    final images = _emptyLaneImages(_engine.snapshot(), mix);
    if (images.isEmpty) return;
    _mixRevision = (_mixRevision + 1) & 0xffffffff;
    if (_mixRevision == 0) _mixRevision = 1;
    final result = _engine.setMix(
      EngineMixSettings(revision: _mixRevision, images: images),
    );
    if (!result.isOk) return; // the next projection sends them
    for (final MapEntry(:key, :value) in images.entries) {
      _laneBasePan[key] = value.pan;
      _laneBalance[key] = value.gain;
    }
  }

  /// Drops from the standing notice every chain no longer held, or emptied.
  void _pruneFxHoldNotice() {
    _fxHoldNotice = [
      for (final at in _fxHoldNotice)
        if (fxChainHeld(at)) at,
    ];
  }

  /// Undoes what [_fitRig] did for a recipe the engine then refused: the
  /// chain it would have replaced is still there, so a hold it dropped comes
  /// back, and the chains it made room with go back on.
  void _unfitRig(
    ({Set<FxAddress> held, bool dropped}) fitted,
    FxAddress incoming,
  ) {
    if (fitted.dropped) _fxHeld.add(incoming);
    for (final at in fitted.held) {
      _fxHeld.remove(at);
      _fxHoldUnpushed.remove(at);
      if (at != incoming && _chainSwitchAt(at)) _pushChainSwitch(at, on: true);
    }
    _pruneFxHoldNotice();
    _fitThrough();
    _syncLaneSources();
  }

  /// Sets the engine switch of the chain at [address] to [on]; one with a
  /// recipe in flight is retried from the poll.
  void _pushChainSwitch(FxAddress address, {required bool on}) {
    final result = switch (address.stage) {
      // The right of a pair is still owed its copy, which goes out switched
      // as the pair is by then.
      FxStage.input
          when _chainOwed.contains(address.index + 1) &&
              _chainPairs.contains(address.index) =>
        _engine
            .setMonitorInputFxChainEnabled(input: address.index, enabled: on)
            .toRepo,
      FxStage.input => _onPlayers(
        address.index,
        (player) =>
            _engine.setMonitorInputFxChainEnabled(input: player, enabled: on),
      ),
      FxStage.loop =>
        _engine
            .setLaneFxChainEnabled(
              channel: address.index,
              lane: address.lane ?? 0,
              enabled: on,
            )
            .toRepo,
      FxStage.track =>
        _engine
            .setTrackFxChainEnabled(channel: address.index, enabled: on)
            .toRepo,
      FxStage.allTracks =>
        _engine.setAllTracksFxChainEnabled(enabled: on).toRepo,
      FxStage.output =>
        _engine.setOutputFxChainEnabled(bus: address.index, enabled: on).toRepo,
    };
    if (result.isOk) {
      _fxHoldUnpushed.remove(address);
    } else {
      _fxHoldUnpushed[address] = on;
    }
  }

  /// The poll's retry of [_pushChainSwitch]: a held chain off, a released
  /// one back on as saved.
  void _retryFxHolds() {
    if (_fxHoldUnpushed.isEmpty || !_intendRunning) return;
    for (final MapEntry(key: at, value: on)
        in _fxHoldUnpushed.entries.toList()) {
      if (on == _fxHeld.contains(at)) {
        _fxHoldUnpushed.remove(at); // the hold moved on since
      } else {
        _pushChainSwitch(at, on: on);
      }
    }
  }

  /// What is left of the effects budget ([fxBudgetNs]) at the running rate
  /// and block length, in nanoseconds per frame; negative once the chains
  /// went over (a removal is never refused, and a take is never refused
  /// either: it plays what it was heard as, over which only its Post entries
  /// run).
  int get fxRoomNs {
    return fxBudgetNs(_fxRate, period: _fxPeriod) - fxCostNs;
  }

  /// What would be left of the effects budget at [sampleRate] and
  /// [bufferFrames]-frame blocks, with every chain as it is now: what an
  /// audio-settings Apply checks before it moves either (#1270, D19).
  /// Negative when the chains would not fit.
  int fxRoomAt(int sampleRate, int bufferFrames) {
    final period = bufferFrames > 0 ? bufferFrames : kFxBenchPeriod;
    // The tracks' effects heard on their inputs give way to the setting
    // (SEG-125), so they never refuse it.
    return fxBudgetNs(sampleRate, period: period) -
        _fxLoadAt(sampleRate, period, through: const {});
  }

  /// Monitor [input]'s remembered effect chain (empty if none), in processing
  /// order.
  List<TrackEffect> monitorEffects(int input) =>
      List<TrackEffect>.unmodifiable(_monitorEffects[input] ?? const []);

  /// Pushes monitor [input]'s remembered chain to the engine: each entry's type
  /// (which seeds default params), then its parameter values, then the active
  /// count. Called on (re)start and after a structural edit.
  EngineResult _applyMonitorEffects(int input) {
    final result = _landMonitorChain(
      input,
      _monitorEffects[input] ?? const [],
      allowUnavailable: true,
    );
    if (!result.isOk) return result;
    _monitorChanged(input);
    return result;
  }

  /// Sets the global rec/dub second-press mode. Remembered and re-applied on
  /// every (re)start.
  EngineResult setRecDub({required bool enabled}) {
    if (_intendRunning) {
      final result = _engine.setRecDub(enabled: enabled);
      if (!result.isOk) return result.toRepo;
    }
    _recDub = enabled;
    // Projected as `TransportState.recDub`: the queued take-end cue reads it,
    // so it lands on the next frame, not the next poll.
    _reproject();
    return EngineResult.ok;
  }

  /// Sets whether a free first take's close snaps to the take's own beat
  /// (SEG-226). Remembered and re-applied on every (re)start.
  EngineResult setTakeSnap({required bool enabled}) {
    if (_intendRunning) {
      final result = _engine.setTakeSnap(enabled: enabled);
      if (!result.isOk) return result.toRepo;
    }
    _takeSnap = enabled;
    return EngineResult.ok;
  }

  /// The current desired master gain, retained across engine restarts.
  double get masterGain => _masterGain;

  /// Sets the global master output gain (`0..1`, clamped by the engine).
  /// Remembered and re-applied on every (re)start so it survives device changes
  /// and reconnects.
  EngineResult setMasterGain(double gain) {
    _masterGain = gain.clamp(0.0, 1.0);
    if (!_intendRunning) return EngineResult.ok;
    return _engine.setMasterGain(_engineMasterGain).toRepo;
  }

  /// The master gain the engine runs with: the remembered [_masterGain], or
  /// 0 while the device warms up (#1533) or its record offset is owed
  /// (#1541). Applied after everything is summed, so tracks, monitors, the
  /// click, the backing and the audition are all silent without one
  /// remembered or saved level changing.
  double get _engineMasterGain =>
      _warmUpTarget != null || _offsetOwed ? 0 : _masterGain;

  /// Whether the master peak limiter is engaged.
  ///
  /// The engine's limiter surface is write-only (no snapshot read-back), so
  /// this cached copy of what the repository last pushed is the only truth a
  /// caller can read — a performance-capture arm records it into the arm
  /// snapshot, since the engine cannot report it. There is no setter yet:
  /// nothing writes the limiter, so this reads the safety default the engine
  /// is started with on every (re)start.
  bool get limiterEnabled => _limiterEnabled;

  /// The master peak limiter's ceiling (`0..1`), meaningful only while
  /// [limiterEnabled]. Cached for the same write-only reason.
  double get limiterCeiling => _limiterCeiling;

  /// Sets the default record timing (accepted design, Length & quantize):
  /// the engine's quantize gate and musical division, set together. Tracks
  /// follow it unless they carry an override ([setTrackRecordTiming]).
  /// Remembered and re-applied on every (re)start; re-projects so the
  /// published default moves with the call.
  EngineResult setRecordTiming(
    RecordTiming timing, {
    RecordTiming? releasedTiming,
  }) {
    final remembered = timing.quantize
        ? timing.division
        : _timing.restart.rememberedDivision;
    final durable = releasedTiming ?? timing;
    final durableDivision = durable.quantize
        ? durable.division
        : _timing.restart.rememberedDivision;
    return _requestTiming(
      _TimingIntent(timing, remembered, _trackRecordTiming),
      editMask: 1,
      restart: _TimingIntent(
        durable,
        durableDivision,
        _timing.restart.overrides,
      ),
    );
  }

  /// Sets the default overdub decay in percent (`0..100`; accepted design,
  /// Playback & overdub). Tracks follow it unless they carry an override
  /// ([setTrackOverdubDecay]). Remembered and re-applied on every (re)start;
  /// re-projects so the published default moves with the call.
  EngineResult setOverdubDecay(int percent) {
    if (_intendRunning) {
      final result = _engine.setOverdubFeedback(feedbackOfDecay(percent));
      if (!result.isOk) return result.toRepo;
    }
    _overdubDecay = percent.clamp(0, 100);
    _restartOverdubDecay = _overdubDecay;
    _reproject();
    return EngineResult.ok;
  }

  // ---- tempo grid (A1) + click/count-in (A2) passthroughs ----
  //
  // Every setter below remembers its value (mirroring [setRecordTiming] /
  // [setMasterGain] above) so [startEngine] can re-apply it on every (re)start
  // — a fresh start resets the engine's tempo grid to the tempo-free defaults.
  // Takes effect immediately only while running, like every other remembered
  // setter in this file; while stopped the call still reports
  // [EngineResult.ok] and is applied on the next start.

  /// Sets the tempo in denominator-note beats per minute. Accepted edits are
  /// remembered for restart; the live engine owns any timing-lock decision.
  /// It answers [EngineResult.capacity], and nothing changes, when the loops
  /// that follow the tempo would grow past the longest loop.
  EngineResult setTempo(double bpm) {
    if (_intendRunning) {
      final result = _engine.setTempo(bpm);
      if (!result.isOk) return result.toRepo;
    }
    _tempoBpm = bpm;
    _tempoSource = TempoSource.manual;
    _reproject();
    return EngineResult.ok;
  }

  /// Clears the tempo (#1653): no tempo and no bar grid, so the next defining
  /// loop sets one. Needs the live engine, whose tempo lock decides: while a
  /// track holds material under the tempo, a take records or a count-in runs
  /// it answers [EngineResult.notReady] and nothing changes. Stopped, it
  /// answers [EngineResult.notRunning]: material kept across a reopen would
  /// come back without the tempo it was recorded under.
  EngineResult clearTempo() {
    if (!_intendRunning) return EngineResult.notRunning;
    final result = _engine.clearTempo();
    if (!result.isOk) return result.toRepo;
    _tempoBpm = 0;
    _tempoSource = TempoSource.none;
    _reproject();
    return EngineResult.ok;
  }

  /// Reads the loop as twice ([double]) or half its bars, keeping the audio
  /// (#1936, D4): the derived tempo doubles or halves with them, and nothing
  /// retimes. The engine decides whether it applies (a derived tempo not
  /// retimed since, no take recording, one shared loop, an even count to
  /// halve, a tempo in range); otherwise the loop stays as it is. Stopped,
  /// it answers [EngineResult.notRunning].
  EngineResult scaleLoopBars({required bool double}) {
    if (!_intendRunning) return EngineResult.notRunning;
    final result = _engine.scaleLoopBars(double: double);
    if (result.isOk) _reproject();
    return result.toRepo;
  }

  /// Sets the time signature to [num]/[den] (only the 17 Sheeran-verified
  /// signatures are valid — the engine rejects anything else without
  /// applying). Remembered and re-applied on every (re)start. Ignored by the
  /// engine while the tempo is locked.
  EngineResult setTimeSignature(int num, int den) {
    if (_intendRunning) {
      final result = _engine.setTimeSignature(num, den);
      if (!result.isOk) return result.toRepo;
    }
    _tsNum = num;
    _tsDen = den;
    _reproject();
    return EngineResult.ok;
  }

  /// Registers a tempo tap. The engine owns its resulting BPM and source;
  /// settled session capture and device stop retain those values. A refused
  /// tap is also on [tapTempoRefusals].
  EngineResult tapTempo() {
    final result = _engine.tapTempo().toRepo;
    if (!result.isOk && !_tapTempoRefusals.isClosed) {
      _tapTempoRefusals.add(result);
    }
    return result;
  }

  /// Enables/disables loop↔grid sync (default on). Remembered and re-applied
  /// on every (re)start.
  EngineResult setSyncTempo({required bool on}) {
    if (_intendRunning) {
      final result = _engine.setSyncTempo(on: on);
      if (!result.isOk) return result.toRepo;
    }
    _syncTempo = on;
    _reproject();
    return EngineResult.ok;
  }

  /// Last accepted live pair, including temporary controller intent.
  ({int countInBars, bool soundStart}) get recordStartSettings =>
      _recordStart.live;

  /// Accepted Released pair for session capture and device restart.
  ({int countInBars, bool soundStart}) get recordStartRestartIntent =>
      _recordStart.restart;

  /// Whether a pair command is awaiting its callback receipt.
  bool get recordStartSettingsSettled => _recordStart.settled;

  /// An uncertain receipt owes its Released pair until Retry or restart.
  bool get recordStartRecoveryRequired => _recordStart.recoveryRequired;

  /// Actual capture locks future start settings; waiting arms remain editable.
  bool get recordStartCaptureLocked => captureLocked;

  /// Pair refusals and autonomous restart uncertainty.
  Stream<EngineResult> get recordStartSettingsFailures => _recordStart.failures;

  /// How many refusals this repository has announced on its own streams
  /// ([recordingInputRequired], [overdubRefusals], [recordRefusals],
  /// [memoryRefusals] and the mix failures). A caller compares it across a
  /// call to know whether the refusal it got already has a notice (#1229).
  int get refusalNotices => _refusalNotices;

  /// Empty Sound-start target needing a real selected recording input.
  Stream<int> get recordingInputRequired => _recordingInputRequired.stream;

  /// Fresh-capture Record presses the engine refused twice (the channel): the
  /// press is lost and the player should press again. Low stakes, so a toast.
  Stream<int> get recordRefusals => _recordRefusals.stream;

  /// Record presses (the channel) refused because the loops fill the memory,
  /// with no Undo step left to give up: a track has to be cleared first.
  Stream<int> get memoryRefusals => _memoryRefusals.stream;

  /// Record presses on a reversed track (the channel): overdub is
  /// unavailable while a track plays reversed, from any surface.
  Stream<int> get overdubRefusals => _overdubRefusals.stream;

  /// Record presses (the channel) refused while the loop plays at another
  /// Speed (#1179): capture is unavailable until it is back at 1x.
  Stream<int> get speedRecordRefusals => _speedRecordRefusals.stream;

  /// Record presses (the channel) refused because the track has a Transpose
  /// pitch (#1179): overdub is unavailable until it is back at 0 or
  /// Transpose is bypassed.
  Stream<int> get transposeRecordRefusals => _transposeRecordRefusals.stream;

  /// Fresh takes (the channel) that record their input chain's Post entries
  /// into the take, since there was no room to run them live beside the rest
  /// of the rig (#1713): the take sounds as heard, but those effects stop
  /// with it on Stop instead of ringing out.
  Stream<int> get fxTakePrinted => _fxTakePrinted.stream;

  /// Outputs (their stereo pairs, from 0) that just met a damaged signal, a
  /// NaN or an infinity the engine played as silence (SEG-73). A fault that
  /// goes on reports again up to ten times a second.
  Stream<List<int>> get outputFaults => _outputFaults.stream;

  /// Undo or Redo taps on a track's length edit that did nothing (the
  /// channel), from any surface (#1168), that their own result could not
  /// report: the callback refused a posted tap because the length no longer
  /// fits the rig, or taps queued behind an overdub stopped at the edit. A
  /// tap refused on the spot goes to [recoveryRefusals] only.
  Stream<int> get lengthHistoryRefusals => _lengthHistoryRefusals.stream;

  /// Refused tempo taps from any surface: what the tap itself answered, or
  /// [EngineResult.capacity] for a tapped tempo so slow that the loops
  /// following it would pass the longest loop, which only the callback knows.
  Stream<EngineResult> get tapTempoRefusals => _tapTempoRefusals.stream;

  /// A free first take that closed on its own beat rather than where it was
  /// pressed (SEG-226), once per take.
  Stream<TakeSnap> get takeSnaps => _takeSnaps.stream;

  /// Whether a Record press on [channel] still waits to be made: behind a
  /// command that empties the track, or for the one retry of a press the
  /// engine refused. It counts as accepted until it resolves.
  bool recordRetryPending(int channel) => _waitingRecord?.channel == channel;

  /// Makes the Record press that waits, once every command posted before it
  /// has published (`commandsSettled`: the emptying that it waits for was
  /// posted earlier, so settled implies its block completed — a frame advance
  /// alone can be one block short when the buffer period exceeds the poll), or
  /// after [_waitingRecordPollLimit] polls without settlement.
  ///
  /// One the engine refused is superseded silently by a track that is no
  /// longer a fresh target (a later press landed). Any other refusal is
  /// reported: the press was accepted.
  void _makeWaitingRecord() {
    final waiting = _waitingRecord;
    // A Clear all that waits takes the press with it ([clearAllReady]).
    if (waiting == null || _clearAllWait != null) return;
    if (!_engine.commandsSettled && ++waiting.polls < _waitingRecordPollLimit) {
      return;
    }
    _waitingRecord = null;
    final notices = _refusalNotices;
    _dueRecord = waiting;
    EngineResult result;
    try {
      result = record(channel: waiting.channel);
    } finally {
      _dueRecord = null;
    }
    if (result.isOk ||
        // [record] has said why.
        _refusalNotices != notices ||
        (waiting.refused && waiting.superseded) ||
        recordRetryPending(waiting.channel) ||
        _recordRefusals.isClosed) {
      return;
    }
    // Something else of the rig has not landed yet, such as a level or an
    // effect changed just before: the next poll may find it has.
    if (result == EngineResult.notReady &&
        !waiting.refused &&
        ++waiting.polls < _waitingRecordPollLimit) {
      _waitingRecord = waiting;
      return;
    }
    _refusalNotices++;
    _recordRefusals.add(waiting.channel);
  }

  static const _waitingRecordPollLimit = 4;

  /// Stages a stopped pair or requests one callback-confirmed atomic edit.
  EngineResult setRecordStartSettings({
    required int countInBars,
    required bool soundStart,
    required RecordStartEditKind editKind,
    ({int countInBars, bool soundStart})? releasedSettings,
  }) {
    if (!const [0, 1, 2, 4].contains(countInBars) ||
        countInBars > 0 && soundStart ||
        releasedSettings != null &&
            (!const [0, 1, 2, 4].contains(releasedSettings.countInBars) ||
                releasedSettings.countInBars > 0 &&
                    releasedSettings.soundStart)) {
      return EngineResult.invalid;
    }
    _recordStartEdit = editKind;
    final result = _recordStart.request((
      countInBars: countInBars,
      soundStart: soundStart,
    ), restart: releasedSettings);
    _recordStartEdit = RecordStartEditKind.restore;
    _reproject();
    return result.isOk && _recordStart.settled
        ? _recordStart.lastResult
        : result;
  }

  ({EngineResult result, ReceiptCheck? check}) _sendRecordStart(
    ({int countInBars, bool soundStart}) settings,
  ) {
    if (recordStartCaptureLocked) {
      return (result: EngineResult.invalid, check: null);
    }
    final prior = _engine.snapshot();
    final result = _engine.setRecordStartSettings(
      countInBars: settings.countInBars,
      soundStart: settings.soundStart,
      editKind: _recordStartEdit.toEngine,
    );
    final expected = (prior.recordStartRevision + 1) & 0xffffffff;
    final before = (
      countInBars: prior.countInBars,
      soundStart: prior.autoRecord,
    );
    return (
      result: result.toRepo,
      // Acquire the callback boundary before reading the scalar receipt.
      check: () {
        if (!_engine.commandsSettled) return null;
        final snapshot = _engine.snapshot();
        if (snapshot.recordStartRevision != expected) return null;
        final actual = (
          countInBars: snapshot.countInBars,
          soundStart: snapshot.autoRecord,
        );
        final result = engineResultOfCode(snapshot.recordStartResult);
        if (result.isOk && actual == settings) {
          return (verdict: ReceiptVerdict.accepted, result: result);
        }
        if (!result.isOk && actual == before) {
          return (verdict: ReceiptVerdict.refused, result: result);
        }
        return (verdict: ReceiptVerdict.uncertain, result: result);
      },
    );
  }

  /// Bounded exact receipt/readback settlement, also observed autonomously.
  Future<EngineResult> settleRecordStartSettings({
    Duration pollInterval = const Duration(milliseconds: 10),
    int attempts = 50,
  }) => _recordStart.settle(pollInterval: pollInterval, attempts: attempts);

  /// Retry re-requests the owed pair while running and stages it stopped.
  EngineResult recoverRecordStartSettings() {
    final result = _recordStart.recover();
    _reproject();
    return result;
  }

  /// Accepted Released choice used on a device restart.
  ClickMode get clickModeRestartIntent => _clickMode.restart;

  /// No Hear click request is awaiting its callback receipt.
  bool get clickModeSettled => _clickMode.settled;

  /// An uncertain receipt owes its Released choice until Retry or restart.
  bool get clickModeRecoveryRequired => _clickMode.recoveryRequired;

  /// Capture locks Hear click; see [captureLocked].
  bool get clickModeCaptureLocked => captureLocked;

  /// Refusals/uncertainty from explicit edits and autonomous replay.
  Stream<EngineResult> get clickModeFailures => _clickMode.failures;

  /// Stages or enqueues Hear click, with separate durable Released intent.
  EngineResult setClickMode(ClickMode mode, {ClickMode? releasedMode}) {
    final result = _clickMode.request(mode, restart: releasedMode);
    _reproject();
    return result.isOk && _clickMode.settled ? _clickMode.lastResult : result;
  }

  ({EngineResult result, ReceiptCheck? check}) _sendClickMode(ClickMode mode) {
    if (clickModeCaptureLocked) {
      return (result: EngineResult.invalid, check: null);
    }
    final prior = _engine.snapshot();
    final result = _engine.setClickMode(mode.toEngine);
    final expected = (prior.clickModeRevision + 1) & 0xffffffff;
    return (
      result: result.toRepo,
      // Acquire BEFORE sampling: the revision fence names this exact command.
      check: () {
        if (!_engine.commandsSettled) return null;
        final snapshot = _engine.snapshot();
        if (snapshot.clickModeRevision != expected) return null;
        final result = engineResultOfCode(snapshot.clickModeResult);
        if (result.isOk && snapshot.clickMode.toRepo == mode) {
          return (verdict: ReceiptVerdict.accepted, result: result);
        }
        if (!result.isOk && snapshot.clickMode == prior.clickMode) {
          return (verdict: ReceiptVerdict.refused, result: result);
        }
        return (verdict: ReceiptVerdict.uncertain, result: result);
      },
    );
  }

  /// Bounded exact revision/result/actual-mode confirmation.
  Future<EngineResult> settleClickMode({
    Duration pollInterval = const Duration(milliseconds: 10),
    int attempts = 50,
  }) => _clickMode.settle(pollInterval: pollInterval, attempts: attempts);

  /// Retry re-requests the owed choice while running and stages it stopped.
  EngineResult recoverClickMode() {
    final result = _clickMode.recover();
    _reproject();
    return result;
  }

  /// Routes the click to the output channels set in [mask]. Remembered and
  /// re-applied on every (re)start.
  EngineResult setClickOutput(int mask) {
    if (_intendRunning) {
      final result = _engine.setClickOutput(mask);
      if (!result.isOk) return result.toRepo;
    }
    _clickMask = mask;
    _reproject();
    return EngineResult.ok;
  }

  /// Admits a Click gain edit. Running edits publish only after the callback;
  /// callers must await [settleClickVolume] before treating them as accepted.
  EngineResult setClickVolume(double volume, {double? releasedVolume}) {
    final restartVolume = releasedVolume ?? volume;
    if (!_validClickGain(volume) || !_validClickGain(restartVolume)) {
      return EngineResult.invalid;
    }
    final result = _clickVolume.request(volume, restart: releasedVolume);
    _reproject();
    return result.isOk && _clickVolume.settled
        ? _clickVolume.lastResult
        : result;
  }

  static bool _validClickGain(double gain) =>
      gain.isFinite && gain >= 0 && gain <= kMaxClickGain;

  ({EngineResult result, ReceiptCheck? check}) _sendClickVolume(
    double volume,
  ) => (
    result: _engine.setClickVolume(volume).toRepo,
    // A drained queue publishing another gain did not accept this write.
    check: () {
      if (!_engine.commandsSettled) return null;
      final actual = _engine.snapshot().clickVolume;
      return actual.isFinite && (actual - volume).abs() <= 1e-6
          ? (verdict: ReceiptVerdict.accepted, result: EngineResult.ok)
          : (verdict: ReceiptVerdict.uncertain, result: EngineResult.invalid);
    },
  );

  /// Accepted Released gain used on a device restart.
  double get clickVolumeRestartIntent => _clickVolume.restart;

  /// No Click gain command is awaiting its callback receipt.
  bool get clickVolumeSettled => _clickVolume.settled;

  /// An uncertain receipt owes its Released gain until Retry or restart.
  bool get clickVolumeRecoveryRequired => _clickVolume.recoveryRequired;

  /// Refusals/uncertainty from explicit edits and autonomous replay.
  Stream<EngineResult> get clickVolumeFailures => _clickVolume.failures;

  /// Awaits command publication and actual gain readback, independently of UI
  /// polling.
  Future<EngineResult> settleClickVolume({
    Duration pollInterval = const Duration(milliseconds: 10),
    int attempts = 50,
  }) => _clickVolume.settle(pollInterval: pollInterval, attempts: attempts);

  /// Retry re-requests the owed gain while running and stages it stopped.
  EngineResult recoverClickVolume() {
    final result = _clickVolume.recover();
    _reproject();
    return result;
  }

  /// Sets one future-recording length override. Null inherits the default;
  /// zero is explicit Auto. Multi retains the override for independent modes.
  /// Existing audio is not resized. Refusal leaves the override unchanged.
  EngineResult setTrackLengthPreset({
    required int channel,
    required int? bars,
    int? releasedBars,
  }) {
    if (channel < 0 ||
        channel >= 8 ||
        (bars != null && (bars < 0 || bars > 64)) ||
        (releasedBars != null && (releasedBars < 0 || releasedBars > 64)) ||
        (_intendRunning && channel >= _engine.snapshot().tracks.length)) {
      return EngineResult.invalid;
    }
    final overrides = Map.of(_trackLengthPreset);
    final durable = Map.of(_length.restart.overrides);
    if (bars == null) {
      overrides.remove(channel);
      durable.remove(channel);
    } else {
      overrides[channel] = bars;
      durable[channel] = releasedBars ?? bars;
    }
    return _requestLengthSettings(
      defaultBars: _defaultLengthPreset,
      overrides: overrides,
      mode: _looperMode,
      restart: _LengthIntent(_length.restart.defaultBars, durable, _looperMode),
    );
  }

  /// A complete length vector; nullable membership was validated before
  /// admission and explicit Auto remains stored. A [mode] switches the looper
  /// mode in the same command. [released] is the durable vector when this one
  /// is temporary.
  EngineResult setLengthSettings({
    required int defaultBars,
    required Map<int, int> overrides,
    LooperMode? mode,
    ({int defaultBars, Map<int, int> trackOverrides, LooperMode mode})?
    released,
  }) {
    bool invalid(int bars, Map<int, int> custom) =>
        bars < 0 ||
        bars > 64 ||
        custom.entries.any(
          (e) => e.key < 0 || e.key >= 8 || e.value < 0 || e.value > 64,
        );
    if (invalid(defaultBars, overrides) ||
        (released != null &&
            invalid(released.defaultBars, released.trackOverrides))) {
      return EngineResult.invalid;
    }
    return _requestLengthSettings(
      defaultBars: defaultBars,
      overrides: overrides,
      mode: mode ?? _looperMode,
      changeMode: mode != null,
      restart: released == null
          ? null
          : _LengthIntent(
              released.defaultBars,
              released.trackOverrides,
              released.mode,
            ),
    );
  }

  /// Sets the default live preset and its optional durable Released value.
  EngineResult setDefaultLengthPreset(int bars, {int? releasedBars}) {
    if (bars < 0 ||
        bars > 64 ||
        (releasedBars != null && (releasedBars < 0 || releasedBars > 64))) {
      return EngineResult.invalid;
    }
    return _requestLengthSettings(
      defaultBars: bars,
      overrides: Map.of(_trackLengthPreset),
      mode: _looperMode,
      restart: _LengthIntent(
        releasedBars ?? bars,
        _length.restart.overrides,
        _looperMode,
      ),
    );
  }

  /// The confirmed mode, unavailable while a coupled vector is pending.
  LooperMode? get settledLooperMode =>
      !_intendRunning || _length.settled ? _looperMode : null;

  /// Mode and latent track retirement land in the same native transaction.
  EngineResult setLooperMode(LooperMode mode, {Map<int, int>? trackOverrides}) {
    if (trackOverrides != null &&
        trackOverrides.entries.any(
          (entry) =>
              entry.key < 0 ||
              entry.key >= 8 ||
              entry.value < 0 ||
              entry.value > 64,
        )) {
      return EngineResult.invalid;
    }
    return _requestLengthSettings(
      defaultBars: _defaultLengthPreset,
      overrides: trackOverrides ?? Map.of(_trackLengthPreset),
      mode: mode,
      changeMode: true,
      restart: _LengthIntent(
        _length.restart.defaultBars,
        trackOverrides ?? _length.restart.overrides,
        mode,
      ),
    );
  }

  /// Outside a pending or owed transaction the published mode owns the live
  /// rig.
  void _rememberLooperMode(LooperState next, LooperMode reported) {
    if (!_intendRunning ||
        !next.status.isConnected ||
        !_length.settled ||
        _length.recoveryRequired ||
        (_length.live.mode == reported && _length.restart.mode == reported)) {
      return;
    }
    _length.adopt(
      _length.live.withMode(reported),
      restart: _length.restart.withMode(reported),
    );
  }

  /// What [setLooperMode] would do with [mode] right now (accepted design,
  /// slice 2): open, or the reason it is refused, or `playing` — the answer a
  /// "stop loops and switch" confirmation stands for. A stopped engine holds
  /// no takes to measure, so every change is open.
  LooperModeGate looperModeGate(LooperMode mode) => _intendRunning
      ? _engine.looperModeGate(mode.toEngine).toRepo
      : LooperModeGate.open;

  /// [looperModeGate] with the tracks behind it: the tracks to clear when
  /// the lengths do not fit (the engine's fewest), the tracks capturing
  /// (none while a count-in runs: it is cancelled before any take ends), or
  /// the tracks with an armed action.
  LooperModeBlock looperModeBlock(LooperMode mode) {
    final gate = looperModeGate(mode);
    return LooperModeBlock(
      gate,
      channels: switch (gate) {
        LooperModeGate.spans => _engine.looperModeUnfit(mode.toEngine),
        LooperModeGate.capturing when state.transport.countingIn => const [],
        LooperModeGate.capturing => [
          for (final track in state.tracks)
            if (track.isCapturing) track.channel,
        ],
        LooperModeGate.queued => [
          for (final track in state.tracks)
            if (track.pending) track.channel,
        ],
        LooperModeGate.open || LooperModeGate.playing => const [],
      },
    );
  }

  /// Runs the one action that clears what blocks [mode], and returns the
  /// block it acted on.
  ///
  /// Lengths that do not fit: the block's tracks are cleared as one clear,
  /// so one [undo] restores them together (refused by the engine while the
  /// mode they do not fit is in force). A take: a count-in is cancelled, and
  /// with none running each capture ends as the record control's Stop ends
  /// it, kept, where Record timing puts its end (a take whose end is already
  /// armed is left to end: a second Stop would drop that end). An armed
  /// action: every arm is withdrawn.
  /// An open or playing gate has nothing to clear. The mode is not switched
  /// here: a capture ends later, so the caller switches once
  /// [looperModeGate] opens.
  LooperModeBlock clearLooperModeBlock(LooperMode mode) {
    final block = looperModeBlock(mode);
    switch (block.gate) {
      case LooperModeGate.spans:
        _clearTracks(block.channels, all: false);
      case LooperModeGate.capturing:
        cancelCountIn();
        for (final track in state.tracks) {
          if (block.channels.contains(track.channel) && !track.pending) {
            stopRecordControl(channel: track.channel);
          }
        }
      case LooperModeGate.queued:
        for (final channel in block.channels) {
          cancelArm(channel: channel);
        }
      case LooperModeGate.open || LooperModeGate.playing:
        break;
    }
    return block;
  }

  /// What [crownPrimary] would do with [channel] now: open, the reason
  /// it is refused, or `playing`, the answer a "stop and switch" confirmation
  /// stands for. A stopped engine holds no takes to measure: open.
  LooperModeGate timingTrackGate({required int channel}) => _intendRunning
      ? _engine.timingTrackGate(channel: channel).toRepo
      : LooperModeGate.open;

  /// Crowns [channel] the primary track — the explicit timing handoff (D18).
  /// In Sync and Band its take becomes the shared loop: the playing tracks
  /// stop, and no recording changes. Held until the next start when the
  /// engine is not running (see [_pendingCrown]). There is no "un-crown"
  /// call: the engine crowns the first completed take by itself and clears
  /// the crown when the session empties, so moving it explicitly means
  /// crowning a different channel.
  EngineResult crownPrimary({required int channel}) {
    if (!_intendRunning) {
      _pendingCrown = channel;
      return EngineResult.ok;
    }
    _pendingCrown = null;
    return _engine.crownPrimary(channel: channel).toRepo;
  }

  /// Marks [channels] as Band's rhythm tracks (SEG-203): they play together,
  /// and every other track is a section, one at a time. It moves no take and
  /// starts or stops nothing: a playing track that becomes a section stops at
  /// the next section change. Kept across a restart and saved with the
  /// session.
  EngineResult setRhythmTracks(Set<int> channels) {
    if (channels.any((c) => c < 0 || c >= 8)) return EngineResult.invalid;
    _rhythmTracks = Set.unmodifiable(channels);
    final result = _pushRhythmTracks();
    _reproject();
    return result;
  }

  EngineResult _pushRhythmTracks() => _engine
      .setRhythmTracks(mask: _rhythmTracks.fold(0, (mask, c) => mask | 1 << c))
      .toRepo;

  /// Stages a stopped vector or requests one callback-confirmed vector, with
  /// an optional Released vector for restart. Every request sends the whole
  /// vector and confirms all eight slots.
  EngineResult setOneShotSnapshot({
    required bool defaultOneShot,
    required Map<int, bool> trackOverrides,
    ({bool defaultOneShot, Map<int, bool> trackOverrides})? released,
  }) {
    if (trackOverrides.keys.any((c) => c < 0 || c >= 8) ||
        (released?.trackOverrides.keys.any((c) => c < 0 || c >= 8) ?? false)) {
      return EngineResult.invalid;
    }
    final result = _oneShot.request(
      _OneShotIntent(trackOverrides, defaultValue: defaultOneShot),
      restart: released == null
          ? null
          : _OneShotIntent(
              released.trackOverrides,
              defaultValue: released.defaultOneShot,
            ),
    );
    _reproject();
    return result.isOk && _oneShot.settled ? _oneShot.lastResult : result;
  }

  ({EngineResult result, ReceiptCheck? check}) _sendOneShot(
    _OneShotIntent intent,
  ) {
    var admitted = false;
    for (final choice in [false, true]) {
      var mask = 0;
      for (var c = 0; c < 8; c++) {
        if (intent.effective(c) == choice) mask |= 1 << c;
      }
      if (mask == 0) continue;
      final result = _engine.setOneShotMask(channels: mask, oneShot: choice);
      if (!result.isOk) {
        // A refusal after the first group was admitted leaves the vector
        // half-applied: the receipt owes it rather than reporting a refusal.
        return admitted
            ? (
                result: EngineResult.ok,
                check: () =>
                    (verdict: ReceiptVerdict.uncertain, result: result.toRepo),
              )
            : (result: result.toRepo, check: null);
      }
      admitted = true;
    }
    return (
      result: EngineResult.ok,
      // True only after actual callback bits match the whole vector.
      check: () {
        if (!_engine.commandsSettled) return null;
        final tracks = _engine.snapshot().tracks;
        for (var c = 0; c < 8; c++) {
          if (c >= tracks.length || tracks[c].oneShot != intent.effective(c)) {
            return (
              verdict: ReceiptVerdict.uncertain,
              result: EngineResult.invalid,
            );
          }
        }
        return (verdict: ReceiptVerdict.accepted, result: EngineResult.ok);
      },
    );
  }

  /// The accepted Follow tempo default and per-track overrides (#1179).
  bool get defaultFollowTempo => _followTempo.live.defaultValue;

  /// The accepted per-track Follow tempo overrides; absent inherits.
  Map<int, bool> get trackFollowTempoOverrides => _followTempo.live.overrides;

  /// The accepted Pitch default (#1179).
  PitchMode get defaultPitchMode => _pitchMode.live.defaultValue;

  /// The accepted per-track Pitch overrides; absent inherits.
  Map<int, PitchMode> get trackPitchModeOverrides => _pitchMode.live.overrides;

  /// Stages a stopped Follow tempo vector or requests one callback-confirmed
  /// vector (#1179): [defaultFollow] every track inherits, [trackOverrides]
  /// per track (absent inherits). With content on a beat grid and a
  /// following track, a song-tempo change retimes the recorded tracks
  /// ([LooperState.tempoFollow]).
  EngineResult setFollowTempoSettings({
    required bool defaultFollow,
    required Map<int, bool> trackOverrides,
  }) => _requestInherit(
    _followTempo,
    _InheritIntent(trackOverrides, defaultValue: defaultFollow),
  );

  /// Stages or requests the Pitch vector (#1179): what a retime does to a
  /// following track's pitch, [defaultMode] inherited, [trackOverrides] per
  /// track.
  EngineResult setPitchModeSettings({
    required PitchMode defaultMode,
    required Map<int, PitchMode> trackOverrides,
  }) => _requestInherit(
    _pitchMode,
    _InheritIntent(trackOverrides, defaultValue: defaultMode),
  );

  /// The accepted Quantize default (SEG-306).
  LoopQuantize get defaultLoopQuantize => _loopQuantize.live.defaultValue;

  /// The accepted per-track Quantize settings; absent inherits.
  Map<int, LoopQuantize> get trackLoopQuantizeOverrides =>
      _loopQuantize.live.overrides;

  /// Stages or requests the Quantize vector (SEG-306): [defaultValue]
  /// inherited, [trackOverrides] per track. The takes are kept;
  /// `Track.loopQuantizeState` says when a corrected copy sounds.
  EngineResult setLoopQuantizeSettings({
    required LoopQuantize defaultValue,
    required Map<int, LoopQuantize> trackOverrides,
  }) => defaultValue.isValid && trackOverrides.values.every((v) => v.isValid)
      ? _requestInherit(
          _loopQuantize,
          _InheritIntent(trackOverrides, defaultValue: defaultValue),
        )
      : EngineResult.invalid;

  /// No Quantize vector is awaiting its callback receipt (SEG-306).
  bool get loopQuantizeSettingsSettled => _loopQuantize.settled;

  /// An uncertain Quantize receipt owes its vector until Retry or a restart.
  bool get loopQuantizeRecoveryRequired => _loopQuantize.recoveryRequired;

  /// Quantize refusals and autonomous restart uncertainty.
  Stream<EngineResult> get loopQuantizeFailures => _loopQuantize.failures;

  /// The durable Quantize vector a restart replays and a session captures.
  ({LoopQuantize defaultValue, Map<int, LoopQuantize> trackOverrides})
  get loopQuantizeRestartIntent => (
    defaultValue: _loopQuantize.restart.defaultValue,
    trackOverrides: _loopQuantize.restart.overrides,
  );

  /// Waits for the Quantize callback receipt, with a lifetime-bound timeout.
  Future<EngineResult> settleLoopQuantize({
    Duration pollInterval = const Duration(milliseconds: 10),
    int attempts = 50,
  }) => _loopQuantize.settle(pollInterval: pollInterval, attempts: attempts);

  /// Retry re-requests the owed Quantize vector while running and stages it
  /// stopped.
  EngineResult recoverLoopQuantizeSettings() {
    final result = _loopQuantize.recover();
    _reproject();
    return result;
  }

  EngineResult _requestInherit<V extends Object>(
    SettingsReceipt<_InheritIntent<V>> receipt,
    _InheritIntent<V> intent,
  ) {
    if (intent.overrides.keys.any((c) => c < 0 || c >= 8)) {
      return EngineResult.invalid;
    }
    final result = receipt.request(intent);
    _reproject();
    return result.isOk && receipt.settled ? receipt.lastResult : result;
  }

  /// Sends the parts of an inherit vector the engine does not already hold:
  /// the default, then each track's override (null inherits). Accepted once
  /// every request's callback result is OK; a refusal after a part was
  /// admitted, or a failed result, leaves the vector owed.
  ({EngineResult result, ReceiptCheck? check}) _sendInherit<V extends Object>(
    _InheritIntent<V> intent, {
    required (V, List<V?>) Function(EngineSnapshot) published,
    required RequestAdmission Function(int? channel, V? value) post,
  }) {
    final (current, overrides) = published(_engine.snapshot());
    final sends = <(int?, V?)>[
      if (current != intent.defaultValue) (null, intent.defaultValue),
      for (var c = 0; c < overrides.length && c < 8; c++)
        if (overrides[c] != intent.overrides[c]) (c, intent.overrides[c]),
    ];
    final results = <int, EngineResult?>{};
    for (final (channel, value) in sends) {
      final admission = post(channel, value);
      if (!admission.result.isOk) {
        return results.isEmpty
            ? (result: admission.result.toRepo, check: null)
            : (
                result: EngineResult.ok,
                check: () => (
                  verdict: ReceiptVerdict.uncertain,
                  result: admission.result.toRepo,
                ),
              );
      }
      results[admission.request] = null;
    }
    return (
      result: EngineResult.ok,
      check: () {
        for (final request in results.keys) {
          results[request] ??= _engine.readRequestResult(request)?.toRepo;
        }
        if (results.values.any((r) => r == null)) return null;
        return results.values.every((r) => r!.isOk)
            ? (verdict: ReceiptVerdict.accepted, result: EngineResult.ok)
            : (verdict: ReceiptVerdict.uncertain, result: EngineResult.invalid);
      },
    );
  }

  /// No Follow tempo vector is awaiting its callback receipt (#1179).
  bool get followTempoSettingsSettled => _followTempo.settled;

  /// An uncertain Follow tempo receipt owes its vector until Retry or a
  /// restart.
  bool get followTempoRecoveryRequired => _followTempo.recoveryRequired;

  /// Follow tempo refusals and autonomous restart uncertainty.
  Stream<EngineResult> get followTempoFailures => _followTempo.failures;

  /// The durable Follow tempo vector a restart replays and a session captures.
  ({bool defaultFollow, Map<int, bool> trackOverrides})
  get followTempoRestartIntent => (
    defaultFollow: _followTempo.restart.defaultValue,
    trackOverrides: _followTempo.restart.overrides,
  );

  /// Waits for the Follow tempo callback receipt, with a lifetime-bound
  /// timeout.
  Future<EngineResult> settleFollowTempo({
    Duration pollInterval = const Duration(milliseconds: 10),
    int attempts = 50,
  }) => _followTempo.settle(pollInterval: pollInterval, attempts: attempts);

  /// Retry re-requests the owed Follow tempo vector while running and stages it
  /// stopped.
  EngineResult recoverFollowTempoSettings() {
    final result = _followTempo.recover();
    _reproject();
    return result;
  }

  /// No Pitch vector is awaiting its callback receipt (#1179).
  bool get pitchModeSettingsSettled => _pitchMode.settled;

  /// An uncertain Pitch receipt owes its vector until Retry or a restart.
  bool get pitchModeRecoveryRequired => _pitchMode.recoveryRequired;

  /// Pitch refusals and autonomous restart uncertainty.
  Stream<EngineResult> get pitchModeFailures => _pitchMode.failures;

  /// The durable Pitch vector a restart replays and a session captures.
  ({PitchMode defaultMode, Map<int, PitchMode> trackOverrides})
  get pitchModeRestartIntent => (
    defaultMode: _pitchMode.restart.defaultValue,
    trackOverrides: _pitchMode.restart.overrides,
  );

  /// Waits for the Pitch callback receipt, with a lifetime-bound timeout.
  Future<EngineResult> settlePitchMode({
    Duration pollInterval = const Duration(milliseconds: 10),
    int attempts = 50,
  }) => _pitchMode.settle(pollInterval: pollInterval, attempts: attempts);

  /// Retry re-requests the owed Pitch vector while running and stages it
  /// stopped.
  EngineResult recoverPitchModeSettings() {
    final result = _pitchMode.recover();
    _reproject();
    return result;
  }

  /// No playback vector is awaiting its callback receipt.
  bool get oneShotSettingsSettled => _oneShot.settled;

  /// Waits for a callback receipt, with a lifetime-bound timeout.
  Future<EngineResult> settleOneShot({
    Duration pollInterval = const Duration(milliseconds: 10),
    int attempts = 50,
  }) => _oneShot.settle(pollInterval: pollInterval, attempts: attempts);

  /// Retry re-requests the owed vector while running and stages it stopped.
  EngineResult recoverOneShotSettings() {
    final result = _oneShot.recover();
    _reproject();
    return result;
  }

  void _requireSessionSetting(EngineResult result) {
    if (!result.isOk) {
      throw StateError('session setting could not be restored: ${result.name}');
    }
  }

  /// Releases the repository and the underlying engine.
  Future<void> dispose() async {
    _endLatencyWait(const LatencyResult(LatencyOutcome.cancelled));
    _renderJob?.release();
    _retireEngineLifetime();
    await _stopPollingAndClose();
    _engine.dispose();
  }

  Future<void> _stopPollingAndClose() async {
    _stopPolling();
    _stopReconnectPolling();
    for (final window in _paramAnnounceWindows.values) {
      window.cancel();
    }
    _paramAnnounceWindows.clear();
    _paramAnnounceDirty.clear();
    // Not awaited: a sink with no listener may never report done.
    unawaited(_engineSnapshots?.close());
    await _meterLevels.close();
    await _playheads.close();
    await _monitorChanges.close();
    await _monitorParamChanges.close();
    await _fxReplayConfirmed.close();
    await _rigReplaced.close();
    await _recoveryRefusals.close();
    await _timing.dispose();
    await _length.dispose();
    await _clickMode.dispose();
    await _clickVolume.dispose();
    await _recordStart.dispose();
    await _followTempo.dispose();
    await _pitchMode.dispose();
    await _loopQuantize.dispose();
    await _recordingInputRequired.close();
    await _recordRefusals.close();
    await _memoryRefusals.close();
    await _overdubRefusals.close();
    await _speedRecordRefusals.close();
    await _transposeRecordRefusals.close();
    await _fxTakePrinted.close();
    await _lengthHistoryRefusals.close();
    await _tapTempoRefusals.close();
    await _outputFaults.close();
    await _takeSnaps.close();
    await _mixSettingsFailures.close();
    await _mixChanges.close();
    await _mix.dispose();
    await _clock.dispose();
    await _clockOutputs?.dispose();
    await _sessionTempoSkipped.close();
    await _controller.close();
  }
}

/// The crown the screens draw for an engine whose designation is
/// [designation] over [tracks]: the designated track when it holds a
/// completed take, else the lowest track that does, else `-1`.
///
/// The engine keeps the designation through the primary's own clear while a
/// sibling still holds audio (its re-record re-establishes it — D18), so the
/// raw field can name an empty track; a completed take is any state but
/// empty and recording — a take still being defined is not a recording yet.
int resolvedPrimaryTrack(int designation, List<TrackSnapshot> tracks) {
  bool completed(int channel) {
    if (channel < 0 || channel >= tracks.length) return false;
    final state = tracks[channel].state;
    return state != engine.TrackState.empty &&
        state != engine.TrackState.recording;
  }

  if (completed(designation)) return designation;
  for (var channel = 0; channel < tracks.length; channel++) {
    if (completed(channel)) return channel;
  }
  return -1;
}

/// The steady facts a track's recorded shape is a function of — see
/// [LooperRepository.readTrackWaveform]. Equal keys mean nothing about the
/// content changed; a playhead tick, a level tick, a mute or a volume change
/// move none of these.
class _WaveformKey extends Equatable {
  const new({
    required this.state,
    required this.lengthFrames,
    required this.undoDepth,
    required this.redoDepth,
    required this.clearRestore,
  });

  factory of(Track track) => _WaveformKey(
    state: track.state,
    lengthFrames: track.lengthFrames,
    undoDepth: track.undoDepth,
    redoDepth: track.redoDepth,
    clearRestore: track.clearRestore,
  );

  final TrackState state;
  final int lengthFrames;
  final int undoDepth;
  final int redoDepth;
  final bool clearRestore;

  @override
  List<Object?> get props => [
    state,
    lengthFrames,
    undoDepth,
    redoDepth,
    clearRestore,
  ];
}

/// One cached waveform read with the sweep it is waiting on.
class _WaveformRead {
  new(this.key, this.samples, {required this.sweepFrom})
    : lastProgress = sweepFrom;

  final _WaveformKey key;
  Float32List samples;

  /// The playhead position the last key change was read at, and how many
  /// times the playhead has wrapped since: the buffer is fully rewritten
  /// once the head has passed [sweepFrom] again on a later lap.
  final double sweepFrom;
  int wraps = 0;
  double lastProgress;

  /// Whether the sweep has completed since the key change.
  bool swept = false;
}

class _MixIntent {
  new({
    required Map<int, double> pans,
    required Map<int, double> trackLevels,
    required Map<int, bool> solos,
    required Map<(int, int), double> levels,
    required Map<(int, int), double> images,
    required Map<(int, int), double> balances,
    required Map<int, double> monitorLevels,
    required this.input,
    required this.output,
    required Map<(int, int), int> inputs,
    required Map<(int, int), int> routes,
    required Map<int, int> counts,
  }) : inputs = Map.of(inputs),
       routes = Map.of(routes),
       counts = Map.of(counts),
       pans = Map.of(pans),
       trackLevels = Map.of(trackLevels),
       solos = Map.of(solos),
       levels = Map.of(levels),
       images = Map.of(images),
       balances = Map.of(balances),
       monitorLevels = Map.of(monitorLevels);
  final Map<int, double> pans;
  final Map<int, double> trackLevels;
  final Map<int, bool> solos;
  final Map<(int, int), double> levels;
  final Map<(int, int), double> images;
  final Map<(int, int), double> balances;
  final Map<int, double> monitorLevels;
  final Map<(int, int), int> inputs;
  final Map<(int, int), int> routes;
  final Map<int, int> counts;
  InputSetup input;
  OutputSetup output;
  StereoMix laneMix((int, int) key) =>
      (gain: levels[key] ?? 1, pan: pans[key.$1] ?? 0);
  StereoMix laneImage((int, int) key) =>
      (gain: balances[key] ?? 1, pan: images[key] ?? 0);
  StereoMix monitorMix(int i) => (
    gain: (monitorLevels[i] ?? 1) * input.balanceGainOf(i),
    pan: input.effectivePanOf(i),
  );
}

class _PendingImage {
  new(
    this.revision,
    this.images,
    this.balances,
    this.sources,
    this.inputs,
    this.inherited,
    this.inheritedInputs,
    this.inheritedHandles, {
    required this.clearOnCommit,
    this.printed = const {},
  });
  final int revision;
  final Map<(int, int), double> images;
  final Map<(int, int), double> balances;
  final Map<(int, int), int> sources;
  final Set<int> inputs;
  final Map<int, List<TrackEffect>> inherited;
  final Map<int, int> inheritedInputs;
  final Map<int, Map<String, PluginSlotHandle>> inheritedHandles;
  final bool clearOnCommit;

  /// The lanes whose Post entries the press recorded into the take, since
  /// they did not fit live (#1713).
  final Set<int> printed;
}

/// What one effect charges, in nanoseconds a frame.
class _FxCharge {
  const new(this.ns, [this.when = const []]);

  final int ns;

  /// For each switch it needs that alternates, the sides that have it on
  /// ([FxStates]).
  final List<int> when;

  bool runsIn(int state) => when.every((sides) => sides & state != 0);
}

/// What the effects of one job charge together, by state ([FxStates]).
class _FxCost {
  int _always = 0;
  final List<_FxCharge> _sometimes = [];

  void add(Iterable<_FxCharge> charges) {
    for (final charge in charges) {
      if (charge.when.isEmpty) {
        _always += charge.ns;
      } else {
        _sometimes.add(charge);
      }
    }
  }

  int at(int state) {
    var ns = _always;
    for (final charge in _sometimes) {
      if (charge.runsIn(state)) ns += charge.ns;
    }
    return ns;
  }
}

/// What the effects are weighed at: the rate, the block length and the
/// effects workers beside the callback.
typedef _FxSetting = ({int rate, int period, int workers});

/// A Record press that waits to be made ([LooperRepository.record]).
class _WaitingRecord {
  new(this.channel, {required this.refused});

  final int channel;

  /// Whether the engine has refused the press once (#1146), rather than the
  /// press waiting for its track to be emptied.
  final bool refused;

  /// Polls waited, without the ring settling or for the rest of the rig.
  int polls = 0;

  /// Whether the track was no fresh target any more when the press was made.
  bool superseded = false;
}

/// A Clear all waiting for the audio ([LooperRepository.clearAllReady]).
class _ClearAllWait {
  final ready = Completer<bool>();

  /// Polls waited, the transport open, without the ring settling.
  int polls = 0;
}

class _FxPreparationRefused implements Exception {
  const new(this.result);

  final EngineResult result;
}

/// A Loop setting with the inherit grammar (Follow tempo, Pitch, Quantize):
/// the default every track inherits and per-track overrides.
final class _InheritIntent<V extends Object> {
  new(Map<int, V> overrides, {required this.defaultValue})
    : overrides = Map.unmodifiable(overrides);
  final V defaultValue;
  final Map<int, V> overrides;
}

final class _OneShotIntent {
  new(Map<int, bool> overrides, {required this.defaultValue})
    : overrides = Map.unmodifiable(overrides);
  final bool defaultValue;
  final Map<int, bool> overrides;
  bool effective(int channel) => overrides[channel] ?? defaultValue;
}

/// A cable measurement waiting for its result.
class _LatencyWait {
  new(this.request, this.timeout);

  final int request;
  final Timer timeout;
  final Completer<LatencyResult> completer = Completer<LatencyResult>();

  /// Whether a snapshot has carried this request yet.
  bool seen = false;
}
