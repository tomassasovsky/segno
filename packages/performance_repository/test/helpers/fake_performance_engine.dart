import 'dart:typed_data';

import 'package:segno_engine/segno_engine.dart';
import 'package:segno_engine/testing.dart';

class _FakeLane {
  double volume = 1;
  double pan = 0;
  bool muted = false;
  int lengthFrames = 0;
  Float32List pcm = Float32List(0);

  /// The take's heard image (#1713), interleaved stereo; empty for none.
  Float32List heard = Float32List(0);

  /// What the lane plays (#1713).
  LaneSource source = LaneSource.heard;
}

class _FakeTrack {
  bool layerInFlight = false;

  /// The content revision: every seed is a write and raises it.
  int audioRev = 0;
  TrackState state = TrackState.empty;
  double volume = 1;
  bool muted = false;
  bool solo = false;
  int multiple = 1;
  int settledTakeId = 0;
  final List<_FakeLane> lanes = [];
}

/// A controllable in-memory [AudioEngine] for `performance_repository` tests:
/// models per-lane PCM/state closely enough to exercise arm/disarm/
/// persistLiveLanes without the native engine, plus the perf-capture surface
/// (armed flag, captureDir, forced result codes).
class FakePerformanceEngine
    with
        SimulatedInstruments,
        SimulatedClockSync,
        SimulatedListeningCopy,
        SimulatedRemake,
        CopiedHolds
    implements AudioEngine {
  new({this.sampleRate = 48000});

  // The audition voice (#1178): records what it was asked to play and
  // answers peaks through [peaksOf].

  /// Every file [auditionStartFile] was asked to play.
  final List<String> auditionPaths = [];

  /// Every `(path, buckets)` [filePeaks] was asked for.
  final List<(String, int)> peaksRequests = [];

  /// What [filePeaks] answers; null answers no peaks.
  Float32List? Function(String path, int buckets)? peaksOf;

  @override
  Future<AuditionStart> auditionStartFile(
    String path, {
    bool Function()? stillWanted,
  }) async {
    auditionPaths.add(path);
    return const AuditionStart(result: EngineResult.ok);
  }

  @override
  EngineResult auditionStop() => EngineResult.ok;

  @override
  AuditionState auditionState() => const AuditionState();

  @override
  Future<Float32List?> filePeaks(String path, {required int buckets}) async {
    peaksRequests.add((path, buckets));
    return peaksOf?.call(path, buckets);
  }

  final int sampleRate;

  final List<_FakeTrack> _tracks = List.generate(4, (_) => _FakeTrack());

  int masterLengthFrames = 0;
  int mixRevision = 0;
  int masterPositionFrames = 0;
  double masterGain = 1;
  int recordOffsetFrames = 0;

  /// Tempo the snapshot reports; `0` models "no tempo set" (the engine's
  /// own at-rest default).
  double tempoBpm = 0;

  bool perfArmed = false;
  bool perfArmQueues = false;
  bool perfArmPending = false;
  void Function()? onPerfArmQueued;
  String? lastPerfCaptureDir;

  /// The target of the most recent perfArm.
  PerfTarget? lastPerfTarget;
  EngineResult perfArmResult = EngineResult.ok;
  EngineResult perfDisarmResult = EngineResult.ok;
  int perfArmCalls = 0;
  int perfDisarmCalls = 0;
  int perfFrames = 0;
  int perfOverruns = 0;

  /// Frames of silence the drain substituted into the take (#710) — the
  /// half of the glitch story a ring overrun does not explain.
  int perfZeroFilledFrames = 0;

  /// Whether the engine still writes loops of the take it stopped.
  bool perfSaving = false;

  /// Whether the drain thread reports it self-stopped on a failed write.
  bool perfStopped = false;

  /// Why the take stopped, as the snapshot reports it (#1198).
  PerfStopReason perfStopReason = PerfStopReason.none;

  /// Seeds track [channel] lane [lane] with settled [pcm] (state defaults to
  /// [TrackState.playing] — a settled, exportable lane).
  void seedLane(
    int channel,
    int lane,
    Float32List pcm, {
    TrackState trackState = TrackState.playing,
    double volume = 1,
    bool muted = false,
    bool solo = false,
    int multiple = 1,
    int settledTakeId = 0,
    double laneVolume = 1,
    double lanePan = 0,
    bool laneMuted = false,
    Float32List? heard,
    LaneSource source = LaneSource.heard,
  }) {
    final track = _tracks[channel]
      ..state = trackState
      ..audioRev += 1
      ..volume = volume
      ..muted = muted
      ..solo = solo
      ..multiple = multiple
      ..settledTakeId = settledTakeId;
    while (track.lanes.length <= lane) {
      track.lanes.add(_FakeLane());
    }
    track.lanes[lane]
      ..volume = laneVolume
      ..pan = lanePan
      ..muted = laneMuted
      ..pcm = pcm
      ..heard = heard ?? Float32List(0)
      ..source = source
      ..lengthFrames = pcm.length;
  }

  /// Whether an overdub of [channel] is still being finished.
  void setLayerInFlight(int channel, {required bool inFlight}) =>
      _tracks[channel].layerInFlight = inFlight;

  /// Marks track [channel] as mid-capture (no stable PCM), ensuring it has
  /// [lanes] active lanes, by putting the whole track in [state] — either
  /// [TrackState.overdubbing] (the default) or [TrackState.recording]. The
  /// fake's `_writeSettledLoops`-equivalent rule treats both identically,
  /// matching the production repository.
  void markCapturing(
    int channel, {
    int lanes = 1,
    TrackState state = TrackState.overdubbing,
  }) {
    final track = _tracks[channel]
      ..state = state
      ..audioRev += 1;
    while (track.lanes.length < lanes) {
      track.lanes.add(_FakeLane());
    }
  }

  @override
  CallbackTelemetry callbackTelemetry() => CallbackTelemetry.empty;

  @override
  FxWorkersTelemetry fxWorkersTelemetry() => FxWorkersTelemetry(
    requested: fxWorkersRequested,
    running: fxWorkersRunning,
  );

  /// What [setFxWorkers] last asked for.
  int fxWorkersRequested = 0;

  /// What [fxWorkersTelemetry] reports running.
  int fxWorkersRunning = 0;

  @override
  EngineResult setFxWorkers({required int count, List<int>? cores}) {
    fxWorkersRequested = count;
    return EngineResult.ok;
  }

  @override
  bool get commandsSettled => true;

  @override
  EngineSnapshot snapshot() => EngineSnapshot(
    mixRevision: mixRevision,
    isRunning: true,
    sampleRate: sampleRate,
    bufferFrames: 128,
    framesProcessed: 0,
    xrunCount: 0,
    inputRms: 0,
    inputPeak: 0,
    outputRms: 0,
    latencyState: LatencyState.idle,
    measuredLatencyMs: -1,
    masterLengthFrames: masterLengthFrames,
    masterPositionFrames: masterPositionFrames,
    masterGain: masterGain,
    recordOffsetFrames: recordOffsetFrames,
    tempoBpm: tempoBpm,
    isPerfArmed: perfArmed,
    isPerfSaving: perfSaving,
    perfFrames: perfFrames,
    perfOverruns: perfOverruns,
    perfZeroFilledFrames: perfZeroFilledFrames,
    perfStopped: perfStopped,
    perfStopReason: perfStopReason,
    perfFollowOutput: perfArmed
        ? armedFollowOutput
        : (perfFollowOutput ?? false),
    perfCaptureBus: perfCaptureBus,
    perfCaptureMask: perfArmed ? perfCaptureMask : 0,
    perfOutputEnabledMask: perfOutputEnabledMask,
    perfOutputLevel: perfOutputLevel,
    perfOutputMuted: perfOutputMuted,
    outputBusCount: outputLevels.length,
    outputLevels: outputLevels,
    outputMuted: outputMuted,
    tracks: [
      for (final t in _tracks)
        TrackSnapshot(
          state: t.state,
          layerInFlight: t.layerInFlight,
          volume: t.volume,
          muted: t.muted,
          solo: t.solo,
          lengthFrames: t.lanes.isEmpty ? 0 : t.lanes[0].lengthFrames,
          undoDepth: 0,
          rms: 0,
          peak: 0,
          multiple: t.multiple,
          settledTakeId: t.settledTakeId,
          lanes: [
            for (final l in t.lanes)
              LaneSnapshot(
                inputChannel: 0,
                outputMask: 0x3,
                volume: l.volume,
                pan: l.pan,
                muted: l.muted,
                lengthFrames: l.lengthFrames,
                rms: 0,
                peak: 0,
                heard: l.heard.isNotEmpty,
                source: l.source,
              ),
          ],
        ),
    ],
  );

  @override
  Float32List exportTrack(int channel) => _tracks[channel].lanes.isEmpty
      ? Float32List(0)
      : Float32List.fromList(_tracks[channel].lanes[0].pcm);

  @override
  Float32List exportTrackLane(int channel, int lane) {
    final lanes = _tracks[channel].lanes;
    if (lane < 0 || lane >= lanes.length) return Float32List(0);
    return Float32List.fromList(lanes[lane].pcm);
  }

  @override
  EngineResult importTrack(int channel, Float32List pcm) => EngineResult.ok;

  @override
  EngineResult importSpan(int channel, int spanFrames) => EngineResult.ok;

  @override
  EngineResult importAnchor(int channel, int anchorLap) => EngineResult.ok;

  @override
  EngineResult importTrackLane(int channel, int lane, Float32List pcm) =>
      EngineResult.ok;

  @override
  Float32List exportTrackLaneHeard(int channel, int lane) {
    final lanes = _tracks[channel].lanes;
    if (lane < 0 || lane >= lanes.length) return Float32List(0);
    return Float32List.fromList(lanes[lane].heard);
  }

  @override
  Float32List exportLayer(int channel, int lane, int ordinal) =>
      ordinal == 0 ? exportTrackLane(channel, lane) : Float32List(0);

  @override
  Float32List exportLayerHeard(int channel, int lane, int ordinal) =>
      ordinal == 0 ? exportTrackLaneHeard(channel, lane) : Float32List(0);

  @override
  int trackAudioRev(int channel) => _tracks[channel].audioRev;

  @override
  EngineResult beginLayer(
    int channel,
    int lane,
    int ordinal, {
    required int frames,
    RecordedRate? recordedAt,
    bool heard = false,
  }) => EngineResult.ok;

  @override
  EngineResult writeLayer(
    int channel,
    int lane,
    int ordinal,
    Float32List pcm, {
    bool heard = false,
  }) => EngineResult.ok;

  @override
  EngineResult releaseLoops() => EngineResult.ok;

  @override
  int? sessionRoom({bool loops = false}) => null;

  @override
  int importBytes(int frames, {RecordedRate? recordedAt, bool heard = false}) =>
      0;

  @override
  TrackHistory exportHistory(int channel) => TrackHistory.none;

  @override
  List<int> exportImageKeys(int channel) => const [];

  @override
  EngineResult finalizeHistory(
    int channel,
    TrackHistory history, {
    required List<int> imageLengths,
  }) => EngineResult.ok;

  @override
  EngineResult commitSession(int baseFrames, {required int loopBeats}) =>
      EngineResult.ok;

  /// The loops the bundle was said to have, by track.
  final Map<int, int> notedLoops = {};

  @override
  void perfNoteLoop(int channel, int rev) => notedLoops[channel] = rev;

  @override
  EngineResult perfArm(PerfTarget target) {
    final captureDir = target.captureDir;
    lastPerfTarget = target;
    perfArmCalls++;
    lastPerfCaptureDir = captureDir;
    if (!perfArmResult.isOk) return perfArmResult;
    if ((perfCaptureBusAtArm ?? perfCaptureBus) < 0) {
      return EngineResult.invalid;
    }
    if (perfArmQueues) {
      perfArmPending = true;
      onPerfArmQueued?.call();
      return EngineResult.ok;
    }
    _acknowledgePerfArm();
    return EngineResult.ok;
  }

  /// Models the callback consuming a previously queued arm command.
  void acknowledgePerfArm() {
    if (!perfArmPending) return;
    perfArmPending = false;
    _acknowledgePerfArm();
  }

  void _acknowledgePerfArm() {
    // The real engine settles the captured destination INSIDE the arm, from
    // the output gate as it stands then; this models a rig whose gate moved
    // while the caller was exporting lanes and writing the manifest.
    if (perfCaptureBusAtArm != null) perfCaptureBus = perfCaptureBusAtArm!;
    if (perfCaptureBus < 0) return;
    armedFollowOutput = perfFollowOutputAtArm ?? (perfFollowOutput ?? false);
    frozenOutputChain =
        outputChainAtArm ?? outputChains[perfCaptureBus] ?? outputChain;
    perfArmed = true;
    perfCaptureMask = 0x3 << (2 * perfCaptureBus);
    perfOutputLevel = perfCaptureBus < outputLevels.length
        ? outputLevels[perfCaptureBus]
        : 1;
    perfOutputMuted =
        perfCaptureBus < outputMuted.length && outputMuted[perfCaptureBus];
  }

  @override
  EngineResult perfDisarm() {
    perfDisarmCalls++;
    if (!perfDisarmResult.isOk) return perfDisarmResult;
    perfArmed = false;
    perfArmPending = false;
    return EngineResult.ok;
  }

  @override
  VolumeSpace? volumeSpace(String path) => freeBytes == null
      ? null
      : VolumeSpace(totalBytes: totalBytes, freeBytes: freeBytes!);

  /// What [volumeSpace] reports as free; `null` models a platform that
  /// cannot answer.
  int? freeBytes = 1 << 40;

  /// What [volumeSpace] reports as the volume's size.
  int totalBytes = 2 << 40;

  int renderBeginCalls = 0;
  String? lastRenderCaptureDir;
  EngineResult renderBeginResult = EngineResult.ok;
  List<PerformanceRenderTrackStatus> mockRenderTrackStatuses = const [];
  bool _renderStarted = false;

  @override
  EngineResult renderBegin(String captureDir) {
    renderBeginCalls++;
    lastRenderCaptureDir = captureDir;
    if (!renderBeginResult.isOk) return renderBeginResult;
    _renderStarted = true;
    final after = renderProgressAfterBegin;
    if (after != null) renderProgress = after;
    return EngineResult.ok;
  }

  /// When set, a successful [renderBegin] swaps [renderProgress] to this
  /// value — modeling the real engine, where a render that just began
  /// immediately reports in-flight progress. Left `null`, [renderProgress]
  /// stays whatever the test seeded (the pre-existing behavior).
  PerformanceRenderProgress? renderProgressAfterBegin;

  /// Progress reported by [renderPoll] — set an in-flight value (`done:
  /// false`) to exercise `arm()`'s render-window refusal.
  PerformanceRenderProgress renderProgress = PerformanceRenderProgress.empty;

  @override
  PerformanceRenderProgress renderPoll() => renderProgress;

  @override
  List<PerformanceRenderTrackStatus> renderTrackStatuses() =>
      _renderStarted ? mockRenderTrackStatuses : const [];

  /// How many times [renderCancel] ran.
  int renderCancelCalls = 0;

  @override
  EngineResult renderCancel() {
    renderCancelCalls++;
    _renderStarted = false;
    renderProgress = PerformanceRenderProgress.empty;
    return EngineResult.ok;
  }

  // ---- shared render recipe (#1202): not modelled by this fake ----

  @override
  RenderMeasurement measureRender(RenderRequest request) =>
      (result: EngineResult.unsupported, plan: null);

  @override
  RenderAdmission beginRender(RenderRequest request) =>
      (result: EngineResult.unsupported, job: 0);

  @override
  RenderJobStatus? pollRender(int job) => null;

  @override
  Float32List? copyRender(int job, {required int maxFrames}) => null;

  @override
  EngineResult cancelRender(int job) => EngineResult.invalid;

  @override
  RequestAdmission bounce(BounceRequest request) =>
      (result: EngineResult.unsupported, request: 0);

  @override
  RequestAdmission importAudio(ImportRequest request) =>
      (result: EngineResult.unsupported, request: 0);

  @override
  RequestAdmission recoverBounce(BounceRecovery request) =>
      (result: EngineResult.invalid, request: 0);

  @override
  BounceGroup? bounceGroup({required int channel, required bool redo}) => null;

  @override
  EngineResult withdrawBounce({required int channel}) => EngineResult.invalid;

  // ---- unused by PerformanceRepository: inert defaults ----
  @override
  String get version => 'fake';
  @override
  String get deviceName => 'fake';
  @override
  EngineResult start(EngineConfig config) => EngineResult.ok;
  @override
  EngineResult stop() => EngineResult.ok;
  @override
  ReopenResult reopen(EngineConfig config) => (
    result: EngineResult.ok,
    outcome: ReopenOutcome.retained,
    droppedTracks: 0,
    openedRate: 0,
  );
  @override
  LoopbackInfo detectLoopback() => const LoopbackInfo.none();
  @override
  Future<InterfaceInputsInfo> readInterfaceInputs(
    String captureDeviceId,
  ) async => const InterfaceInputsInfo.none();
  @override
  Future<EngineResult> setInterfaceInput(
    String captureDeviceId, {
    required InterfaceControl control,
    required int index,
    required int value,
  }) async => EngineResult.invalid;
  @override
  List<AudioDevice> enumerateDevices() => const [];
  @override
  EngineResult measureLatencyPath({
    required int output,
    required int input,
    required double amplitude,
    required int request,
  }) => EngineResult.ok;
  @override
  EngineResult cancelLatency({required int request}) => EngineResult.ok;

  // This capture harness does not apply structural FX or host plugins.
  // Refuse those operations instead of reporting a fictitious publication.
  @override
  EngineResult setFxRecipe({
    required FxOwner owner,
    required FxRecipe recipe,
    required int revision,
    int channel = 0,
    int lane = 0,
  }) => EngineResult.invalid;

  @override
  int fxRecipeRevision({
    required FxOwner owner,
    int channel = 0,
    int lane = 0,
  }) => 0;

  @override
  PluginSlotHandle? preparePlugin({required String pluginId}) => null;

  @override
  EngineResult discardPreparedPlugin(PluginSlotHandle slot) =>
      EngineResult.invalid;

  @override
  EngineResult preparePluginParam(
    PluginSlotHandle slot,
    int paramId,
    double value,
  ) => EngineResult.invalid;
  @override
  EngineResult record({int channel = 0}) => EngineResult.ok;

  @override
  EngineResult recordWithImage(RecordImage image, {int channel = 0}) {
    if (!image.isValid) return EngineResult.invalid;
    return record(channel: channel);
  }

  @override
  RequestAdmission toggleFade({
    required int channel,
    required double seconds,
  }) => (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission fadeTo({
    required int channel,
    required bool fadeIn,
    required double seconds,
  }) => (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission installFade({
    required int channel,
    required FadeImage image,
  }) => (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission toggleReverse({required int channel}) =>
      (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission editLength({
    required int channel,
    required LengthEdit edit,
  }) => (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission installReverse({
    required int channel,
    required bool reversed,
  }) => (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission setSpeed(SpeedFactor factor) =>
      (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission transposeStep({required int channel, required int delta}) =>
      (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission installTranspose({
    required int channel,
    required int semitones,
  }) => (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission setTransposeBypass({required bool bypassed}) =>
      (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission setFollowTempo({int? channel, bool? follow}) =>
      (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission setPitchMode({int? channel, PitchMode? mode}) =>
      (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission setLoopQuantize({int? channel, LoopQuantize? value}) =>
      (result: EngineResult.invalid, request: 0);

  @override
  RequestAdmission setLoopQuantizeBypass({required bool bypassed}) =>
      (result: EngineResult.invalid, request: 0);

  @override
  EngineResult? readRequestResult(int request) => EngineResult.invalid;

  @override
  EngineResult setMix(EngineMixSettings settings) {
    if (!settings.isValid) return EngineResult.invalid;
    mixRevision = settings.revision;
    return EngineResult.ok;
  }

  @override
  EngineResult stopTrack({int channel = 0}) => EngineResult.ok;

  @override
  EngineResult stopTrackWhen(
    TrackStop when, {
    int channel = 0,
    double fadeSeconds = 0,
    bool last = false,
  }) => EngineResult.ok;
  @override
  EngineResult spareTail({int channel = 0, int following = 0}) =>
      EngineResult.ok;
  @override
  EngineResult play({int channel = 0, bool aligned = false}) => EngineResult.ok;
  @override
  EngineResult undo({int channel = 0}) => EngineResult.ok;
  @override
  EngineResult redo({int channel = 0}) => EngineResult.ok;
  @override
  EngineResult peel({int channel = 0}) => EngineResult.ok;
  @override
  EngineResult clear({int channel = 0}) => EngineResult.ok;
  @override
  EngineResult clearUndoable({int channel = 0}) => EngineResult.ok;
  @override
  bool undoRestoresClear({int channel = 0}) => false;

  @override
  bool redoReclears({int channel = 0}) => false;

  @override
  bool clearRestorePending({int channel = 0}) => false;

  @override
  bool emptyPending({int channel = 0}) => false;

  @override
  EngineResult historyModeGate({required int channels, required bool redo}) =>
      EngineResult.ok;

  @override
  EngineResult setRecordOffset(int frames) => EngineResult.ok;
  @override
  EngineResult setLaneCount({required int channel, required int count}) =>
      EngineResult.ok;
  @override
  EngineResult setLaneVolume(double volume, {int channel = 0, int lane = 0}) =>
      EngineResult.ok;
  @override
  EngineResult setLaneMute({
    required bool muted,
    int channel = 0,
    int lane = 0,
    bool byStop = false,
  }) => EngineResult.ok;
  @override
  EngineResult setLanePan({
    required double pan,
    int channel = 0,
    int lane = 0,
  }) => EngineResult.ok;
  @override
  EngineResult setTrackSolo({required int channel, required bool solo}) =>
      EngineResult.ok;
  @override
  EngineResult setInputTrim({required int input, required double gain}) =>
      EngineResult.ok;
  @override
  EngineResult setOutputLevel({required int bus, required double level}) =>
      EngineResult.ok;
  @override
  EngineResult setOutputMute({required int bus, required bool muted}) =>
      EngineResult.ok;
  @override
  EngineResult setOutputMono({required int bus, required bool mono}) =>
      EngineResult.ok;
  @override
  EngineResult setOutputBalance({required int bus, required double balance}) =>
      EngineResult.ok;
  @override
  EngineResult cutSound() => EngineResult.ok;

  /// The last policy passed to [setPerfFollowOutput]; reported by
  /// [snapshot] as the policy the next arm freezes.
  bool? perfFollowOutput;
  bool? perfFollowOutputAtArm;
  bool armedFollowOutput = false;

  /// The output bus facts [snapshot] reports (slice 3b), and the
  /// destination a capture would read.
  List<double> outputLevels = const [];
  List<bool> outputMuted = const [];
  int perfCaptureBus = 0;
  int perfCaptureMask = 0;
  int perfOutputEnabledMask = 0xFFFFFFFF;
  double perfOutputLevel = 1;
  bool perfOutputMuted = false;
  OutputFxSnapshot outputChain = const OutputFxSnapshot();
  final Map<int, OutputFxSnapshot> outputChains = {};
  OutputFxSnapshot? outputChainAtArm;
  OutputFxSnapshot frozenOutputChain = const OutputFxSnapshot();

  @override
  OutputFxSnapshot outputFxSnapshot({required int bus}) =>
      perfArmed && bus == perfCaptureBus
      ? frozenOutputChain
      : outputChains[bus] ?? outputChain;

  /// When set, the destination [perfArm] settles on, replacing
  /// [perfCaptureBus] at the arm instant.
  int? perfCaptureBusAtArm;

  @override
  EngineResult setPerfFollowOutput({required bool follow}) {
    perfFollowOutput = follow;
    return EngineResult.ok;
  }

  @override
  EngineResult setLaneInput({
    required int channel,
    required int lane,
    required int inputChannel,
  }) => EngineResult.ok;
  @override
  EngineResult setLaneOutput({
    required int channel,
    required int lane,
    required int mask,
  }) => EngineResult.ok;
  @override
  EngineResult setRecordTimingSettings({
    required RecordTiming defaultTiming,
    required GridDivision rememberedDivision,
    required Map<int, RecordTiming> trackOverrides,
    required int editMask,
  }) => EngineResult.ok;
  @override
  EngineResult setTrackOverdubFeedback({
    required int channel,
    required double? feedback,
  }) => EngineResult.ok;
  @override
  EngineResult setRecDub({required bool enabled}) => EngineResult.ok;

  @override
  EngineResult setTakeSnap({required bool enabled}) => EngineResult.ok;
  @override
  EngineResult setMasterGain(double gain) => EngineResult.ok;
  @override
  EngineResult restoreTempo({
    required double bpm,
    required TempoSource source,
  }) => EngineResult.ok;

  @override
  EngineResult clearTempo() => EngineResult.ok;

  @override
  EngineResult scaleLoopBars({required bool double}) => EngineResult.ok;
  @override
  EngineResult setTempo(double bpm) => EngineResult.ok;
  @override
  EngineResult setTimeSignature(int num, int den) => EngineResult.ok;
  @override
  EngineResult tapTempo() => EngineResult.ok;
  @override
  EngineResult setSyncTempo({required bool on}) => EngineResult.ok;
  @override
  EngineResult setClickMode(ClickMode mode) => EngineResult.ok;
  @override
  EngineResult setClickOutput(int mask) => EngineResult.ok;
  // The backing player (#1200) is not this fake's concern: every call is
  // accepted and nothing is loaded.
  @override
  EngineResult backingLoad(
    DecodedAudio audio, {
    required int item,
    required bool play,
  }) => EngineResult.ok;

  @override
  EngineResult backingStageNext(DecodedAudio? audio, {required int item}) =>
      EngineResult.ok;

  @override
  EngineResult backingClear() => EngineResult.ok;

  @override
  EngineResult backingTransport(BackingTransportOp op) => EngineResult.ok;

  @override
  EngineResult backingSeek(int frame) => EngineResult.ok;

  @override
  EngineResult setBackingEnd(BackingEnd mode) => EngineResult.ok;

  @override
  EngineResult setBackingOutput(int mask) => EngineResult.ok;

  @override
  EngineResult setBackingLevel(double gain) => EngineResult.ok;

  @override
  EngineResult setBackingPan(double pan) => EngineResult.ok;

  @override
  EngineResult setClickPan(double pan) => EngineResult.ok;

  @override
  BackingState backingState() => const BackingState();

  @override
  EngineResult setClickVolume(double volume) => EngineResult.ok;
  @override
  EngineResult setRecordStartSettings({
    required int countInBars,
    required bool soundStart,
    required RecordStartEditKind editKind,
  }) => EngineResult.ok;
  @override
  EngineResult setTrackLengthPreset({
    required int channel,
    required int bars,
  }) => EngineResult.ok;
  @override
  LooperModeGate looperModeGate(LooperMode mode) => LooperModeGate.open;
  @override
  List<int> looperModeUnfit(LooperMode mode) => const [];
  @override
  EngineResult setLooperMode(LooperMode mode) => EngineResult.ok;

  @override
  EngineResult setTrackLengthPresets(List<int> bars) => EngineResult.ok;

  @override
  EngineResult setLooperModeWithPresets(LooperMode mode, List<int> bars) =>
      EngineResult.ok;
  @override
  LooperModeGate timingTrackGate({required int channel}) => LooperModeGate.open;
  @override
  EngineResult crownPrimary({required int channel}) => EngineResult.ok;

  @override
  EngineResult setRhythmTracks({required int mask}) => EngineResult.ok;
  @override
  EngineResult setOneShot({required int channel, required bool oneShot}) =>
      EngineResult.ok;

  @override
  EngineResult setOneShotMask({required int channels, required bool oneShot}) {
    return EngineResult.ok;
  }

  @override
  EngineResult setLimiter({required bool enabled, double ceiling = 0.99}) =>
      EngineResult.ok;
  @override
  EngineResult setOverdubFeedback(double feedback) => EngineResult.ok;
  @override
  EngineResult setLaneFx({
    required int channel,
    required int lane,
    required int index,
    required TrackEffectType type,
  }) => EngineResult.ok;
  @override
  EngineResult setLaneFxCount({
    required int channel,
    required int lane,
    required int count,
    int preCount = 0,
  }) => EngineResult.ok;
  @override
  EngineResult setLaneFxParam({
    required int channel,
    required int lane,
    required int index,
    required int param,
    required double value,
  }) => EngineResult.ok;
  @override
  EngineResult setLaneFxEnabled({
    required int channel,
    required int lane,
    required int index,
    required bool enabled,
  }) => EngineResult.ok;
  @override
  EngineResult setLaneFxChainEnabled({
    required int channel,
    required int lane,
    required bool enabled,
  }) => EngineResult.ok;
  @override
  EngineResult setLaneSource({
    required int channel,
    required int lane,
    required LaneSource source,
  }) => EngineResult.ok;
  @override
  EngineResult heardAttach({required int channel, required int lane}) =>
      EngineResult.ok;
  @override
  EngineResult setLaneFxChannels({
    required int channel,
    required int lane,
    required int index,
    required FxChannels channels,
  }) => EngineResult.ok;
  @override
  EngineResult setMonitorInputFxChannels({
    required int input,
    required int index,
    required FxChannels channels,
  }) => EngineResult.ok;
  @override
  EngineResult setMonitorInputFxEnabled({
    required int input,
    required int index,
    required bool enabled,
  }) => EngineResult.ok;
  @override
  EngineResult setMonitorInputFxChainEnabled({
    required int input,
    required bool enabled,
  }) => EngineResult.ok;

  // ---- Track-stage + Master insert chains (FX v3 part 1b): no repository
  // consumes these yet (part 3 wires the domain model), so plain ok stubs. ----
  @override
  EngineResult setTrackFx({
    required int channel,
    required int index,
    required TrackEffectType type,
  }) => EngineResult.ok;
  @override
  EngineResult setTrackFxCount({
    required int channel,
    required int count,
    int preCount = 0,
  }) => EngineResult.ok;
  @override
  EngineResult setTrackFxParam({
    required int channel,
    required int index,
    required int param,
    required double value,
  }) => EngineResult.ok;
  @override
  EngineResult setTrackFxEnabled({
    required int channel,
    required int index,
    required bool enabled,
  }) => EngineResult.ok;
  @override
  EngineResult setTrackFxChainEnabled({
    required int channel,
    required bool enabled,
  }) => EngineResult.ok;
  @override
  EngineResult setTrackMonitorThrough({
    required int channel,
    required MonitorThrough mode,
  }) => EngineResult.ok;
  @override
  EngineResult setArmedTrack(int? channel) => EngineResult.ok;
  @override
  EngineResult setMonitorWhileRecording({
    required int input,
    required bool enabled,
  }) => EngineResult.ok;
  @override
  EngineResult setOutputFx({
    required int bus,
    required int index,
    required TrackEffectType type,
  }) => EngineResult.ok;
  @override
  EngineResult setOutputFxCount({required int bus, required int count}) =>
      EngineResult.ok;
  @override
  EngineResult setOutputFxParam({
    required int bus,
    required int index,
    required int param,
    required double value,
  }) => EngineResult.ok;
  @override
  EngineResult setOutputFxEnabled({
    required int bus,
    required int index,
    required bool enabled,
  }) => EngineResult.ok;
  @override
  EngineResult setOutputFxChainEnabled({
    required int bus,
    required bool enabled,
  }) => EngineResult.ok;
  @override
  EngineResult setTrackFxChannels({
    required int channel,
    required int index,
    required FxChannels channels,
  }) => EngineResult.ok;
  @override
  EngineResult setOutputFxChannels({
    required int bus,
    required int index,
    required FxChannels channels,
  }) => EngineResult.ok;

  // ---- The All tracks recorded-mix chain (slice 3e): no repository path in
  // this package reaches it, so plain ok stubs like the stages above. ----
  @override
  EngineResult setAllTracksFx({
    required int index,
    required TrackEffectType type,
  }) => EngineResult.ok;
  @override
  EngineResult setAllTracksFxCount({required int count}) => EngineResult.ok;
  @override
  EngineResult setAllTracksFxParam({
    required int index,
    required int param,
    required double value,
  }) => EngineResult.ok;
  @override
  EngineResult setAllTracksFxEnabled({
    required int index,
    required bool enabled,
  }) => EngineResult.ok;
  @override
  EngineResult setAllTracksFxChainEnabled({required bool enabled}) =>
      EngineResult.ok;
  @override
  EngineResult setAllTracksFxChannels({
    required int index,
    required FxChannels channels,
  }) => EngineResult.ok;

  /// The input the tuner is armed on, or `-1`. Mirrors the native gate, so a
  /// test can assert that a closed face leaves nothing running.
  int tunerInput = -1;

  /// The last tuner mute mask sent.
  int tunerMuteMask = 0;

  @override
  EngineResult setTunerMute({required int inputMask}) {
    tunerMuteMask = inputMask;
    return EngineResult.ok;
  }

  @override
  EngineResult setTunerInput({required int input}) {
    tunerInput = input;
    return EngineResult.ok;
  }

  @override
  EngineResult setMonitorInputEnabled({
    required int input,
    required bool enabled,
  }) => EngineResult.ok;
  @override
  EngineResult setMonitorInputOutput({required int input, required int mask}) =>
      EngineResult.ok;
  @override
  EngineResult setMonitorInputVolume({
    required int input,
    required double volume,
  }) => EngineResult.ok;
  @override
  EngineResult setMonitorInputMute({required int input, required bool muted}) =>
      EngineResult.ok;
  @override
  EngineResult setMonitorInputPan({required int input, required double pan}) =>
      EngineResult.ok;
  @override
  EngineResult setMonitorInputFx({
    required int input,
    required int index,
    required TrackEffectType type,
  }) => EngineResult.ok;
  @override
  EngineResult setMonitorInputFxCount({
    required int input,
    required int count,
  }) => EngineResult.ok;
  @override
  EngineResult setMonitorInputFxParam({
    required int input,
    required int index,
    required int param,
    required double value,
  }) => EngineResult.ok;
  @override
  int laneFxFingerprint({required int channel, required int lane}) =>
      FxFingerprint.offset;
  @override
  int monitorFxFingerprint({required int input}) => FxFingerprint.offset;
  @override
  Map<(int, int), LaneCacheState> laneCacheStates() => const {};

  @override
  LaneCacheState transposeCacheState({required int channel}) =>
      LaneCacheState.live;
  @override
  EngineResult setOutputEnabled({required int output, required bool enabled}) =>
      EngineResult.ok;
  @override
  EngineResult scanBegin({bool rescan = false}) => EngineResult.ok;
  @override
  PluginScanProgress scanPoll() => PluginScanProgress.empty;
  @override
  List<PluginDescriptor> scanResults() => const [];
  @override
  EngineResult scanCancel() => EngineResult.ok;
  @override
  PluginSlotHandle? setLanePlugin({
    required int channel,
    required int lane,
    required int index,
    required String pluginId,
  }) => null;
  @override
  PluginSlotHandle? setMonitorPlugin({
    required int input,
    required int index,
    required String pluginId,
  }) => null;
  @override
  EngineResult clearLanePlugin({
    required int channel,
    required int lane,
    required int index,
  }) => EngineResult.ok;
  @override
  EngineResult clearMonitorPlugin({required int input, required int index}) =>
      EngineResult.ok;
  @override
  List<PluginParamInfo> pluginParamInfos(PluginSlotHandle slot) => const [];
  @override
  double pluginParamGet(PluginSlotHandle slot, int paramId) => 0;
  @override
  String? pluginParamValueText(
    PluginSlotHandle slot,
    int paramId,
    double value,
  ) => null;
  @override
  EngineResult pluginParamSet(
    PluginSlotHandle slot,
    int paramId,
    double value,
  ) => EngineResult.ok;
  @override
  EngineResult pluginEditorOpen(PluginSlotHandle slot) => EngineResult.ok;
  @override
  EngineResult pluginEditorClose(PluginSlotHandle slot) => EngineResult.ok;
  @override
  bool pluginEditorIsOpen(PluginSlotHandle slot) => false;
  @override
  Uint8List pluginStateGet(PluginSlotHandle slot) => Uint8List(0);
  @override
  EngineResult pluginStateSet(PluginSlotHandle slot, Uint8List state) =>
      EngineResult.ok;
  @override
  Float32List readVisual() => Float32List(0);
  @override
  Float32List readTrackVisual(int channel) => Float32List(0);
  @override
  Float32List? readLoopNotes(int channel) => Float32List(0);
  @override
  void dispose() {}

  /// Channels passed to [cancelArm], in call order.
  final List<int> cancelledArms = [];

  @override
  EngineResult cancelArm({required int channel}) {
    cancelledArms.add(channel);
    return EngineResult.ok;
  }

  @override
  EngineResult stopRecordControl({required int channel}) => EngineResult.ok;

  @override
  EngineResult stopRecordPark({required int channel, int following = 0}) =>
      EngineResult.ok;

  @override
  EngineResult cancelCountIn() => EngineResult.ok;

  /// Channels passed to [finalizeTake], in call order.
  final List<int> finalizedTakes = [];

  /// The result [finalizeTake] returns — override with
  /// [EngineResult.invalid] to model the engine refusing (a defining take).
  EngineResult finalizeTakeResult = EngineResult.ok;

  @override
  EngineResult finalizeTake({required int channel}) {
    finalizedTakes.add(channel);
    return finalizeTakeResult;
  }
}
