import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:segno_engine/segno_engine.dart';
import 'package:segno_engine/testing.dart';

/// A controllable in-memory [AudioEngine] for tests.
///
/// Records interactions and returns scripted results/snapshots, so cubit and
/// widget tests never touch the native audio device.
class FakeAudioEngine
    with
        SimulatedInstruments,
        SimulatedClockSync,
        SimulatedListeningCopy,
        SimulatedRemake,
        CopiedHolds
    implements AudioEngine {
  // The audition voice (#1178): inert here.
  @override
  Future<AuditionStart> auditionStartFile(
    String path, {
    bool Function()? stillWanted,
  }) async => const AuditionStart(result: EngineResult.ok);

  @override
  EngineResult auditionStop() => EngineResult.ok;

  @override
  AuditionState auditionState() => const AuditionState();

  @override
  Future<Float32List?> filePeaks(String path, {required int buckets}) async =>
      null;

  @override
  OutputFxSnapshot outputFxSnapshot({required int bus}) =>
      const OutputFxSnapshot();

  /// Result returned by [start].
  EngineResult startResult = EngineResult.ok;

  /// Optional per-call results consumed in order by [start] (then falls back
  /// to [startResult]). Lets tests script a failed pin followed by a default
  /// open without replacing the whole fake.
  List<EngineResult>? startResults;

  /// Snapshot returned by [snapshot].
  EngineSnapshot _nextSnapshot = const EngineSnapshot.initial().copyWith(
    tracks: List.generate(8, (_) => const TrackSnapshot.empty()),
    outputChannels: 2,
    outputBusCount: 1,
  );
  EngineSnapshot get nextSnapshot => _nextSnapshot;
  set nextSnapshot(EngineSnapshot value) {
    _nextSnapshot = value;
    publishedMode = null;
  }

  bool commandsAreSettled = true;
  bool publishClickCommands = true;
  bool publishClickModeCommands = true;
  bool publishRecordStartCommands = true;
  bool publishLengthCommands = true;
  bool publishModeCommands = true;
  bool publishMixCommands = true;
  bool publishRecordImages = true;
  bool publishFxRecipes = true;
  EngineResult fxRecipeResult = EngineResult.ok;
  final Map<(FxOwner, int, int), FxRecipe> fxRecipes = {};
  final Map<(FxOwner, int, int), int> fxRecipeRevisions = {};
  final Map<(FxOwner, int, int), int> pendingFxRecipeRevisions = {};

  /// When false, a test-supplied snapshot remains the performance arm truth.
  bool publishPerfCommands = true;
  EngineResult mixResult = EngineResult.ok;
  EngineMixSettings? lastMix;
  RecordImage? lastRecordImage;
  int publishedMixRevision = 0;
  final Map<(int, int), StereoMix> liveMix = {};
  final Map<(int, int), StereoMix> sourceImages = {};
  final Map<int, RecordImage> pendingImages = {};
  final Map<int, int> imageRevisions = {};
  final Map<int, int> publishedLengths = {};
  LooperMode? publishedMode;

  /// Whether the snapshot reports the capture drain self-stopped on a failed
  /// write (#652). Overlaid onto [nextSnapshot] so a test can flip it mid-run
  /// without rebuilding the whole snapshot.
  bool perfStopped = false;

  /// Why the take stopped, overlaid onto [nextSnapshot] when set (#1198).
  PerfStopReason? perfStopReason;

  /// The device name reported while running.
  String runningDeviceName = 'Fake Device';

  bool _running = false;

  /// The most recent config passed to [start].
  EngineConfig? lastConfig;

  /// Call counters for assertions.
  int startCalls = 0;
  int stopCalls = 0;
  int measureLatencyCalls = 0;
  int disposeCalls = 0;
  int recordCalls = 0;
  int stopRecordControlCalls = 0;
  int? lastStopRecordControlChannel;
  int stopRecordParkCalls = 0;
  int cancelCountInCalls = 0;
  int stopTrackCalls = 0;
  int playCalls = 0;
  int clearCalls = 0;
  int undoCalls = 0;
  int redoCalls = 0;
  int peelCalls = 0;

  /// Last looper parameter values seen.
  double? lastVolume;
  bool? lastMuted;

  /// Last record offset (latency compensation) applied, in frames.
  int? lastRecordOffset;

  @override
  String get version => 'fake-engine 0.0.0';

  @override
  String get deviceName => _running ? runningDeviceName : '';

  @override
  EngineResult start(EngineConfig config) {
    startCalls++;
    lastConfig = config;
    final queued = startResults;
    final result = (queued != null && queued.isNotEmpty)
        ? queued.removeAt(0)
        : startResult;
    if (result.isOk) {
      _running = true;
      _nextSnapshot = _nextSnapshot.copyWith(
        clickModeRevision: 0,
        clickModeResult: 0,
        recordStartRevision: 0,
        recordStartResult: 0,
      );
    }
    return result;
  }

  @override
  EngineResult stop() {
    stopCalls++;
    _running = false;
    return EngineResult.ok;
  }

  /// How many times [reopen] was called.
  int reopenCalls = 0;

  /// Result returned by [reopen]; a successful one marks the engine running.
  ReopenResult reopenResult = (
    result: EngineResult.ok,
    outcome: ReopenOutcome.retained,
    droppedTracks: 0,
    openedRate: 0,
  );

  @override
  ReopenResult reopen(EngineConfig config) {
    reopenCalls++;
    lastConfig = config;
    if (reopenResult.result.isOk) _running = true;
    return reopenResult;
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
  bool get commandsSettled => commandsAreSettled;

  @override
  EngineSnapshot snapshot() => _LengthSnapshot(
    this,
    nextSnapshot,
    publishedLengths,
    publishedMode,
    publishedMixRevision,
    perfStopped: perfStopped,
    perfStopReason: perfStopReason,
    perfArmed: publishPerfCommands ? _publishedPerfArmed : null,
    perfFollowOutput: _frozenPerfFollowOutput,
    perfCaptureBus: _frozenPerfCaptureBus,
    perfCaptureMask: _frozenPerfCaptureMask,
    perfOutputEnabledMask: _frozenPerfOutputEnabledMask,
    perfOutputLevel: _frozenPerfOutputLevel,
    perfOutputMuted: _frozenPerfOutputMuted,
  );

  /// Loopback detection result returned by [detectLoopback].
  LoopbackInfo loopback = const LoopbackInfo.none();

  @override
  LoopbackInfo detectLoopback() => loopback;

  /// What [readInterfaceInputs] returns (#1646).
  InterfaceInputsInfo interfaceInputs = const InterfaceInputsInfo.none();

  /// What [setInterfaceInput] returns.
  EngineResult interfaceInputResult = EngineResult.ok;

  /// Every [setInterfaceInput] call: (capture id, control, index, value).
  final List<(String, InterfaceControl, int, int)> interfaceInputWrites = [];

  /// Every capture id [readInterfaceInputs] was asked for.
  final List<String> interfaceInputReads = [];

  @override
  Future<InterfaceInputsInfo> readInterfaceInputs(
    String captureDeviceId,
  ) async {
    interfaceInputReads.add(captureDeviceId);
    return interfaceInputs;
  }

  @override
  Future<EngineResult> setInterfaceInput(
    String captureDeviceId, {
    required InterfaceControl control,
    required int index,
    required int value,
  }) async {
    interfaceInputWrites.add((captureDeviceId, control, index, value));
    return interfaceInputResult;
  }

  /// Devices returned by [enumerateDevices].
  List<AudioDevice> devices = const [];

  @override
  List<AudioDevice> enumerateDevices() => devices;

  @override
  EngineResult measureLatencyPath({
    required int output,
    required int input,
    required double amplitude,
    required int request,
  }) {
    measureLatencyCalls++;
    return EngineResult.ok;
  }

  @override
  EngineResult cancelLatency({required int request}) => EngineResult.ok;

  @override
  EngineResult record({int channel = 0}) {
    recordCalls++;
    return EngineResult.ok;
  }

  @override
  EngineResult stopRecordControl({required int channel}) {
    stopRecordControlCalls++;
    lastStopRecordControlChannel = channel;
    _clearCountIn();
    return EngineResult.ok;
  }

  @override
  EngineResult stopRecordPark({required int channel, int following = 0}) {
    stopRecordParkCalls++;
    _clearCountIn();
    return EngineResult.ok;
  }

  @override
  EngineResult cancelCountIn() {
    cancelCountInCalls++;
    _clearCountIn();
    return EngineResult.ok;
  }

  void _clearCountIn() {
    if (_nextSnapshot.countingIn) {
      _nextSnapshot = _nextSnapshot.copyWith(
        countingIn: false,
        countInBeatsLeft: 0,
      );
    }
  }

  @override
  EngineResult recordWithImage(RecordImage image, {int channel = 0}) {
    if (!image.isValid) return EngineResult.invalid;
    final result = record(channel: channel);
    if (!result.isOk) return result;
    lastRecordImage = image;
    pendingImages[channel] = image;
    if (publishRecordImages) publishImage(channel);
    return EngineResult.ok;
  }

  /// Simulates the callback publishing the frozen image at capture start.
  void publishImage(int channel) {
    final image = pendingImages.remove(channel);
    if (image == null) return;
    for (final entry in image.lanes.entries) {
      final key = (channel, entry.key);
      sourceImages[key] = entry.value;
      _composeLane(key);
    }
    for (final lane in image.heardLanes) {
      heardLanes.add((channel, lane));
    }
    imageRevisions[channel] = image.revision;
  }

  /// Lanes whose live take holds a heard image (#1713): a published take's
  /// [RecordImage.heardLanes]. The snapshot reports them.
  final Set<(int, int)> heardLanes = {};

  @override
  RequestAdmission toggleFade({
    required int channel,
    required double seconds,
  }) => (result: EngineResult.invalid, request: 0);

  final Map<int, FadeImage> installedFades = {};
  final Map<int, EngineResult> _fadeResults = {};
  int _fadeRequest = 0;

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
  }) {
    installedFades[channel] = image;
    final request = ++_fadeRequest;
    _fadeResults[request] = EngineResult.ok;
    return (result: EngineResult.ok, request: request);
  }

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

  /// What [setSpeed] admits and the receipt it answers later (#1179).
  EngineResult speedAdmission = EngineResult.ok;
  EngineResult speedResult = EngineResult.ok;

  /// The last factor [setSpeed] admitted.
  SpeedFactor? lastSpeed;

  @override
  RequestAdmission setSpeed(SpeedFactor factor) {
    if (!speedAdmission.isOk) return (result: speedAdmission, request: 0);
    lastSpeed = factor;
    final request = ++_fadeRequest;
    _fadeResults[request] = speedResult;
    return (result: EngineResult.ok, request: request);
  }

  /// What the Transpose requests admit and the receipt they answer later
  /// (#1179).
  EngineResult transposeAdmission = EngineResult.ok;
  EngineResult transposeResult = EngineResult.ok;

  /// The last Transpose step, install and bypass admitted.
  ({int channel, int delta})? lastTransposeStep;
  ({int channel, int semitones})? lastTransposeInstall;
  bool? lastTransposeBypass;

  RequestAdmission _admitTranspose(void Function() record) {
    if (!transposeAdmission.isOk) {
      return (result: transposeAdmission, request: 0);
    }
    record();
    final request = ++_fadeRequest;
    _fadeResults[request] = transposeResult;
    return (result: EngineResult.ok, request: request);
  }

  @override
  RequestAdmission transposeStep({required int channel, required int delta}) =>
      _admitTranspose(
        () => lastTransposeStep = (channel: channel, delta: delta),
      );

  @override
  RequestAdmission installTranspose({
    required int channel,
    required int semitones,
  }) => _admitTranspose(
    () => lastTransposeInstall = (channel: channel, semitones: semitones),
  );

  /// What the Follow tempo, Pitch and Quantize settings admit and the receipt
  /// each answers later (#1179), and every admitted call, in order.
  EngineResult settingAdmission = EngineResult.ok;
  EngineResult settingResult = EngineResult.ok;
  final List<({String kind, int? channel, Object? value})> settingCalls = [];

  RequestAdmission _admitSetting(String kind, int? channel, Object? value) {
    if (!settingAdmission.isOk) return (result: settingAdmission, request: 0);
    settingCalls.add((kind: kind, channel: channel, value: value));
    final request = ++_fadeRequest;
    _fadeResults[request] = settingResult;
    return (result: EngineResult.ok, request: request);
  }

  @override
  RequestAdmission setFollowTempo({int? channel, bool? follow}) =>
      _admitSetting('follow', channel, follow);

  @override
  RequestAdmission setPitchMode({int? channel, PitchMode? mode}) =>
      _admitSetting('pitch', channel, mode);

  @override
  RequestAdmission setLoopQuantize({int? channel, LoopQuantize? value}) =>
      _admitSetting('quantize', channel, value);

  @override
  RequestAdmission setLoopQuantizeBypass({required bool bypassed}) =>
      _admitSetting('quantizeBypass', null, bypassed);

  @override
  RequestAdmission setTransposeBypass({required bool bypassed}) =>
      _admitTranspose(() => lastTransposeBypass = bypassed);

  @override
  EngineResult? readRequestResult(int request) => _fadeResults.remove(request);

  @override
  EngineResult setMix(EngineMixSettings settings) {
    if (!settings.isValid) return EngineResult.invalid;
    if (!mixResult.isOk) return mixResult;
    lastMix = settings;
    if (publishMixCommands) publishMix();
    return EngineResult.ok;
  }

  /// Simulates callback publication after an accepted mix request.
  void publishMix() {
    final settings = lastMix;
    if (settings == null) return;
    laneInput.addAll(settings.laneInputs);
    laneOutput.addAll(settings.laneOutputs);
    laneCount.addAll(settings.laneCounts);
    liveMix.addAll(settings.lanes);
    sourceImages.addAll(settings.images);
    settings.lanes.keys
        .followedBy(settings.images.keys)
        .toSet()
        .forEach(_composeLane);
    for (final entry in settings.monitors.entries) {
      monitorVolume[entry.key] = entry.value.gain;
      monitorPan[entry.key] = entry.value.pan;
    }
    inputTrim.addAll(settings.trims);
    trackSolo.addAll(settings.solos);
    for (final entry in settings.outputs.entries) {
      outputLevel[entry.key] = entry.value.level;
      outputMuted[entry.key] = entry.value.muted;
      outputMono[entry.key] = entry.value.mono;
      outputBalance[entry.key] = entry.value.balance;
    }
    publishedMixRevision = settings.revision;
  }

  void _composeLane((int, int) key) {
    final live = liveMix[key] ?? (gain: 1.0, pan: 0.0);
    final source = sourceImages[key] ?? (gain: 1.0, pan: 0.0);
    laneVol[key] = live.gain * source.gain;
    lanePan[key] = (live.pan + source.pan).clamp(-1.0, 1.0);
  }

  @override
  EngineResult stopTrack({int channel = 0}) {
    stopTrackCalls++;
    return EngineResult.ok;
  }

  /// Every [stopTrackWhen], in order.
  final List<({int channel, TrackStop when, double fadeSeconds, bool last})>
  trackStops = [];

  @override
  EngineResult stopTrackWhen(
    TrackStop when, {
    int channel = 0,
    double fadeSeconds = 0,
    bool last = false,
  }) {
    trackStops.add((
      channel: channel,
      when: when,
      fadeSeconds: fadeSeconds,
      last: last,
    ));
    return EngineResult.ok;
  }

  /// The channels played with Track start Aligned, in order.
  final List<int> alignedPlays = [];

  @override
  EngineResult spareTail({int channel = 0, int following = 0}) =>
      EngineResult.ok;

  @override
  EngineResult play({int channel = 0, bool aligned = false}) {
    playCalls++;
    if (aligned) alignedPlays.add(channel);
    return EngineResult.ok;
  }

  @override
  EngineResult clear({int channel = 0}) {
    clearCalls++;
    if (channel < 0 || channel >= nextSnapshot.tracks.length) {
      return EngineResult.invalid;
    }
    final tracks = [...nextSnapshot.tracks];
    tracks[channel] = const TrackSnapshot.empty();
    nextSnapshot = nextSnapshot.copyWith(
      tracks: tracks,
      masterLengthFrames: tracks.every((track) => track.lengthFrames == 0)
          ? 0
          : nextSnapshot.masterLengthFrames,
    );
    laneExports.removeWhere((key, _) => key.$1 == channel);
    _importedLengths.removeWhere((key, _) => key.$1 == channel);
    _importedDepths.remove(channel);
    return EngineResult.ok;
  }

  /// Counts undoable clears separately from destructive ones, so a test can
  /// tell a user clear (which must leave a way back) from a session-load one.
  int clearUndoableCalls = 0;

  @override
  EngineResult clearUndoable({int channel = 0}) {
    clearUndoableCalls++;
    return EngineResult.ok;
  }

  /// What the next [undo] would do; stands in for the engine's restore-point
  /// bookkeeping.
  bool undoRestoresClearResult = false;

  @override
  bool undoRestoresClear({int channel = 0}) => undoRestoresClearResult;

  @override
  bool redoReclears({int channel = 0}) => false;

  @override
  bool clearRestorePending({int channel = 0}) => false;

  @override
  bool emptyPending({int channel = 0}) => false;

  /// Result returned by the history preflight until a test changes it.
  EngineResult nextHistoryModeGate = EngineResult.ok;

  /// Ordered history preflights, retaining the full group mask and direction.
  final List<({int channels, bool redo})> historyModeGateCalls = [];

  /// Result returned by [undo] until a test changes it.
  EngineResult nextUndoResult = EngineResult.ok;

  /// Result returned by [redo] until a test changes it.
  EngineResult nextRedoResult = EngineResult.ok;

  /// What the next [peel] returns.
  EngineResult nextPeelResult = EngineResult.ok;

  @override
  EngineResult historyModeGate({required int channels, required bool redo}) {
    historyModeGateCalls.add((channels: channels, redo: redo));
    return nextHistoryModeGate;
  }

  @override
  EngineResult undo({int channel = 0}) {
    undoCalls++;
    return nextUndoResult;
  }

  @override
  EngineResult redo({int channel = 0}) {
    redoCalls++;
    return nextRedoResult;
  }

  @override
  EngineResult peel({int channel = 0}) {
    peelCalls++;
    return nextPeelResult;
  }

  /// Per-channel active lane count passed to [setLaneCount].
  final Map<int, int> laneCount = {};

  @override
  EngineResult setLaneCount({required int channel, required int count}) {
    laneCount[channel] = count;
    return EngineResult.ok;
  }

  /// Per-(channel, lane) volume passed to [setLaneVolume].
  final Map<(int, int), double> laneVol = {};

  @override
  EngineResult setLaneVolume(double volume, {int channel = 0, int lane = 0}) {
    laneVol[(channel, lane)] = volume;
    lastVolume = volume;
    return EngineResult.ok;
  }

  /// Per-(channel, lane) pan passed to [setLanePan].
  final Map<(int, int), double> lanePan = {};

  @override
  EngineResult setLanePan({
    required double pan,
    int channel = 0,
    int lane = 0,
  }) {
    lanePan[(channel, lane)] = pan;
    return EngineResult.ok;
  }

  /// Per-track solo passed to [setTrackSolo].
  final Map<int, bool> trackSolo = {};

  @override
  EngineResult setTrackSolo({required int channel, required bool solo}) {
    trackSolo[channel] = solo;
    return EngineResult.ok;
  }

  /// Per-input capture trim (linear gain) passed to [setInputTrim].
  final Map<int, double> inputTrim = {};

  @override
  EngineResult setInputTrim({required int input, required double gain}) {
    inputTrim[input] = gain;
    return EngineResult.ok;
  }

  /// Per-bus facts passed to the output setters (slice 3b).
  final Map<int, double> outputLevel = {};
  final Map<int, bool> outputMuted = {};
  final Map<int, bool> outputMono = {};
  final Map<int, double> outputBalance = {};

  /// How many times [cutSound] ran.
  int cutSoundCalls = 0;

  /// The last policy passed to [setPerfFollowOutput].
  bool? perfFollowOutput;

  @override
  EngineResult setOutputLevel({required int bus, required double level}) {
    outputLevel[bus] = level;
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputMute({required int bus, required bool muted}) {
    outputMuted[bus] = muted;
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputMono({required int bus, required bool mono}) {
    outputMono[bus] = mono;
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputBalance({required int bus, required double balance}) {
    outputBalance[bus] = balance;
    return EngineResult.ok;
  }

  @override
  EngineResult cutSound() {
    cutSoundCalls++;
    return EngineResult.ok;
  }

  @override
  EngineResult setPerfFollowOutput({required bool follow}) {
    perfFollowOutput = follow;
    return EngineResult.ok;
  }

  /// Per-(channel, lane) mute passed to [setLaneMute].
  final Map<(int, int), bool> laneMute = {};

  /// The mutes [setLaneMute] took as a Stop's, in order.
  final List<(int, int)> stopMutes = [];

  @override
  EngineResult setLaneMute({
    required bool muted,
    int channel = 0,
    int lane = 0,
    bool byStop = false,
  }) {
    laneMute[(channel, lane)] = muted;
    if (byStop) stopMutes.add((channel, lane));
    lastMuted = muted;
    return EngineResult.ok;
  }

  /// Per-(channel, lane) recorded input channel passed to [setLaneInput].
  final Map<(int, int), int> laneInput = {};

  /// Per-(channel, lane) output mask passed to [setLaneOutput].
  final Map<(int, int), int> laneOutput = {};

  @override
  EngineResult setLaneInput({
    required int channel,
    required int lane,
    required int inputChannel,
  }) {
    laneInput[(channel, lane)] = inputChannel;
    return EngineResult.ok;
  }

  @override
  EngineResult setLaneOutput({
    required int channel,
    required int lane,
    required int mask,
  }) {
    laneOutput[(channel, lane)] = mask;
    return EngineResult.ok;
  }

  @override
  EngineResult setRecordOffset(int frames) {
    lastRecordOffset = frames;
    return EngineResult.ok;
  }

  /// The last value passed to [setRecordTimingSettings].
  bool? lastQuantize;

  /// Per-track quantize overrides passed to [setRecordTimingSettings].
  final Map<int, bool?> trackQuantize = {};

  /// Per-track division overrides passed to [setRecordTimingSettings].
  final Map<int, GridDivision?> trackQuantizeDiv = {};

  /// Complete callback receipt sequence for accepted timing vectors.
  int recordTimingRevision = 0;

  @override
  EngineResult setRecordTimingSettings({
    required RecordTiming defaultTiming,
    required GridDivision rememberedDivision,
    required Map<int, RecordTiming> trackOverrides,
    required int editMask,
  }) {
    if (trackOverrides.keys.any((c) => c < 0 || c >= 8)) {
      return EngineResult.invalid;
    }
    lastQuantize = defaultTiming.quantize;
    lastQuantizeDiv = rememberedDivision;
    for (var c = 0; c < 8; c++) {
      trackQuantize[c] = trackOverrides[c]?.quantize;
      trackQuantizeDiv[c] = trackOverrides[c]?.division;
    }
    recordTimingRevision = (recordTimingRevision + 2) & 0xffffffff;
    return EngineResult.ok;
  }

  /// Per-track feedback overrides passed to [setTrackOverdubFeedback].
  final Map<int, double?> trackOverdubFeedback = {};

  @override
  EngineResult setTrackOverdubFeedback({
    required int channel,
    required double? feedback,
  }) {
    trackOverdubFeedback[channel] = feedback;
    return EngineResult.ok;
  }

  /// The last values passed to [setRecDub] / [setRecordStartSettings].
  bool? lastRecDub;
  bool? lastAutoRecord;

  /// The last value passed to [setMasterGain].
  double? lastMasterGain;

  @override
  EngineResult setRecDub({required bool enabled}) {
    lastRecDub = enabled;
    return EngineResult.ok;
  }

  /// The last value passed to [setTakeSnap].
  bool? lastTakeSnap;

  @override
  EngineResult setTakeSnap({required bool enabled}) {
    lastTakeSnap = enabled;
    return EngineResult.ok;
  }

  @override
  EngineResult setMasterGain(double gain) {
    lastMasterGain = gain;
    return EngineResult.ok;
  }

  /// The last value passed to [setTempo].
  double? lastTempoBpm;

  /// The last `(num, den)` passed to [setTimeSignature].
  (int, int)? lastTimeSignature;

  /// The number of [tapTempo] calls.
  int tapTempoCallCount = 0;

  /// What [tapTempo] answers.
  EngineResult tapTempoResult = EngineResult.ok;

  /// The last value passed to [setSyncTempo].
  bool? lastSyncTempo;

  /// The last value passed to [setRecordTimingSettings].
  GridDivision? lastQuantizeDiv;

  /// The last value passed to [setClickMode].
  ClickMode? lastClickMode;
  final List<ClickMode> clickModeRequests = [];

  /// The last value passed to [setClickOutput].
  int? lastClickOutput;

  /// The last value passed to [setClickVolume].
  double? lastClickVolume;

  /// The last count-in value passed to [setRecordStartSettings].
  int? lastCountIn;

  /// Atomic recording-start requests admitted by this fixture.
  final List<({int countInBars, bool soundStart, RecordStartEditKind editKind})>
  recordStartRequests = [];
  EngineResult recordStartResult = EngineResult.ok;

  @override
  EngineResult setRecordStartSettings({
    required int countInBars,
    required bool soundStart,
    required RecordStartEditKind editKind,
  }) {
    if (![0, 1, 2, 4].contains(countInBars) || countInBars > 0 && soundStart) {
      return EngineResult.invalid;
    }
    if (!recordStartResult.isOk) return recordStartResult;
    recordStartRequests.add((
      countInBars: countInBars,
      soundStart: soundStart,
      editKind: editKind,
    ));
    lastCountIn = countInBars;
    lastAutoRecord = soundStart;
    if (publishRecordStartCommands) {
      _nextSnapshot = _nextSnapshot.copyWith(
        countInBars: countInBars,
        autoRecord: soundStart,
        recordStartRevision:
            (_nextSnapshot.recordStartRevision + 1) & 0xffffffff,
        recordStartResult: 0,
      );
    }
    return EngineResult.ok;
  }

  /// Exact session tempo restores in call order.
  final List<({double bpm, TempoSource source})> tempoRestores = [];

  @override
  EngineResult restoreTempo({
    required double bpm,
    required TempoSource source,
  }) {
    tempoRestores.add((bpm: bpm, source: source));
    return EngineResult.ok;
  }

  @override
  EngineResult clearTempo() => EngineResult.ok;

  @override
  EngineResult scaleLoopBars({required bool double}) => EngineResult.ok;

  @override
  EngineResult setTempo(double bpm) {
    lastTempoBpm = bpm;
    return EngineResult.ok;
  }

  @override
  EngineResult setTimeSignature(int num, int den) {
    lastTimeSignature = (num, den);
    return EngineResult.ok;
  }

  @override
  EngineResult tapTempo() {
    tapTempoCallCount++;
    return tapTempoResult;
  }

  @override
  EngineResult setSyncTempo({required bool on}) {
    lastSyncTempo = on;
    return EngineResult.ok;
  }

  @override
  EngineResult setClickMode(ClickMode mode) {
    clickModeRequests.add(mode);
    lastClickMode = mode;
    if (publishClickModeCommands) {
      _nextSnapshot = _nextSnapshot.copyWith(
        clickMode: mode,
        clickModeRevision: (_nextSnapshot.clickModeRevision + 1) & 0xffffffff,
        clickModeResult: 0,
      );
    }
    return EngineResult.ok;
  }

  @override
  EngineResult setClickOutput(int mask) {
    lastClickOutput = mask;
    return EngineResult.ok;
  }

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
  EngineResult setClickVolume(double volume) {
    lastClickVolume = volume;
    if (publishClickCommands) {
      nextSnapshot = nextSnapshot.copyWith(clickVolume: volume);
    }
    return EngineResult.ok;
  }

  /// Per-track length presets passed to [setTrackLengthPreset].
  final Map<int, int> trackLengthPreset = {};

  @override
  EngineResult setTrackLengthPreset({required int channel, required int bars}) {
    trackLengthPreset[channel] = bars;
    if (publishLengthCommands) publishedLengths[channel] = bars;
    return EngineResult.ok;
  }

  /// The last atomic preset vector, and the scripted result for its call.
  List<int>? lastTrackLengthPresets;
  EngineResult trackLengthPresetsResult = EngineResult.ok;

  @override
  EngineResult setTrackLengthPresets(List<int> bars) {
    lastTrackLengthPresets = List<int>.of(bars);
    if (!trackLengthPresetsResult.isOk) return trackLengthPresetsResult;
    for (var channel = 0; channel < bars.length; channel++) {
      trackLengthPreset[channel] = bars[channel];
      if (publishLengthCommands) publishedLengths[channel] = bars[channel];
    }
    return EngineResult.ok;
  }

  /// The last value passed to [setLooperMode].
  LooperMode? lastLooperMode;

  /// What [looperModeGate] answers; tests set it to exercise a refusal.
  LooperModeGate nextLooperModeGate = LooperModeGate.open;

  @override
  LooperModeGate looperModeGate(LooperMode mode) => nextLooperModeGate;

  /// What [looperModeUnfit] answers.
  List<int> nextLooperModeUnfit = const [];

  @override
  List<int> looperModeUnfit(LooperMode mode) => nextLooperModeUnfit;

  @override
  EngineResult setLooperMode(LooperMode mode) {
    lastLooperMode = mode;
    return EngineResult.ok;
  }

  /// The last atomic mode/preset request, and the scripted result.
  (LooperMode, List<int>)? lastModeWithPresets;
  EngineResult modeWithPresetsResult = EngineResult.ok;

  @override
  EngineResult setLooperModeWithPresets(LooperMode mode, List<int> bars) {
    lastModeWithPresets = (mode, List<int>.of(bars));
    if (!modeWithPresetsResult.isOk) return modeWithPresetsResult;
    lastLooperMode = mode;
    if (publishModeCommands) publishedMode = mode;
    for (var channel = 0; channel < bars.length; channel++) {
      trackLengthPreset[channel] = bars[channel];
      if (publishLengthCommands) publishedLengths[channel] = bars[channel];
    }
    return EngineResult.ok;
  }

  /// What [timingTrackGate] answers for each channel; open when unset.
  final Map<int, LooperModeGate> timingTrackGates = {};

  @override
  LooperModeGate timingTrackGate({required int channel}) =>
      timingTrackGates[channel] ?? LooperModeGate.open;

  /// The last channel passed to [crownPrimary].
  int? lastCrownedChannel;

  @override
  EngineResult crownPrimary({required int channel}) {
    lastCrownedChannel = channel;
    return EngineResult.ok;
  }

  /// The last mask passed to [setRhythmTracks].
  int? lastRhythmMask;

  @override
  EngineResult setRhythmTracks({required int mask}) {
    lastRhythmMask = mask;
    return EngineResult.ok;
  }

  /// Per-track One Shot flags passed to [setOneShot].
  final Map<int, bool> trackOneShot = {};

  @override
  EngineResult setOneShot({required int channel, required bool oneShot}) {
    trackOneShot[channel] = oneShot;
    return EngineResult.ok;
  }

  @override
  EngineResult setOneShotMask({required int channels, required bool oneShot}) {
    for (var channel = 0; channel < 8; channel++) {
      if ((channels & (1 << channel)) != 0) trackOneShot[channel] = oneShot;
    }
    return EngineResult.ok;
  }

  @override
  EngineResult setLimiter({required bool enabled, double ceiling = 0.99}) =>
      EngineResult.ok;

  @override
  EngineResult setOverdubFeedback(double feedback) => EngineResult.ok;

  /// Per-(channel, lane, index) effect type passed to [setLaneFx].
  final Map<(int, int, int), TrackEffectType> laneFx = {};

  /// Per-(channel, lane) active chain length passed to [setLaneFxCount].
  final Map<(int, int), int> laneFxCount = {};

  /// Per-(channel, lane) leading Pre run passed to [setLaneFxCount].
  final Map<(int, int), int> laneFxPreCount = {};

  /// Per-(channel, lane, index, param) value passed to [setLaneFxParam].
  final Map<(int, int, int, int), double> laneFxParam = {};

  @override
  EngineResult setLaneFx({
    required int channel,
    required int lane,
    required int index,
    required TrackEffectType type,
  }) {
    // D-ENSEED, modeled like the real engine: a type CHANGE re-seeds the
    // slot's enabled flag synchronously, so enabled bits pushed before the
    // type/count commands get clobbered here exactly as they would natively.
    if (laneFx[(channel, lane, index)] != type) {
      laneFxEnabled[(channel, lane, index)] = true;
    }
    laneFx[(channel, lane, index)] = type;
    return EngineResult.ok;
  }

  @override
  EngineResult setLaneFxCount({
    required int channel,
    required int lane,
    required int count,
    int preCount = 0,
  }) {
    // D-ENSEED's second half: entering slots seed enabled.
    for (var s = laneFxCount[(channel, lane)] ?? 0; s < count; s++) {
      laneFxEnabled[(channel, lane, s)] = true;
    }
    laneFxCount[(channel, lane)] = count;
    laneFxPreCount[(channel, lane)] = preCount < 0
        ? 0
        : (preCount > count ? count : preCount);
    return EngineResult.ok;
  }

  @override
  EngineResult setLaneFxParam({
    required int channel,
    required int lane,
    required int index,
    required int param,
    required double value,
  }) {
    laneFxParam[(channel, lane, index, param)] = value;
    return EngineResult.ok;
  }

  /// Per-(channel, lane, index) flag passed to [setLaneFxEnabled].
  final Map<(int, int, int), bool> laneFxEnabled = {};

  /// Per-(channel, lane) flag passed to [setLaneFxChainEnabled].
  final Map<(int, int), bool> laneFxChainEnabled = {};

  @override
  EngineResult setLaneFxEnabled({
    required int channel,
    required int lane,
    required int index,
    required bool enabled,
  }) {
    laneFxEnabled[(channel, lane, index)] = enabled;
    return EngineResult.ok;
  }

  @override
  EngineResult setLaneFxChainEnabled({
    required int channel,
    required int lane,
    required bool enabled,
  }) {
    laneFxChainEnabled[(channel, lane)] = enabled;
    return EngineResult.ok;
  }

  @override
  EngineResult setLaneSource({
    required int channel,
    required int lane,
    required LaneSource source,
  }) => EngineResult.ok;

  @override
  EngineResult heardAttach({required int channel, required int lane}) =>
      EngineResult.ok;

  // ---- Track-stage + output chains (FX v3), recorded so app tests
  // can assert the bootstrap restore + bloc pushes. ----

  /// Per-(channel, index) effect type passed to [setTrackFx].
  final Map<(int, int), TrackEffectType> trackFx = {};

  /// Per-channel active chain length passed to [setTrackFxCount].
  final Map<int, int> trackFxCount = {};

  /// Per-channel leading Pre run passed to [setTrackFxCount].
  final Map<int, int> trackFxPreCount = {};

  /// Per-(channel, index, param) value passed to [setTrackFxParam].
  final Map<(int, int, int), double> trackFxParam = {};

  /// Per-(channel, index) flag passed to [setTrackFxEnabled].
  final Map<(int, int), bool> trackFxEnabled = {};

  /// Per-channel flag passed to [setTrackFxChainEnabled].
  final Map<int, bool> trackFxChainEnabled = {};

  /// Per-(bus, index) effect type passed to [setOutputFx].
  final Map<(int, int), TrackEffectType> outputFx = {};

  /// Per-bus active chain length passed to [setOutputFxCount].
  final Map<int, int> outputFxCount = {};

  /// Per-(bus, index, param) value passed to [setOutputFxParam].
  final Map<(int, int, int), double> outputFxParam = {};

  /// Per-(bus, index) flag passed to [setOutputFxEnabled].
  final Map<(int, int), bool> outputFxEnabled = {};

  /// Per-bus flag passed to [setOutputFxChainEnabled].
  final Map<int, bool> outputFxChainEnabled = {};

  @override
  EngineResult setTrackFx({
    required int channel,
    required int index,
    required TrackEffectType type,
  }) {
    // D-ENSEED re-seed on type change — see [setLaneFx].
    if (trackFx[(channel, index)] != type) {
      trackFxEnabled[(channel, index)] = true;
    }
    trackFx[(channel, index)] = type;
    return EngineResult.ok;
  }

  @override
  EngineResult setTrackFxCount({
    required int channel,
    required int count,
    int preCount = 0,
  }) {
    // D-ENSEED entering-slot seed — see [setLaneFxCount].
    for (var s = trackFxCount[channel] ?? 0; s < count; s++) {
      trackFxEnabled[(channel, s)] = true;
    }
    trackFxCount[channel] = count;
    trackFxPreCount[channel] = preCount < 0
        ? 0
        : (preCount > count ? count : preCount);
    return EngineResult.ok;
  }

  @override
  EngineResult setTrackFxParam({
    required int channel,
    required int index,
    required int param,
    required double value,
  }) {
    trackFxParam[(channel, index, param)] = value;
    return EngineResult.ok;
  }

  @override
  EngineResult setTrackFxEnabled({
    required int channel,
    required int index,
    required bool enabled,
  }) {
    trackFxEnabled[(channel, index)] = enabled;
    return EngineResult.ok;
  }

  /// The [setTrackMonitorThrough] calls, in order.
  final List<(int, MonitorThrough)> monitorThroughCalls = [];

  @override
  EngineResult setTrackMonitorThrough({
    required int channel,
    required MonitorThrough mode,
  }) {
    monitorThroughCalls.add((channel, mode));
    return EngineResult.ok;
  }

  /// The [setArmedTrack] calls, in order.
  final List<int?> armedTrackCalls = [];

  @override
  EngineResult setArmedTrack(int? channel) {
    armedTrackCalls.add(channel);
    return EngineResult.ok;
  }

  /// Per-input flag passed to [setMonitorWhileRecording].
  final Map<int, bool> monitorWhileRecording = {};

  @override
  EngineResult setMonitorWhileRecording({
    required int input,
    required bool enabled,
  }) {
    monitorWhileRecording[input] = enabled;
    return EngineResult.ok;
  }

  @override
  EngineResult setTrackFxChainEnabled({
    required int channel,
    required bool enabled,
  }) {
    trackFxChainEnabled[channel] = enabled;
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputFx({
    required int bus,
    required int index,
    required TrackEffectType type,
  }) {
    // D-ENSEED re-seed on type change — see [setLaneFx].
    if (outputFx[(bus, index)] != type) {
      outputFxEnabled[(bus, index)] = true;
    }
    outputFx[(bus, index)] = type;
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputFxCount({required int bus, required int count}) {
    // D-ENSEED entering-slot seed — see [setLaneFxCount].
    for (var s = outputFxCount[bus] ?? 0; s < count; s++) {
      outputFxEnabled[(bus, s)] = true;
    }
    outputFxCount[bus] = count;
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputFxParam({
    required int bus,
    required int index,
    required int param,
    required double value,
  }) {
    outputFxParam[(bus, index, param)] = value;
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputFxEnabled({
    required int bus,
    required int index,
    required bool enabled,
  }) {
    outputFxEnabled[(bus, index)] = enabled;
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputFxChainEnabled({
    required int bus,
    required bool enabled,
  }) {
    outputFxChainEnabled[bus] = enabled;
    return EngineResult.ok;
  }

  /// Chain entry types passed to [setAllTracksFx], by index.
  final Map<int, TrackEffectType> allTracksFx = {};

  /// The active chain length passed to [setAllTracksFxCount].
  int allTracksFxCount = 0;

  /// Per-entry flags passed to [setAllTracksFxEnabled].
  final Map<int, bool> allTracksFxEnabled = {};

  /// The flag passed to [setAllTracksFxChainEnabled].
  bool? allTracksFxChainEnabled;

  @override
  EngineResult setAllTracksFx({
    required int index,
    required TrackEffectType type,
  }) {
    if (allTracksFx[index] != type) allTracksFxEnabled[index] = true;
    allTracksFx[index] = type;
    return EngineResult.ok;
  }

  @override
  EngineResult setAllTracksFxCount({required int count}) {
    for (var s = allTracksFxCount; s < count; s++) {
      allTracksFxEnabled[s] = true;
    }
    allTracksFxCount = count;
    return EngineResult.ok;
  }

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
  }) {
    allTracksFxEnabled[index] = enabled;
    return EngineResult.ok;
  }

  @override
  EngineResult setAllTracksFxChainEnabled({required bool enabled}) {
    allTracksFxChainEnabled = enabled;
    return EngineResult.ok;
  }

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

  @override
  EngineResult setAllTracksFxChannels({
    required int index,
    required FxChannels channels,
  }) => EngineResult.ok;

  /// Per-input enabled flag passed to [setMonitorInputEnabled].
  final Map<int, bool> monitorInputEnabled = {};

  /// The input the tuner is armed on, or `-1`. Mirrors the native gate, so a
  /// test can assert that a closed face leaves nothing running.
  int tunerInput = -1;

  /// The last tuner mute mask sent.
  int tunerMuteMask = 0;

  @override
  EngineResult setTunerMute({required int inputMask}) {
    if (refuseTunerMute case final refused?) return refused;
    tunerMuteMask = inputMask;
    return EngineResult.ok;
  }

  /// A refusal [setTunerMute] returns instead of applying the mask.
  EngineResult? refuseTunerMute;

  /// How many times [setTunerInput] ran.
  int tunerInputCalls = 0;

  @override
  EngineResult setTunerInput({required int input}) {
    tunerInputCalls++;
    tunerInput = input;
    // As the native command does (#1229, D12): every arm, move or disarm
    // clears the tuner mute.
    tunerMuteMask = 0;
    return EngineResult.ok;
  }

  @override
  EngineResult setMonitorInputEnabled({
    required int input,
    required bool enabled,
  }) {
    monitorInputEnabled[input] = enabled;
    return EngineResult.ok;
  }

  /// Per-input monitor output mask passed to [setMonitorInputOutput].
  final Map<int, int> monitorOutput = {};

  @override
  EngineResult setMonitorInputOutput({required int input, required int mask}) {
    monitorOutput[input] = mask;
    return EngineResult.ok;
  }

  /// Per-input monitor volume passed to [setMonitorInputVolume].
  final Map<int, double> monitorVolume = {};

  @override
  EngineResult setMonitorInputVolume({
    required int input,
    required double volume,
  }) {
    monitorVolume[input] = volume;
    return EngineResult.ok;
  }

  /// Per-input monitor mute passed to [setMonitorInputMute].
  final Map<int, bool> monitorMute = {};

  /// What [setMonitorInputMute] answers; anything but ok is a refusal that
  /// changes nothing.
  EngineResult monitorMuteResult = EngineResult.ok;

  @override
  EngineResult setMonitorInputMute({required int input, required bool muted}) {
    if (!monitorMuteResult.isOk) return monitorMuteResult;
    monitorMute[input] = muted;
    return EngineResult.ok;
  }

  /// Per-input monitor pan passed to [setMonitorInputPan].
  final Map<int, double> monitorPan = {};

  @override
  EngineResult setMonitorInputPan({required int input, required double pan}) {
    monitorPan[input] = pan;
    return EngineResult.ok;
  }

  /// Per-(input, index) effect type passed to [setMonitorInputFx].
  final Map<(int, int), TrackEffectType> monitorFx = {};

  /// Per-input active chain length passed to [setMonitorInputFxCount].
  final Map<int, int> monitorFxCount = {};

  /// Per-(input, index, param) value passed to [setMonitorInputFxParam].
  final Map<(int, int, int), double> monitorFxParam = {};

  @override
  EngineResult setMonitorInputFx({
    required int input,
    required int index,
    required TrackEffectType type,
  }) {
    // D-ENSEED re-seed on type change — see [setLaneFx].
    if (monitorFx[(input, index)] != type) {
      monitorFxEnabled[(input, index)] = true;
    }
    monitorFx[(input, index)] = type;
    return EngineResult.ok;
  }

  @override
  EngineResult setMonitorInputFxCount({
    required int input,
    required int count,
  }) {
    // D-ENSEED entering-slot seed — see [setLaneFxCount].
    for (var s = monitorFxCount[input] ?? 0; s < count; s++) {
      monitorFxEnabled[(input, s)] = true;
    }
    monitorFxCount[input] = count;
    return EngineResult.ok;
  }

  @override
  EngineResult setMonitorInputFxParam({
    required int input,
    required int index,
    required int param,
    required double value,
  }) {
    monitorFxParam[(input, index, param)] = value;
    return EngineResult.ok;
  }

  /// Per-(input, index) flag passed to [setMonitorInputFxEnabled].
  final Map<(int, int), bool> monitorFxEnabled = {};

  /// Per-input flag passed to [setMonitorInputFxChainEnabled].
  final Map<int, bool> monitorFxChainEnabled = {};

  @override
  EngineResult setMonitorInputFxEnabled({
    required int input,
    required int index,
    required bool enabled,
  }) {
    monitorFxEnabled[(input, index)] = enabled;
    return EngineResult.ok;
  }

  @override
  EngineResult setMonitorInputFxChainEnabled({
    required int input,
    required bool enabled,
  }) {
    monitorFxChainEnabled[input] = enabled;
    return EngineResult.ok;
  }

  @override
  int laneFxFingerprint({required int channel, required int lane}) =>
      FxFingerprint.offset;

  @override
  int monitorFxFingerprint({required int input}) => FxFingerprint.offset;

  /// Per-lane wet-cache states this fake reports, keyed by `(channel, lane)`;
  /// anything unseeded reads as [LaneCacheState.live].
  final Map<(int, int), LaneCacheState> seededLaneCacheStates = {};

  /// How many batched [laneCacheStates] sweeps ran — lets a widget test prove
  /// the telemetry gate stops the engine read, not just the rendering.
  int laneCacheSweeps = 0;

  @override
  Map<(int, int), LaneCacheState> laneCacheStates() {
    laneCacheSweeps++;
    final states = <(int, int), LaneCacheState>{};
    for (var t = 0; t < nextSnapshot.tracks.length; t++) {
      for (var l = 0; l < kMaxLanes; l++) {
        states[(t, l)] = seededLaneCacheStates[(t, l)] ?? LaneCacheState.live;
      }
    }
    return states;
  }

  /// The Transpose render states this fake reports, keyed by channel;
  /// anything unseeded reads as [LaneCacheState.live].
  final Map<int, LaneCacheState> seededTransposeCacheStates = {};

  @override
  LaneCacheState transposeCacheState({required int channel}) =>
      seededTransposeCacheStates[channel] ?? LaneCacheState.live;

  /// Per-output structural gate passed to [setOutputEnabled].
  final Map<int, bool> outputEnabled = {};

  @override
  EngineResult setOutputEnabled({required int output, required bool enabled}) {
    outputEnabled[output] = enabled;
    return EngineResult.ok;
  }

  @override
  Float32List readVisual() => Float32List(0);

  /// How many times [readTrackVisual] was called — the copy across the
  /// engine boundary the waveform readers are meant to take once per
  /// content change, not once per poll.
  int trackVisualReads = 0;

  @override
  Float32List readTrackVisual(int channel) {
    trackVisualReads++;
    return Float32List(0);
  }

  /// What [readLoopNotes] returns, by channel; a missing one has none and a
  /// null one is still being looked for.
  final loopNotes = <int, Float32List?>{};

  @override
  Float32List? readLoopNotes(int channel) =>
      loopNotes.containsKey(channel) ? loopNotes[channel] : Float32List(0);

  @override
  Float32List exportTrack(int channel) => Float32List(0);

  /// PCM returned by [exportTrackLane], keyed by `(channel, lane)` — empty
  /// (the pre-existing default) unless a test seeds it, matching a real
  /// engine reporting nothing settled to export for that lane.
  final Map<(int, int), Float32List> laneExports = {};

  @override
  Float32List exportTrackLane(int channel, int lane) =>
      laneExports[(channel, lane)] ?? Float32List(0);

  @override
  EngineResult importTrack(int channel, Float32List pcm) => EngineResult.ok;

  /// Spans [importSpan] gave, by channel (#1179 Part 4b).
  final Map<int, int> importedSpans = {};

  @override
  EngineResult importSpan(int channel, int spanFrames) {
    importedSpans[channel] = spanFrames;
    return EngineResult.ok;
  }

  /// Anchors [importAnchor] gave, by channel (#854).
  final Map<int, int> importedAnchors = {};

  @override
  EngineResult importAnchor(int channel, int anchorLap) {
    importedAnchors[channel] = anchorLap;
    return EngineResult.ok;
  }

  @override
  EngineResult importTrackLane(int channel, int lane, Float32List pcm) =>
      EngineResult.ok;

  /// Per-track content revisions; a test bumps one to stand for a write.
  final Map<int, int> audioRevs = {};

  @override
  int trackAudioRev(int channel) => audioRevs[channel] ?? 0;

  @override
  Float32List exportLayer(int channel, int lane, int ordinal) => ordinal == 0
      ? laneExports[(channel, lane)] ?? Float32List(0)
      : Float32List(0);

  /// Heard images (#1713) of the ordinal-0 layers, keyed by
  /// `(channel, lane)`: what [writeLayer] staged, or a test seeds.
  final Map<(int, int), Float32List> laneHeardExports = {};

  @override
  Float32List exportLayerHeard(int channel, int lane, int ordinal) =>
      ordinal == 0
      ? laneHeardExports[(channel, lane)] ?? Float32List(0)
      : Float32List(0);

  @override
  Float32List exportTrackLaneHeard(int channel, int lane) =>
      laneHeardExports[(channel, lane)] ?? Float32List(0);

  final Map<(int, int, int, bool), List<double>> _imported = {};

  @override
  EngineResult beginLayer(
    int channel,
    int lane,
    int ordinal, {
    required int frames,
    RecordedRate? recordedAt,
    bool heard = false,
  }) {
    _imported[(channel, lane, ordinal, heard)] = [];
    if (lane == 0 && !heard) _importedLengths[(channel, ordinal)] = frames;
    return EngineResult.ok;
  }

  @override
  EngineResult writeLayer(
    int channel,
    int lane,
    int ordinal,
    Float32List pcm, {
    bool heard = false,
  }) {
    final image = _imported[(channel, lane, ordinal, heard)]!..addAll(pcm);
    if (ordinal == 0) {
      (heard ? laneHeardExports : laneExports)[(channel, lane)] =
          Float32List.fromList(image);
    }
    return EngineResult.ok;
  }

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
  }) {
    _importedDepths[channel] = (history.undoCount, history.redoCount);
    return EngineResult.ok;
  }

  final _importedDepths = <int, (int, int)>{};
  final _importedLengths = <(int, int), int>{};

  @override
  EngineResult commitSession(int baseFrames, {required int loopBeats}) {
    final tracks = [...nextSnapshot.tracks];
    for (final entry in _importedDepths.entries) {
      final length = _importedLengths[(entry.key, entry.value.$1)];
      if (length == null || length == 0) return EngineResult.invalid;
      tracks[entry.key] = TrackSnapshot(
        state: TrackState.stopped,
        fade: installedFades[entry.key] ?? const FadeImage(),
        volume: 1,
        muted: false,
        lengthFrames: length,
        undoDepth: entry.value.$1,
        redoDepth: entry.value.$2,
        rms: 0,
        peak: 0,
      );
    }
    nextSnapshot = nextSnapshot.copyWith(
      tracks: tracks,
      masterLengthFrames: baseFrames,
    );
    _importedDepths.clear();
    _importedLengths.clear();
    return EngineResult.ok;
  }

  // --- Performance recording capture ---

  /// Call counters for [perfArm] / [perfDisarm].
  int perfArmCalls = 0;
  int perfDisarmCalls = 0;

  /// Result returned by [perfArm].
  EngineResult perfArmResult = EngineResult.ok;

  /// Result returned by [perfDisarm].
  EngineResult perfDisarmResult = EngineResult.ok;

  /// The `captureDir` passed to the most recent [perfArm] call.
  String? lastPerfCaptureDir;

  /// The target of the most recent perfArm.
  PerfTarget? lastPerfTarget;

  bool? _publishedPerfArmed;
  bool? _frozenPerfFollowOutput;
  int? _frozenPerfCaptureBus;
  int? _frozenPerfCaptureMask;
  int? _frozenPerfOutputEnabledMask;
  double? _frozenPerfOutputLevel;
  bool? _frozenPerfOutputMuted;

  @override
  void perfNoteLoop(int channel, int rev) {}

  @override
  EngineResult perfArm(PerfTarget target) {
    final captureDir = target.captureDir;
    lastPerfTarget = target;
    perfArmCalls++;
    lastPerfCaptureDir = captureDir;
    if (!perfArmResult.isOk) return perfArmResult;
    if (!publishPerfCommands) return EngineResult.ok;
    final source = nextSnapshot;
    final channels = source.outputChannels;
    if (channels <= 0 || channels > 32) return EngineResult.invalid;
    final available = (1 << channels) - 1;
    final enabled = source.outputEnabledMask & available;
    if (enabled == 0) return EngineResult.invalid;
    final firstChannel = (enabled & -enabled).bitLength - 1;
    final bus = firstChannel ~/ 2;
    _frozenPerfCaptureBus = bus;
    _frozenPerfCaptureMask = enabled & (0x3 << (2 * bus));
    _frozenPerfOutputEnabledMask = source.outputEnabledMask;
    _frozenPerfFollowOutput = perfFollowOutput ?? source.perfFollowOutput;
    _frozenPerfOutputLevel =
        outputLevel[bus] ??
        (bus < source.outputLevels.length ? source.outputLevels[bus] : 1);
    _frozenPerfOutputMuted =
        outputMuted[bus] ??
        (bus < source.outputMuted.length && source.outputMuted[bus]);
    _publishedPerfArmed = true;
    return EngineResult.ok;
  }

  @override
  EngineResult perfDisarm() {
    perfDisarmCalls++;
    if (!perfDisarmResult.isOk) return perfDisarmResult;
    if (publishPerfCommands) _publishedPerfArmed = false;
    // The engine's last act for a take is its sidecar: without one, a take
    // cannot be finalized.
    if (lastPerfCaptureDir case final dir?
        when Directory(dir).existsSync() &&
            FileSystemEntity.typeSync('$dir/performance.json') ==
                FileSystemEntityType.notFound) {
      File('$dir/performance.json').writeAsStringSync(
        '{"sample_rate": 48000, "channel_layout": {"master_channels": 2}, '
        '"capture_frames": 0}',
      );
    }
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

  /// Result returned by [renderBegin].
  EngineResult renderBeginResult = EngineResult.ok;

  /// The `captureDir` passed to the most recent [renderBegin] call.
  String? lastRenderCaptureDir;

  /// Progress reported by [renderPoll].
  PerformanceRenderProgress renderProgress = PerformanceRenderProgress.empty;

  /// Track statuses reported by [renderTrackStatuses].
  List<PerformanceRenderTrackStatus> renderStatuses = const [];

  @override
  EngineResult renderBegin(String captureDir) {
    lastRenderCaptureDir = captureDir;
    return renderBeginResult;
  }

  @override
  PerformanceRenderProgress renderPoll() => renderProgress;

  @override
  List<PerformanceRenderTrackStatus> renderTrackStatuses() => renderStatuses;

  @override
  EngineResult renderCancel() {
    renderCancelCalls++;
    renderProgress = PerformanceRenderProgress.empty;
    return EngineResult.ok;
  }

  /// How many times [renderCancel] ran.
  int renderCancelCalls = 0;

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
  BounceGroup? bounceGroup({required int channel, required bool redo}) =>
      bounceGroups[(channel, redo: redo)];

  @override
  EngineResult withdrawBounce({required int channel}) => EngineResult.invalid;

  /// What [bounceGroup] answers, by track and direction.
  final Map<(int, {bool redo}), BounceGroup> bounceGroups = {};

  // --- Plugin hosting (scan: part 2; slots: part 3) ---

  @override
  EngineResult scanBegin({bool rescan = false}) {
    pluginScanCount++;
    return EngineResult.ok;
  }

  @override
  PluginScanProgress scanPoll() => PluginScanProgress(
    done: !pluginScanPending,
    found: pluginScanPending ? 0 : pluginScanResults.length,
    scanned: pluginScanPending ? 0 : pluginScanResults.length,
    total: pluginScanResults.length,
  );

  /// What a scan finds. Seed it to stand a plugin catalog up in a widget
  /// test without a real host.
  List<PluginDescriptor> pluginScanResults = const [];

  /// Holds a scan open, so a test can observe the state DURING one.
  ///
  /// Without this every poll reports `done: true` and no test can render a
  /// mid-scan surface — which is how "Looking for plugins…" and the browse
  /// row it disables went untested.
  bool pluginScanPending = false;

  /// How many scans were started, for asserting a rescan did not happen.
  int pluginScanCount = 0;

  @override
  List<PluginDescriptor> scanResults() => pluginScanResults;

  @override
  EngineResult scanCancel() => EngineResult.ok;

  @override
  PluginSlotHandle? setLanePlugin({
    required int channel,
    required int lane,
    required int index,
    required String pluginId,
  }) => MockPluginSlotHandle('fake-plugin');

  @override
  PluginSlotHandle? setMonitorPlugin({
    required int input,
    required int index,
    required String pluginId,
  }) => MockPluginSlotHandle('fake-plugin');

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
  EngineResult setFxRecipe({
    required FxOwner owner,
    required FxRecipe recipe,
    required int revision,
    int channel = 0,
    int lane = 0,
  }) {
    if (!recipe.isValid || revision <= 0) return EngineResult.invalid;
    if (!fxRecipeResult.isOk) return fxRecipeResult;
    final key = (owner, channel, lane);
    if (pendingFxRecipeRevisions.containsKey(key)) return EngineResult.notReady;
    fxRecipes[key] = recipe;
    pendingFxRecipeRevisions[key] = revision;
    if (publishFxRecipes) {
      publishFxRecipe(owner: owner, channel: channel, lane: lane);
    }
    return EngineResult.ok;
  }

  /// Simulates the callback applying one admitted recipe.
  void publishFxRecipe({
    required FxOwner owner,
    int channel = 0,
    int lane = 0,
  }) {
    final key = (owner, channel, lane);
    final revision = pendingFxRecipeRevisions.remove(key);
    if (revision != null) fxRecipeRevisions[key] = revision;
  }

  @override
  int fxRecipeRevision({
    required FxOwner owner,
    int channel = 0,
    int lane = 0,
  }) => fxRecipeRevisions[(owner, channel, lane)] ?? 0;

  @override
  PluginSlotHandle? preparePlugin({required String pluginId}) =>
      MockPluginSlotHandle(pluginId);

  @override
  EngineResult discardPreparedPlugin(PluginSlotHandle slot) => EngineResult.ok;

  @override
  EngineResult preparePluginParam(
    PluginSlotHandle slot,
    int paramId,
    double value,
  ) => EngineResult.ok;

  @override
  void dispose() => disposeCalls++;

  /// Channels passed to [cancelArm], in call order.
  final List<int> cancelledArms = [];

  @override
  EngineResult cancelArm({required int channel}) {
    cancelledArms.add(channel);
    return EngineResult.ok;
  }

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

class _LengthSnapshot extends EngineSnapshot {
  new(
    FakeAudioEngine engine,
    EngineSnapshot source,
    Map<int, int> lengths,
    LooperMode? mode,
    int mixRevision, {
    required bool perfStopped,
    required PerfStopReason? perfStopReason,
    required bool? perfArmed,
    required bool? perfFollowOutput,
    required int? perfCaptureBus,
    required int? perfCaptureMask,
    required int? perfOutputEnabledMask,
    required double? perfOutputLevel,
    required bool? perfOutputMuted,
  }) : super(
         clockSync: engine.simulatedClock,
         isRunning: source.isRunning,
         sampleRate: source.sampleRate,
         bufferFrames: source.bufferFrames,
         framesProcessed: source.framesProcessed,
         xrunCount: source.xrunCount,
         inputRms: source.inputRms,
         inputPeak: source.inputPeak,
         outputRms: source.outputRms,
         latencyState: source.latencyState,
         measuredLatencyMs: source.measuredLatencyMs,
         outputPeak: source.outputPeak,
         devicePresent: source.devicePresent,
         inputChannels: source.inputChannels,
         outputChannels: source.outputChannels,
         outputBusCount: source.outputBusCount,
         outputFaultCounts: source.outputFaultCounts,
         excludedInputMask: source.excludedInputMask,
         inputClipMask: source.inputClipMask,
         masterLengthFrames: source.masterLengthFrames,
         masterPositionFrames: source.masterPositionFrames,
         recordOffsetFrames: source.recordOffsetFrames,
         fxAddedLatencyFrames: source.fxAddedLatencyFrames,
         masterGain: source.masterGain,
         tunerHz: source.tunerHz,
         tunerConfidence: source.tunerConfidence,
         tunerInput: source.tunerInput,
         tunerMuteMask: source.tunerMuteMask,
         latencyRequest: source.latencyRequest,
         outputEnabledMask: source.outputEnabledMask,
         isPerfArmed: perfArmed ?? source.isPerfArmed,
         perfFrames: source.perfFrames,
         perfOverruns: source.perfOverruns,
         perfZeroFilledFrames: source.perfZeroFilledFrames,
         perfStopped: perfStopped || source.perfStopped,
         perfStopReason: perfStopReason ?? source.perfStopReason,
         perfOvers: source.perfOvers,
         perfCaptureStreams: source.perfCaptureStreams,
         perfCaptureFrameBytes: source.perfCaptureFrameBytes,
         perfFollowOutput: perfFollowOutput ?? source.perfFollowOutput,
         perfCaptureBus: perfCaptureBus ?? source.perfCaptureBus,
         perfCaptureMask: perfCaptureMask ?? source.perfCaptureMask,
         perfOutputEnabledMask:
             perfOutputEnabledMask ?? source.perfOutputEnabledMask,
         perfOutputLevel: perfOutputLevel ?? source.perfOutputLevel,
         perfOutputMuted: perfOutputMuted ?? source.perfOutputMuted,
         tempoBpm: source.tempoBpm,
         tempoSource: source.tempoSource,
         tsNum: source.tsNum,
         tsDen: source.tsDen,
         syncTempo: source.syncTempo,
         quantizeDiv: engine.lastQuantizeDiv ?? source.quantizeDiv,
         loopBars: source.loopBars,
         tempoSettling: source.tempoSettling,
         tempoEstimateBpm: source.tempoEstimateBpm,
         tempoConfidence: source.tempoConfidence,
         tempoEstimateTrack: source.tempoEstimateTrack,
         loopBeats: source.loopBeats,
         currentBeat: source.currentBeat,
         clickMode: source.clickMode,
         clickModeRevision: source.clickModeRevision,
         clickModeResult: source.clickModeResult,
         clickMask: source.clickMask,
         clickVolume: source.clickVolume,
         countInBars: source.countInBars,
         recordStartRevision: source.recordStartRevision,
         recordStartResult: source.recordStartResult,
         countingIn: source.countingIn,
         countInBeatsLeft: source.countInBeatsLeft,
         looperMode: mode ?? source.looperMode,
         primaryTrack: source.primaryTrack,
         rhythmMask: source.rhythmMask,
         tapTempoRefusals: source.tapTempoRefusals,
         speed: source.speed,
         transposeBypass: source.transposeBypass,
         recordedTempoBpm: source.recordedTempoBpm,
         recordedLengthFrames: source.recordedLengthFrames,
         songQueuedTrack: source.songQueuedTrack,
         songQueueProgress: source.songQueueProgress,
         songLastSection: source.songLastSection,
         followTempo: source.followTempo,
         tempoFollow: source.tempoFollow,
         pitchMode: source.pitchMode,
         loopQuantize: source.loopQuantize,
         loopQuantizeBypass: source.loopQuantizeBypass,
         quantize: engine.lastQuantize ?? source.quantize,
         recordTimingRevision: engine.recordTimingRevision,
         recordTimingResult: 0,
         autoRecord: source.autoRecord,
         overdubFeedback: source.overdubFeedback,
         mixRevision: mixRevision,
         inputPeaks: source.inputPeaks,
         monitorPeaks: source.monitorPeaks,
         outputPeaks: source.outputPeaks,
         tracks: [
           for (var channel = 0; channel < source.tracks.length; channel++)
             _LengthTrack(
               source.tracks[channel],
               lengths[channel],
               heard: {
                 for (final (t, l) in engine.heardLanes)
                   if (t == channel) l,
               },
               imageRevision: engine.imageRevisions[channel],
               solo: engine.trackSolo[channel],
               oneShot: engine.trackOneShot[channel],
               timing: engine.lastQuantize == null
                   ? null
                   : (
                       enabled: engine.trackQuantize[channel],
                       division: engine.trackQuantizeDiv[channel],
                     ),
             ),
         ],
       );
}

class _LengthTrack extends TrackSnapshot {
  new(
    TrackSnapshot source,
    int? bars, {
    Set<int> heard = const {},
    int? imageRevision,
    bool? solo,
    bool? oneShot,
    ({bool? enabled, GridDivision? division})? timing,
  }) : super(
         imageRevision: imageRevision ?? source.imageRevision,
         solo: solo ?? source.solo,
         peakL: source.peakL,
         peakR: source.peakR,
         state: source.state,
         fade: source.fade,
         reversed: source.reversed,
         headRate: source.headRate,
         transpose: source.transpose,
         followTempoOverride: source.followTempoOverride,
         pitchModeOverride: source.pitchModeOverride,
         loopQuantizeOverride: source.loopQuantizeOverride,
         loopQuantizeState: source.loopQuantizeState,
         pitchEffectiveCents: source.pitchEffectiveCents,
         spanFrames: source.spanFrames,
         anchorLap: source.anchorLap,
         volume: source.volume,
         muted: source.muted,
         lengthFrames: source.lengthFrames,
         undoDepth: source.undoDepth,
         rms: source.rms,
         peak: source.peak,
         clearRestore: source.clearRestore,
         redoDepth: source.redoDepth,
         peelDepth: source.peelDepth,
         historySeq: source.historySeq,
         multiple: source.multiple,
         syncDivisor: source.syncDivisor,
         lengthHistoryRefusals: source.lengthHistoryRefusals,
         takeSnaps: source.takeSnaps,
         takeSnapUndos: source.takeSnapUndos,
         inputMask: source.inputMask,
         outputMask: source.outputMask,
         layerInFlight: source.layerInFlight,
         pending: source.pending,
         pendingLaunch: source.pendingLaunch,
         lengthPresetBars: bars ?? source.lengthPresetBars,
         oneShot: oneShot ?? source.oneShot,
         settledTakeId: source.settledTakeId,
         positionFrames: source.positionFrames,
         captureFrames: source.captureFrames,
         captureTargetFrames: source.captureTargetFrames,
         captureVizPoints: source.captureVizPoints,
         wait: source.wait,
         waitProgress: source.waitProgress,
         waitFrames: source.waitFrames,
         pendingTrigger: source.pendingTrigger,
         quantizeOverride: timing == null
             ? source.quantizeOverride
             : timing.enabled,
         quantizeDivOverride: timing == null
             ? source.quantizeDivOverride
             : timing.division,
         overdubFeedbackOverride: source.overdubFeedbackOverride,
         lanes: [
           for (
             var l = 0;
             l < [source.lanes.length, ...heard.map((l) => l + 1)].fold(0, max);
             l++
           )
             _HeardLane(
               l < source.lanes.length ? source.lanes[l] : null,
               heard: heard.contains(l),
             ),
         ],
       );
}

/// A lane as the source has it (an empty one past its lanes), reporting a
/// heard image where a published take recorded one.
class _HeardLane extends LaneSnapshot {
  new(LaneSnapshot? source, {required bool heard})
    : super(
        inputChannel: source?.inputChannel ?? -1,
        outputMask: source?.outputMask ?? 0x3,
        volume: source?.volume ?? 1,
        pan: source?.pan ?? 0,
        muted: source?.muted ?? false,
        lengthFrames: source?.lengthFrames ?? 0,
        rms: source?.rms ?? 0,
        peak: source?.peak ?? 0,
        recoverable: source?.recoverable ?? false,
        heard: heard || (source?.heard ?? false),
        source: source?.source ?? LaneSource.heard,
      );
}
