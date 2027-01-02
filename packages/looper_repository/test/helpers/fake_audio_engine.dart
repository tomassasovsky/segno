import 'dart:typed_data';

import 'package:segno_engine/segno_engine.dart';
import 'package:segno_engine/testing.dart';

/// A controllable in-memory [AudioEngine] for repository tests.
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

  /// Snapshot returned by [snapshot] (mutate between ticks in tests).
  EngineSnapshot _nextSnapshot = const EngineSnapshot.initial().copyWith(
    tracks: List.generate(8, (_) => const TrackSnapshot.empty()),
  );
  EngineSnapshot get nextSnapshot => _nextSnapshot;
  set nextSnapshot(EngineSnapshot value) {
    _nextSnapshot = value;
    publishedMode = null;
  }

  LooperMode? publishedMode;
  bool commandsAreSettled = true;
  bool publishClickCommands = true;
  bool publishClickModeCommands = true;
  bool publishRecordStartCommands = true;
  bool publishLengthCommands = true;
  bool publishModeCommands = true;
  final Map<int, int> publishedLengths = {};

  /// Device name reported by [deviceName].
  String deviceNameValue = 'Fake Device';

  /// Records the command names forwarded to the engine, in order.
  final List<String> calls = <String>[];

  double? lastVolume;
  bool? lastMuted;
  EngineConfig? lastConfig;

  /// Result returned by [start].
  EngineResult startResult = EngineResult.ok;

  @override
  String get version => 'fake-engine';

  @override
  String get deviceName => deviceNameValue;

  @override
  EngineResult start(EngineConfig config) {
    lastConfig = config;
    calls.add('start');
    if (startResult.isOk) {
      _nextSnapshot = _nextSnapshot.copyWith(
        clickModeRevision: 0,
        clickModeResult: 0,
        recordStartRevision: 0,
        recordStartResult: 0,
      );
      pendingMix = null;
      pendingImages.clear();
      imageRevisions.clear();
      mixRevision = 0;
      liveMix.clear();
      sourceImages.clear();
      recipes.clear();
      recipeRevisions.clear();
      pendingRecipeRevisions.clear();
    }
    return startResult;
  }

  @override
  EngineResult stop() {
    calls.add('stop');
    return EngineResult.ok;
  }

  /// Result returned by [reopen].
  ReopenResult reopenResult = (
    result: EngineResult.ok,
    outcome: ReopenOutcome.retained,
    droppedTracks: 0,
    openedRate: 0,
  );

  @override
  ReopenResult reopen(EngineConfig config) {
    lastConfig = config;
    calls.add('reopen');
    return reopenResult;
  }

  /// How many times [snapshot] was called — the FFI walk a periodic reader
  /// must not pay per tick.
  int snapshotCalls = 0;

  @override
  bool get commandsSettled =>
      commandsAreSettled && pendingRecipeRevisions.isEmpty;

  /// Runs after every [snapshot] read — lets a test change [nextSnapshot]
  /// between two consecutive reads (the state moved under a caller).
  void Function()? afterSnapshot;

  @override
  EngineSnapshot snapshot() {
    snapshotCalls++;
    final result = _LengthSnapshot(
      nextSnapshot,
      publishedLengths,
      publishedMode,
      this,
    );
    afterSnapshot?.call();
    return result;
  }

  @override
  CallbackTelemetry callbackTelemetry() => nextCallbackTelemetry;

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

  /// The value [callbackTelemetry] returns.
  CallbackTelemetry nextCallbackTelemetry = CallbackTelemetry.empty;

  /// Loopback detection result returned by [detectLoopback].
  LoopbackInfo loopback = const LoopbackInfo.none();

  @override
  LoopbackInfo detectLoopback() {
    calls.add('detectLoopback');
    return loopback;
  }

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
  List<AudioDevice> enumerateDevices() {
    calls.add('enumerateDevices');
    return devices;
  }

  @override
  EngineResult measureLatencyPath({
    required int output,
    required int input,
    required double amplitude,
    required int request,
  }) {
    calls.add('measureLatencyPath');
    lastLatencyPath = (
      output: output,
      input: input,
      amplitude: amplitude,
      request: request,
    );
    return measureLatencyResult;
  }

  /// The arguments of the last [measureLatencyPath].
  ({int output, int input, double amplitude, int request})? lastLatencyPath;

  /// What [measureLatencyPath] answers.
  EngineResult measureLatencyResult = EngineResult.ok;

  /// The request of the last [cancelLatency].
  int? lastCancelledLatency;

  @override
  EngineResult cancelLatency({required int request}) {
    calls.add('cancelLatency');
    lastCancelledLatency = request;
    return EngineResult.ok;
  }

  /// Last channel seen by a channel-scoped command.
  int? lastChannel;

  EngineResult mixResult = EngineResult.ok;
  EngineResult recordResult = EngineResult.ok;
  bool publishMixCommands = true;
  bool publishRecordImages = true;
  int mixRevision = 0;
  final Map<(int, int), StereoMix> liveMix = {};
  final Map<(int, int), StereoMix> sourceImages = {};
  void composeLane((int, int) key) {
    final live = liveMix[key] ?? (gain: 1.0, pan: 0.0);
    final source = sourceImages[key] ?? (gain: 1.0, pan: 0.0);
    laneVol[key] = live.gain * source.gain;
    lanePan[key] = (live.pan + source.pan).clamp(-1.0, 1.0);
  }

  final Map<int, double> trackLevels = {};
  EngineMixSettings? pendingMix;
  final Map<int, RecordImage> pendingImages = {};
  RecordImage? lastRecordImage;
  final Map<int, int> imageRevisions = {};

  /// What [toggleFade], [toggleReverse] and [editLength] admit (refused by
  /// default) and the receipt an admitted request answers later.
  EngineResult editAdmission = EngineResult.invalid;
  EngineResult editResult = EngineResult.ok;

  /// Every admitted Fade toggle, Reverse toggle and length edit, in order.
  final List<({String kind, int channel, Object? value})> editCalls = [];

  /// Requests whose receipt the callback has not answered yet: they read as
  /// unsettled until [answerWithheld] releases them.
  final Set<int> withheldRequests = {};

  /// Whether new admissions are withheld (see [withheldRequests]).
  bool withholdReceipts = false;

  /// Answers every withheld request with its queued result.
  void answerWithheld() => withheldRequests.clear();

  RequestAdmission _admitEdit(String kind, int channel, Object? value) {
    if (!editAdmission.isOk) return (result: editAdmission, request: 0);
    editCalls.add((kind: kind, channel: channel, value: value));
    final request = ++_fadeRequest;
    _fadeResults[request] = editResult;
    if (withholdReceipts) withheldRequests.add(request);
    return (result: EngineResult.ok, request: request);
  }

  @override
  RequestAdmission toggleFade({
    required int channel,
    required double seconds,
  }) => _admitEdit('fade', channel, seconds);

  final Map<int, FadeImage> installedFades = {};
  final Map<int, EngineResult> _fadeResults = {};
  int _fadeRequest = 0;

  @override
  RequestAdmission fadeTo({
    required int channel,
    required bool fadeIn,
    required double seconds,
  }) => _admitEdit('fadeTo', channel, (fadeIn, seconds));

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
      _admitEdit('reverse', channel, null);

  /// Directions accepted by [installReverse], keyed by channel; the next
  /// [commitSession] publishes them, and a clear drops them with the material.
  final Map<int, bool> installedReverses = {};

  /// Result [installReverse] admits with; `ok` posts and settles a receipt.
  EngineResult installReverseResult = EngineResult.ok;

  @override
  RequestAdmission editLength({
    required int channel,
    required LengthEdit edit,
  }) => _admitEdit('length', channel, edit);

  @override
  RequestAdmission installReverse({
    required int channel,
    required bool reversed,
  }) {
    if (!installReverseResult.isOk) {
      return (result: installReverseResult, request: 0);
    }
    installedReverses[channel] = reversed;
    final request = ++_fadeRequest;
    _fadeResults[request] = EngineResult.ok;
    return (result: EngineResult.ok, request: request);
  }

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

  /// Pitches accepted by [installTranspose], keyed by channel; the next
  /// [commitSession] publishes them, and a clear drops them with the material.
  final Map<int, int> installedTransposes = {};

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
  }) => _admitTranspose(() {
    lastTransposeInstall = (channel: channel, semitones: semitones);
    installedTransposes[channel] = semitones;
  });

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
  EngineResult? readRequestResult(int request) =>
      withheldRequests.contains(request) ? null : _fadeResults.remove(request);

  @override
  EngineResult setMix(EngineMixSettings settings) {
    calls.add('setMix');
    if (!settings.isValid) return EngineResult.invalid;
    if (!mixResult.isOk) return mixResult;
    pendingMix = settings;
    if (publishMixCommands) publishMix();
    return EngineResult.ok;
  }

  void publishMix() {
    final settings = pendingMix;
    if (settings == null) return;
    laneInput.addAll(settings.laneInputs);
    laneOutput.addAll(settings.laneOutputs);
    laneCount.addAll(settings.laneCounts);
    liveMix.addAll(settings.lanes);
    sourceImages.addAll(settings.images);
    <(int, int)>{
      ...settings.lanes.keys,
      ...settings.images.keys,
    }.forEach(composeLane);
    for (final e in settings.monitors.entries) {
      monitorVolume[e.key] = e.value.gain;
      monitorPan[e.key] = e.value.pan;
    }
    inputTrim.addAll(settings.trims);
    trackSolo.addAll(settings.solos);
    trackLevels.addAll(settings.trackLevels);
    for (final e in settings.outputs.entries) {
      outputLevel[e.key] = e.value.level;
      outputMuted[e.key] = e.value.muted;
      outputMono[e.key] = e.value.mono;
      outputBalance[e.key] = e.value.balance;
    }
    mixRevision = settings.revision;
    pendingMix = null;
  }

  @override
  EngineResult recordWithImage(RecordImage image, {int channel = 0}) {
    lastRecordImage = image;
    final result = record(channel: channel);
    if (!result.isOk) return result;
    pendingImages[channel] = image;
    if (publishRecordImages) publishImage(channel);
    return EngineResult.ok;
  }

  void publishImage(int channel) {
    final image = pendingImages.remove(channel);
    if (image == null) return;
    // The native capture start force-unmutes every lane on the track.
    for (final key in laneMute.keys.where((key) => key.$1 == channel)) {
      laneMute[key] = false;
    }
    for (final e in image.lanes.entries) {
      sourceImages[(channel, e.key)] = e.value;
      composeLane((channel, e.key));
    }
    for (final e in image.laneFx.entries) {
      recipes[(FxOwner.lane, channel, e.key)] = e.value;
      recipeRevisions.remove((FxOwner.lane, channel, e.key));
    }
    if (!refuseHeardImages) {
      for (final lane in image.heardLanes) {
        heardLanes.add((channel, lane));
      }
    }
    imageRevisions[channel] = image.revision;
  }

  /// A published take gets no heard image, as when the engine could not
  /// allocate one (#1713).
  bool refuseHeardImages = false;

  /// Lanes whose live take holds a heard image (#1713): a published take's
  /// [RecordImage.heardLanes], and [heardAttach]. The snapshot reports them.
  final Set<(int, int)> heardLanes = {};

  @override
  EngineResult record({int channel = 0}) {
    lastChannel = channel;
    calls.add('record');
    return recordResult;
  }

  @override
  EngineResult stopTrack({int channel = 0}) {
    lastChannel = channel;
    calls.add('stopTrack');
    return EngineResult.ok;
  }

  @override
  EngineResult stopTrackWhen(
    TrackStop when, {
    int channel = 0,
    double fadeSeconds = 0,
    bool last = false,
  }) {
    lastChannel = channel;
    calls.add('stopTrackWhen:${when.name}:$fadeSeconds:$last');
    return EngineResult.ok;
  }

  @override
  EngineResult spareTail({int channel = 0, int following = 0}) {
    lastChannel = channel;
    calls.add('spareTail');
    return EngineResult.ok;
  }

  @override
  EngineResult play({int channel = 0, bool aligned = false}) {
    lastChannel = channel;
    calls.add(aligned ? 'playAligned' : 'play');
    return EngineResult.ok;
  }

  @override
  EngineResult clear({int channel = 0}) {
    lastChannel = channel;
    calls.add('clear');
    installedReverses.remove(channel);
    installedTransposes.remove(channel);
    if (importedTracks.remove(channel) != null) {
      importedLanes.removeWhere((key, _) => key.$1 == channel);
      importedLayers.removeWhere((key, _) => key.$1 == channel);
      finalizedHistory.remove(channel);
      finalizedLengths.remove(channel);
      final tracks = [..._nextSnapshot.tracks];
      tracks[channel] = const TrackSnapshot.empty();
      _nextSnapshot = _nextSnapshot.copyWith(
        tracks: tracks,
        masterLengthFrames: importedTracks.isEmpty
            ? 0
            : _nextSnapshot.masterLengthFrames,
      );
    }
    return EngineResult.ok;
  }

  @override
  EngineResult clearUndoable({int channel = 0}) {
    lastChannel = channel;
    calls.add('clearUndoable');
    if (refuseClearChannels.contains(channel)) return EngineResult.notReady;
    return nextClearUndoableResult;
  }

  EngineResult nextClearUndoableResult = EngineResult.ok;

  /// Channels whose undoable clear the engine refuses.
  Set<int> refuseClearChannels = {};

  /// What the next [undo] would do. Tests set this to stand in for the engine's
  /// restore-point bookkeeping, which the real engine owns.
  bool undoRestoresClearResult = false;

  /// Per-channel override of [undoRestoresClearResult]: when set, only these
  /// channels restore a clear on their next undo.
  Set<int>? undoRestoresClearChannels;

  /// The channels whose next redo re-applies a clear.
  Set<int> redoReclearsChannels = {};

  /// The channels whose frozen restore point is still to be filed.
  Set<int> clearRestorePendingChannels = {};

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
    calls.add('historyModeGate');
    historyModeGateCalls.add((channels: channels, redo: redo));
    return nextHistoryModeGate;
  }

  @override
  bool clearRestorePending({int channel = 0}) =>
      clearRestorePendingChannels.contains(channel);

  /// The channels a posted command empties once the callback runs.
  Set<int> emptyPendingChannels = {};

  @override
  bool emptyPending({int channel = 0}) =>
      emptyPendingChannels.contains(channel);

  @override
  bool redoReclears({int channel = 0}) {
    calls.add('redoReclears');
    return redoReclearsChannels.contains(channel);
  }

  @override
  bool undoRestoresClear({int channel = 0}) {
    lastChannel = channel;
    calls.add('undoRestoresClear');
    final channels = undoRestoresClearChannels;
    return channels == null
        ? undoRestoresClearResult
        : channels.contains(channel);
  }

  /// Every channel [undo] was asked for, in order.
  final List<int> undoChannels = [];

  @override
  EngineResult undo({int channel = 0}) {
    lastChannel = channel;
    calls.add('undo');
    undoChannels.add(channel);
    return nextUndoResult;
  }

  @override
  EngineResult redo({int channel = 0}) {
    lastChannel = channel;
    calls.add('redo');
    return nextRedoResult;
  }

  @override
  EngineResult peel({int channel = 0}) {
    lastChannel = channel;
    calls.add('peel');
    return nextPeelResult;
  }

  /// Per-channel active lane count passed to [setLaneCount].
  final Map<int, int> laneCount = {};

  @override
  EngineResult setLaneCount({required int channel, required int count}) {
    laneCount[channel] = count;
    calls.add('setLaneCount');
    return EngineResult.ok;
  }

  /// Per-(channel, lane) volume passed to [setLaneVolume].
  final Map<(int, int), double> laneVol = {};

  @override
  EngineResult setLaneVolume(double volume, {int channel = 0, int lane = 0}) {
    laneVol[(channel, lane)] = volume;
    lastVolume = volume;
    lastChannel = channel;
    calls.add('setLaneVolume');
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
    lastChannel = channel;
    calls.add('setLaneMute');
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
    calls.add('setLanePan');
    return EngineResult.ok;
  }

  /// Per-track solo passed to [setTrackSolo].
  final Map<int, bool> trackSolo = {};

  @override
  EngineResult setTrackSolo({required int channel, required bool solo}) {
    trackSolo[channel] = solo;
    calls.add('setTrackSolo');
    return EngineResult.ok;
  }

  /// Per-input capture trim passed to [setInputTrim].
  final Map<int, double> inputTrim = {};

  @override
  EngineResult setInputTrim({required int input, required double gain}) {
    inputTrim[input] = gain;
    calls.add('setInputTrim');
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
    calls.add('setOutputLevel');
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputMute({required int bus, required bool muted}) {
    outputMuted[bus] = muted;
    calls.add('setOutputMute');
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputMono({required int bus, required bool mono}) {
    outputMono[bus] = mono;
    calls.add('setOutputMono');
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputBalance({required int bus, required double balance}) {
    outputBalance[bus] = balance;
    calls.add('setOutputBalance');
    return EngineResult.ok;
  }

  @override
  EngineResult cutSound() {
    cutSoundCalls++;
    calls.add('cutSound');
    return EngineResult.ok;
  }

  @override
  EngineResult setPerfFollowOutput({required bool follow}) {
    perfFollowOutput = follow;
    calls.add('setPerfFollowOutput');
    return EngineResult.ok;
  }

  /// Per-input monitor pan passed to [setMonitorInputPan].
  final Map<int, double> monitorPan = {};

  @override
  EngineResult setMonitorInputPan({required int input, required double pan}) {
    monitorPan[input] = pan;
    calls.add('setMonitorInputPan');
    return EngineResult.ok;
  }

  /// Per-(channel, lane) recorded input channel passed to [setLaneInput].
  final Map<(int, int), int> laneInput = {};

  @override
  EngineResult setLaneInput({
    required int channel,
    required int lane,
    required int inputChannel,
  }) {
    laneInput[(channel, lane)] = inputChannel;
    lastChannel = channel;
    calls.add('setLaneInput');
    return EngineResult.ok;
  }

  /// Per-(channel, lane) output mask passed to [setLaneOutput].
  final Map<(int, int), int> laneOutput = {};

  @override
  EngineResult setLaneOutput({
    required int channel,
    required int lane,
    required int mask,
  }) {
    laneOutput[(channel, lane)] = mask;
    lastChannel = channel;
    calls.add('setLaneOutput');
    return EngineResult.ok;
  }

  int? lastRecordOffset;

  @override
  EngineResult setRecordOffset(int frames) {
    lastRecordOffset = frames;
    calls.add('setRecordOffset');
    return EngineResult.ok;
  }

  bool? lastQuantize;

  final Map<int, bool?> trackQuantize = {};

  /// Per-track division overrides passed to [setRecordTimingSettings].
  final Map<int, GridDivision?> trackQuantizeDiv = {};

  bool publishTimingCommands = true;
  int recordTimingRevision = 0;
  int recordTimingResult = 0;
  @override
  EngineResult setRecordTimingSettings({
    required RecordTiming defaultTiming,
    required GridDivision rememberedDivision,
    required Map<int, RecordTiming> trackOverrides,
    required int editMask,
  }) {
    calls.add('setRecordTimingSettings');
    recordTimingRevision = (recordTimingRevision + 2) & 0xffffffff;
    recordTimingResult = publishTimingCommands ? 0 : -1;
    if (publishTimingCommands) {
      lastQuantize = defaultTiming.quantize;
      lastQuantizeDiv = rememberedDivision;
      for (var c = 0; c < 8; c++) {
        trackQuantize[c] = trackOverrides[c]?.quantize;
        trackQuantizeDiv[c] = trackOverrides[c]?.division;
      }
    }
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
    calls.add('setTrackOverdubFeedback');
    return EngineResult.ok;
  }

  bool? lastRecDub;
  bool? lastAutoRecord;
  double? lastMasterGain;

  /// Every gain [setMasterGain] was sent, in order.
  final List<double> masterGains = [];

  @override
  EngineResult setRecDub({required bool enabled}) {
    lastRecDub = enabled;
    calls.add('setRecDub');
    return EngineResult.ok;
  }

  /// The last value passed to [setTakeSnap].
  bool? lastTakeSnap;

  @override
  EngineResult setTakeSnap({required bool enabled}) {
    lastTakeSnap = enabled;
    calls.add('setTakeSnap');
    return EngineResult.ok;
  }

  @override
  EngineResult setMasterGain(double gain) {
    lastMasterGain = gain;
    masterGains.add(gain);
    calls.add('setMasterGain');
    return EngineResult.ok;
  }

  // ---- TempoControl ----

  double? lastTempoBpm;
  (int, int)? lastTimeSignature;
  bool? lastSyncTempo;
  GridDivision? lastQuantizeDiv;
  ClickMode? lastClickMode;
  int? lastClickOutput;
  double? lastClickVolume;
  int? lastCountIn;

  /// Exact session tempo restores in call order.
  final List<({double bpm, TempoSource source})> tempoRestores = [];

  @override
  EngineResult restoreTempo({
    required double bpm,
    required TempoSource source,
  }) {
    tempoRestores.add((bpm: bpm, source: source));
    calls.add('restoreTempo');
    return EngineResult.ok;
  }

  /// What [clearTempo] answers.
  EngineResult clearTempoResult = EngineResult.ok;

  @override
  EngineResult clearTempo() {
    calls.add('clearTempo');
    return clearTempoResult;
  }

  /// The [scaleLoopBars] calls, as `double` flags.
  final List<bool> scaledLoopBars = [];

  @override
  EngineResult scaleLoopBars({required bool double}) {
    calls.add('scaleLoopBars');
    scaledLoopBars.add(double);
    return EngineResult.ok;
  }

  @override
  EngineResult setTempo(double bpm) {
    lastTempoBpm = bpm;
    calls.add('setTempo');
    return EngineResult.ok;
  }

  @override
  EngineResult setTimeSignature(int num, int den) {
    lastTimeSignature = (num, den);
    calls.add('setTimeSignature');
    return EngineResult.ok;
  }

  @override
  EngineResult tapTempo() {
    calls.add('tapTempo');
    return EngineResult.ok;
  }

  @override
  EngineResult setSyncTempo({required bool on}) {
    lastSyncTempo = on;
    calls.add('setSyncTempo');
    return EngineResult.ok;
  }

  @override
  EngineResult setClickMode(ClickMode mode) {
    lastClickMode = mode;
    calls.add('setClickMode');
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
    calls.add('setClickOutput');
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
    calls.add('setClickVolume');
    return EngineResult.ok;
  }

  @override
  EngineResult setRecordStartSettings({
    required int countInBars,
    required bool soundStart,
    required RecordStartEditKind editKind,
  }) {
    lastCountIn = countInBars;
    lastAutoRecord = soundStart;
    calls.add('setRecordStartSettings');
    if (publishRecordStartCommands) {
      nextSnapshot = nextSnapshot.copyWith(
        countInBars: countInBars,
        autoRecord: soundStart,
        recordStartRevision:
            (_nextSnapshot.recordStartRevision + 1) & 0xffffffff,
        recordStartResult: 0,
      );
    }
    return EngineResult.ok;
  }

  final Map<int, int> trackLengthPreset = {};

  @override
  EngineResult setTrackLengthPreset({required int channel, required int bars}) {
    trackLengthPreset[channel] = bars;
    calls.add('setTrackLengthPreset');
    if (publishLengthCommands) publishedLengths[channel] = bars;
    return EngineResult.ok;
  }

  @override
  EngineResult setTrackLengthPresets(List<int> bars) {
    calls.add('setTrackLengthPresets');
    for (var channel = 0; channel < bars.length; channel++) {
      trackLengthPreset[channel] = bars[channel];
      if (publishLengthCommands) publishedLengths[channel] = bars[channel];
    }
    return EngineResult.ok;
  }

  // ---- LooperModeControl ----

  LooperMode? lastLooperMode;

  /// What [looperModeGate] answers; tests set it to exercise a refusal.
  LooperModeGate nextLooperModeGate = LooperModeGate.open;

  @override
  LooperModeGate looperModeGate(LooperMode mode) {
    calls.add('looperModeGate');
    return nextLooperModeGate;
  }

  /// What [looperModeUnfit] answers.
  List<int> nextLooperModeUnfit = const [];

  @override
  List<int> looperModeUnfit(LooperMode mode) => nextLooperModeUnfit;

  @override
  EngineResult setLooperMode(LooperMode mode) {
    lastLooperMode = mode;
    calls.add('setLooperMode');
    return switch (nextLooperModeGate) {
      LooperModeGate.capturing ||
      LooperModeGate.queued ||
      LooperModeGate.spans => EngineResult.invalid,
      LooperModeGate.open || LooperModeGate.playing => EngineResult.ok,
    };
  }

  @override
  EngineResult setLooperModeWithPresets(LooperMode mode, List<int> bars) {
    final result = setLooperMode(mode);
    if (!result.isOk) return result;
    if (publishModeCommands) publishedMode = mode;
    return setTrackLengthPresets(bars);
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
    calls.add('crownPrimary');
    return EngineResult.ok;
  }

  /// The last mask passed to [setRhythmTracks].
  int? lastRhythmMask;

  @override
  EngineResult setRhythmTracks({required int mask}) {
    lastRhythmMask = mask;
    calls.add('setRhythmTracks');
    return EngineResult.ok;
  }

  /// Per-track One Shot flags passed to [setOneShot].
  final Map<int, bool> trackOneShot = {};

  @override
  EngineResult setOneShot({required int channel, required bool oneShot}) {
    trackOneShot[channel] = oneShot;
    calls.add('setOneShot');
    return EngineResult.ok;
  }

  /// The last values passed to [setLimiter] / [setOverdubFeedback].
  bool? lastLimiterEnabled;
  double? lastLimiterCeiling;
  double? lastOverdubFeedback;

  @override
  EngineResult setOneShotMask({required int channels, required bool oneShot}) {
    for (var channel = 0; channel < 8; channel++) {
      if ((channels & (1 << channel)) != 0) trackOneShot[channel] = oneShot;
    }
    return EngineResult.ok;
  }

  @override
  EngineResult setLimiter({required bool enabled, double ceiling = 0.99}) {
    lastLimiterEnabled = enabled;
    lastLimiterCeiling = ceiling;
    calls.add('setLimiter');
    return EngineResult.ok;
  }

  @override
  EngineResult setOverdubFeedback(double feedback) {
    lastOverdubFeedback = feedback;
    calls.add('setOverdubFeedback');
    return EngineResult.ok;
  }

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
    // D-ENSEED, modeled like the real engine: an actual type CHANGE re-seeds
    // the slot's enabled flag to true, synchronously in this setter — so a
    // repository that pushes enabled bits BEFORE the type/count commands has
    // them clobbered here and fails tests exactly as it would on the native
    // engine (the migrated-disabled-bit bug class).
    if (laneFx[(channel, lane, index)] != type) {
      laneFxEnabled[(channel, lane, index)] = true;
    }
    laneFx[(channel, lane, index)] = type;
    calls.add('setLaneFx');
    return EngineResult.ok;
  }

  @override
  EngineResult setLaneFxCount({
    required int channel,
    required int lane,
    required int count,
    int preCount = 0,
  }) {
    // D-ENSEED's second half: a slot ENTERING the active window seeds
    // enabled, synchronously, like the engine's le_fx_seed_entering_slots.
    for (var s = laneFxCount[(channel, lane)] ?? 0; s < count; s++) {
      laneFxEnabled[(channel, lane, s)] = true;
    }
    laneFxCount[(channel, lane)] = count;
    // Clamped as the native setter clamps it, so a test asserting the pushed
    // split reads what the engine would actually store.
    laneFxPreCount[(channel, lane)] = preCount < 0
        ? 0
        : (preCount > count ? count : preCount);
    calls.add('setLaneFxCount');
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
    calls.add('setLaneFxParam');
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
    calls.add('setLaneFxEnabled');
    return EngineResult.ok;
  }

  @override
  EngineResult setLaneFxChainEnabled({
    required int channel,
    required int lane,
    required bool enabled,
  }) {
    laneFxChainEnabled[(channel, lane)] = enabled;
    calls.add('setLaneFxChainEnabled');
    return EngineResult.ok;
  }

  /// Per-(channel, lane) source passed to [setLaneSource].
  final Map<(int, int), LaneSource> laneSources = {};

  @override
  EngineResult setLaneSource({
    required int channel,
    required int lane,
    required LaneSource source,
  }) {
    laneSources[(channel, lane)] = source;
    calls.add('setLaneSource');
    return EngineResult.ok;
  }

  /// What [heardAttach] returns; anything but ok attaches nothing.
  EngineResult heardAttachResult = EngineResult.ok;

  @override
  EngineResult heardAttach({required int channel, required int lane}) {
    calls.add('heardAttach');
    if (!heardAttachResult.isOk) return heardAttachResult;
    heardLanes.add((channel, lane));
    return EngineResult.ok;
  }

  // ---- Track-stage + Master insert chains (FX v3 part 1b), recorded so
  // repository tests can assert the four-stage pushes. ----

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
    calls.add('setTrackFx');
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
    calls.add('setTrackFxCount');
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
    calls.add('setTrackFxParam');
    return EngineResult.ok;
  }

  @override
  EngineResult setTrackFxEnabled({
    required int channel,
    required int index,
    required bool enabled,
  }) {
    trackFxEnabled[(channel, index)] = enabled;
    calls.add('setTrackFxEnabled');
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
    calls.add('setTrackFxChainEnabled');
    return EngineResult.ok;
  }

  @override
  OutputFxSnapshot outputFxSnapshot({required int bus}) =>
      const OutputFxSnapshot();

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
    calls.add('setOutputFx');
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputFxCount({required int bus, required int count}) {
    // D-ENSEED entering-slot seed — see [setLaneFxCount].
    for (var s = outputFxCount[bus] ?? 0; s < count; s++) {
      outputFxEnabled[(bus, s)] = true;
    }
    outputFxCount[bus] = count;
    calls.add('setOutputFxCount');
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
    calls.add('setOutputFxParam');
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputFxEnabled({
    required int bus,
    required int index,
    required bool enabled,
  }) {
    outputFxEnabled[(bus, index)] = enabled;
    calls.add('setOutputFxEnabled');
    return EngineResult.ok;
  }

  @override
  EngineResult setOutputFxChainEnabled({
    required int bus,
    required bool enabled,
  }) {
    outputFxChainEnabled[bus] = enabled;
    calls.add('setOutputFxChainEnabled');
    return EngineResult.ok;
  }

  /// Chain entry types passed to [setAllTracksFx], by index.
  final Map<int, TrackEffectType> allTracksFx = {};

  /// The active chain length passed to [setAllTracksFxCount].
  int allTracksFxCount = 0;

  /// Params passed to [setAllTracksFxParam], by (index, param).
  final Map<(int, int), double> allTracksFxParam = {};

  /// Per-entry flags passed to [setAllTracksFxEnabled].
  final Map<int, bool> allTracksFxEnabled = {};

  /// The flag passed to [setAllTracksFxChainEnabled].
  bool? allTracksFxChainEnabled;

  @override
  EngineResult setAllTracksFx({
    required int index,
    required TrackEffectType type,
  }) {
    // D-ENSEED re-seed on type change — see [setLaneFx].
    if (allTracksFx[index] != type) allTracksFxEnabled[index] = true;
    allTracksFx[index] = type;
    calls.add('setAllTracksFx');
    return EngineResult.ok;
  }

  @override
  EngineResult setAllTracksFxCount({required int count}) {
    for (var s = allTracksFxCount; s < count; s++) {
      allTracksFxEnabled[s] = true;
    }
    allTracksFxCount = count;
    calls.add('setAllTracksFxCount');
    return EngineResult.ok;
  }

  @override
  EngineResult setAllTracksFxParam({
    required int index,
    required int param,
    required double value,
  }) {
    allTracksFxParam[(index, param)] = value;
    calls.add('setAllTracksFxParam');
    return EngineResult.ok;
  }

  @override
  EngineResult setAllTracksFxEnabled({
    required int index,
    required bool enabled,
  }) {
    allTracksFxEnabled[index] = enabled;
    calls.add('setAllTracksFxEnabled');
    return EngineResult.ok;
  }

  @override
  EngineResult setAllTracksFxChainEnabled({required bool enabled}) {
    allTracksFxChainEnabled = enabled;
    calls.add('setAllTracksFxChainEnabled');
    return EngineResult.ok;
  }

  /// Per-(channel, lane, index) channel handling passed to
  /// [setLaneFxChannels].
  final Map<(int, int, int), FxChannels> laneFxChannels = {};

  /// Per-(input, index) channel handling passed to
  /// [setMonitorInputFxChannels].
  final Map<(int, int), FxChannels> monitorFxChannels = {};

  @override
  EngineResult setLaneFxChannels({
    required int channel,
    required int lane,
    required int index,
    required FxChannels channels,
  }) {
    laneFxChannels[(channel, lane, index)] = channels;
    return EngineResult.ok;
  }

  @override
  EngineResult setMonitorInputFxChannels({
    required int input,
    required int index,
    required FxChannels channels,
  }) {
    monitorFxChannels[(input, index)] = channels;
    return EngineResult.ok;
  }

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
    tunerMuteMask = inputMask;
    calls.add('setTunerMute');
    return EngineResult.ok;
  }

  @override
  EngineResult setTunerInput({required int input}) {
    tunerInput = input;
    calls.add('setTunerInput');
    return EngineResult.ok;
  }

  @override
  EngineResult setMonitorInputEnabled({
    required int input,
    required bool enabled,
  }) {
    monitorInputEnabled[input] = enabled;
    calls.add('setMonitorInputEnabled');
    return EngineResult.ok;
  }

  /// Per-input monitor output mask passed to [setMonitorInputOutput].
  final Map<int, int> monitorOutput = {};

  @override
  EngineResult setMonitorInputOutput({required int input, required int mask}) {
    monitorOutput[input] = mask;
    calls.add('setMonitorInputOutput');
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
    calls.add('setMonitorInputVolume');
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
    calls.add('setMonitorInputMute');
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
    calls.add('setMonitorInputFx');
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
    calls.add('setMonitorInputFxCount');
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
    calls.add('setMonitorInputFxParam');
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
    calls.add('setMonitorInputFxEnabled');
    return EngineResult.ok;
  }

  @override
  EngineResult setMonitorInputFxChainEnabled({
    required int input,
    required bool enabled,
  }) {
    monitorFxChainEnabled[input] = enabled;
    calls.add('setMonitorInputFxChainEnabled');
    return EngineResult.ok;
  }

  /// Overridable fingerprints so a test can drive the divergence-detection path
  /// without a real engine; default to the empty-chain basis.
  int laneFingerprint = FxFingerprint.offset;
  int monitorFingerprint = FxFingerprint.offset;

  @override
  int laneFxFingerprint({required int channel, required int lane}) =>
      laneFingerprint;

  @override
  int monitorFxFingerprint({required int input}) => monitorFingerprint;

  /// Per-lane cache states this fake reports, keyed by `(channel, lane)`;
  /// anything unseeded reads as [LaneCacheState.live].
  final Map<(int, int), LaneCacheState> seededLaneCacheStates = {};

  /// How many batched [laneCacheStates] sweeps ran, in call order — how a
  /// test proves the telemetry gate actually stops the engine read rather
  /// than just hiding the result, and that a poll runs exactly one sweep.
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
    calls.add('setOutputEnabled');
    return EngineResult.ok;
  }

  @override
  Float32List exportTrack(int channel) {
    calls.add('exportTrack');
    return Float32List(0);
  }

  @override
  Float32List exportTrackLane(int channel, int lane) {
    calls.add('exportTrackLane');
    return Float32List(0);
  }

  /// Lane-0 live PCM passed to [writeLayer], keyed by channel — kept for the
  /// single-lane assertions existing tests make.
  final Map<int, Float32List> importedTracks = {};

  /// Live-buffer (ordinal 0) PCM passed to [writeLayer], keyed by
  /// `(channel, lane)`. Sufficient for the single-layer restore assertions.
  final Map<(int, int), Float32List> importedLanes = {};

  /// Every layer PCM passed to [writeLayer], keyed by
  /// `(channel, lane, ordinal)`.
  final Map<(int, int, int), Float32List> importedLayers = {};

  /// The history passed to [finalizeHistory], keyed by channel.
  final Map<int, TrackHistory> finalizedHistory = {};

  /// The image lengths passed to [finalizeHistory], keyed by channel.
  final Map<int, List<int>> finalizedLengths = {};

  /// Result returned by [beginLayer] once any [importFailCountdown] is spent.
  EngineResult importResult = EngineResult.ok;

  /// If `> 0`, the first import (lane 0, ordinal 0) returns
  /// [EngineResult.invalid] this many times (decrementing) before honoring
  /// [importResult] — exercises the posted-clear ack retry in `applySession`.
  int importFailCountdown = 0;

  @override
  EngineResult importTrack(int channel, Float32List pcm) =>
      importTrackLane(channel, 0, pcm);

  /// Spans [importSpan] gave, by channel (#1179 Part 4b); the commit puts
  /// them on the tracks' snapshots.
  final Map<int, int> importedSpans = {};

  @override
  EngineResult importSpan(int channel, int spanFrames) {
    calls.add('importSpan');
    importedSpans[channel] = spanFrames;
    return EngineResult.ok;
  }

  /// Anchors [importAnchor] gave, by channel (#854); the commit puts them on
  /// the tracks' snapshots.
  final Map<int, int> importedAnchors = {};

  @override
  EngineResult importAnchor(int channel, int anchorLap) {
    calls.add('importAnchor');
    importedAnchors[channel] = anchorLap;
    return EngineResult.ok;
  }

  @override
  EngineResult importTrackLane(int channel, int lane, Float32List pcm) {
    final begun = beginLayer(channel, lane, 0, frames: pcm.length);
    return begun.isOk ? writeLayer(channel, lane, 0, pcm) : begun;
  }

  @override
  int trackAudioRev(int channel) => 0;

  @override
  Float32List exportLayer(int channel, int lane, int ordinal) {
    calls.add('exportLayer');
    return Float32List(0);
  }

  @override
  Float32List exportLayerHeard(int channel, int lane, int ordinal) {
    calls.add('exportLayerHeard');
    return Float32List(0);
  }

  @override
  Float32List exportTrackLaneHeard(int channel, int lane) {
    calls.add('exportTrackLaneHeard');
    return Float32List(0);
  }

  /// Every heard image passed to [writeLayer], keyed by
  /// `(channel, lane, ordinal)`.
  final Map<(int, int, int), Float32List> importedHeard = {};

  /// If `> 0`, [beginLayer] of a heard image returns [EngineResult.notReady]
  /// this many times (decrementing), as while a heard attach is in flight.
  int importHeardNotReadyCountdown = 0;

  final Map<(int, int, int, bool), List<double>> _imported = {};

  /// How long each image of [importedLayers] is in its loop.
  final Map<(int, int, int), int> _importedLengths = {};

  /// What every [beginLayer] was told of the recording it takes.
  final List<({int frames, RecordedRate? recordedAt})> begunLayers = [];

  /// What every [importBytes] was asked about.
  final List<({int frames, RecordedRate? recordedAt})> measuredLayers = [];

  @override
  EngineResult beginLayer(
    int channel,
    int lane,
    int ordinal, {
    required int frames,
    RecordedRate? recordedAt,
    bool heard = false,
  }) {
    calls.add(heard ? 'beginLayerHeard' : 'beginLayer');
    begunLayers.add((frames: frames, recordedAt: recordedAt));
    if (heard && importHeardNotReadyCountdown > 0) {
      importHeardNotReadyCountdown--;
      return EngineResult.notReady;
    }
    // Only the very first import (lane 0, ordinal 0) races the clear ack.
    if (!heard && lane == 0 && ordinal == 0 && importFailCountdown > 0) {
      importFailCountdown--;
      return EngineResult.invalid;
    }
    if (importResult.isOk) {
      _imported[(channel, lane, ordinal, heard)] = [];
      if (!heard) {
        _importedLengths[(channel, lane, ordinal)] =
            recordedAt?.length ?? frames;
      }
    }
    return importResult;
  }

  @override
  EngineResult writeLayer(
    int channel,
    int lane,
    int ordinal,
    Float32List pcm, {
    bool heard = false,
  }) {
    final image = Float32List.fromList(
      _imported[(channel, lane, ordinal, heard)]!..addAll(pcm),
    );
    if (heard) {
      importedHeard[(channel, lane, ordinal)] = image;
      return EngineResult.ok;
    }
    importedLayers[(channel, lane, ordinal)] = image;
    if (ordinal == 0) {
      importedLanes[(channel, lane)] = image;
      if (lane == 0) importedTracks[channel] = image;
    }
    return EngineResult.ok;
  }

  /// What [sessionRoom] answers.
  int? room;

  /// What it answers for the loops alone, when that is not [room].
  int? loopRoom;

  @override
  int? sessionRoom({bool loops = false}) => loops ? loopRoom ?? room : room;

  /// Four bytes a sample, without the engine's rounding.
  @override
  int importBytes(int frames, {RecordedRate? recordedAt, bool heard = false}) {
    measuredLayers.add((frames: frames, recordedAt: recordedAt));
    return frames * (heard ? 8 : 4);
  }

  /// If `> 0`, [releaseLoops] returns [EngineResult.notReady] this many times
  /// (decrementing), as while the audio thread still reads a cleared loop.
  int releaseNotReadyCountdown = 0;

  @override
  EngineResult releaseLoops() {
    calls.add('releaseLoops');
    if (releaseNotReadyCountdown > 0) {
      releaseNotReadyCountdown--;
      return EngineResult.notReady;
    }
    return EngineResult.ok;
  }

  @override
  List<int> exportImageKeys(int channel) => const [];

  @override
  TrackHistory exportHistory(int channel) {
    calls.add('exportHistory');
    return TrackHistory.none;
  }

  @override
  EngineResult finalizeHistory(
    int channel,
    TrackHistory history, {
    required List<int> imageLengths,
  }) {
    calls.add('finalizeHistory');
    finalizedHistory[channel] = history;
    finalizedLengths[channel] = imageLengths;
    return EngineResult.ok;
  }

  /// Base frames passed to the last [commitSession].
  int? committedBaseFrames;

  /// Grid beats passed to the last [commitSession].
  int? committedLoopBeats;

  @override
  EngineResult commitSession(int baseFrames, {required int loopBeats}) {
    calls.add('commitSession');
    committedBaseFrames = baseFrames;
    committedLoopBeats = loopBeats;
    final tracks = [..._nextSnapshot.tracks];
    for (final entry in importedTracks.entries) {
      final finalized = finalizedHistory[entry.key];
      if (finalized == null) return EngineResult.invalid;
      tracks[entry.key] = TrackSnapshot(
        state: TrackState.stopped,
        fade: installedFades[entry.key] ?? const FadeImage(),
        reversed: installedReverses[entry.key] ?? false,
        transpose: (stored: installedTransposes[entry.key] ?? 0, effective: 0),
        volume: 1,
        muted: false,
        // The live image's length: a length edit's images differ (#1168).
        lengthFrames:
            _importedLengths[(entry.key, 0, finalized.undoCount)] ??
            entry.value.length,
        undoDepth: finalized.undoCount,
        redoDepth: finalized.redoCount,
        rms: 0,
        peak: 0,
        spanFrames: importedSpans[entry.key] ?? 0,
        anchorLap: importedAnchors[entry.key] ?? 0,
      );
    }
    _nextSnapshot = _nextSnapshot.copyWith(
      tracks: tracks,
      masterLengthFrames: baseFrames,
    );
    return EngineResult.ok;
  }

  @override
  EngineResult stopRecordControl({required int channel}) {
    calls.add('stopRecordControl');
    return EngineResult.ok;
  }

  @override
  EngineResult stopRecordPark({required int channel, int following = 0}) {
    calls.add('stopRecordPark');
    return EngineResult.ok;
  }

  @override
  EngineResult cancelCountIn() {
    calls.add('cancelCountIn');
    return EngineResult.ok;
  }

  /// Result returned by [perfArm] / [perfDisarm].
  EngineResult perfArmResult = EngineResult.ok;
  EngineResult perfDisarmResult = EngineResult.ok;

  /// The `captureDir` passed to the most recent [perfArm] call.
  String? lastPerfCaptureDir;

  /// The target of the most recent perfArm.
  PerfTarget? lastPerfTarget;

  @override
  void perfNoteLoop(int channel, int rev) {}

  @override
  EngineResult perfArm(PerfTarget target) {
    final captureDir = target.captureDir;
    lastPerfTarget = target;
    calls.add('perfArm');
    lastPerfCaptureDir = captureDir;
    return perfArmResult;
  }

  @override
  EngineResult perfDisarm() {
    calls.add('perfDisarm');
    return perfDisarmResult;
  }

  @override
  EngineResult renderBegin(String captureDir) {
    calls.add('renderBegin');
    return EngineResult.ok;
  }

  @override
  PerformanceRenderProgress renderPoll() => PerformanceRenderProgress.empty;

  @override
  List<PerformanceRenderTrackStatus> renderTrackStatuses() => const [];

  @override
  EngineResult renderCancel() {
    calls.add('renderCancel');
    return EngineResult.ok;
  }

  // ---- shared render recipe (#1202): scripted by the tests ----

  /// Answer of [measureRender].
  RenderMeasurement measureRenderAnswer = (
    result: EngineResult.ok,
    plan: const RenderPlan(
      frames: 48,
      method: RenderMethod.commonCycle,
      beatsMilli: 0,
      tempoSet: false,
    ),
  );

  /// Answer of [beginRender].
  RenderAdmission beginRenderAnswer = (result: EngineResult.ok, job: 1);

  /// Statuses [pollRender] returns in order; the last one repeats. An empty
  /// list (or `null` in it) reads as an unknown job.
  List<RenderJobStatus?> renderStatuses = const [
    RenderJobStatus(state: RenderJobState.done, permille: 1000),
  ];

  /// Samples [copyRender] returns.
  Float32List? renderSamples;

  /// Requests passed to [measureRender] and [beginRender], in order.
  final List<RenderRequest> renderRequests = [];

  /// Jobs passed to [cancelRender], in order.
  final List<int> cancelledRenders = [];

  int _renderPolls = 0;

  @override
  RenderMeasurement measureRender(RenderRequest request) {
    renderRequests.add(request);
    return measureRenderAnswer;
  }

  @override
  RenderAdmission beginRender(RenderRequest request) {
    renderRequests.add(request);
    _renderPolls = 0;
    return beginRenderAnswer;
  }

  @override
  RenderJobStatus? pollRender(int job) {
    if (renderStatuses.isEmpty) return null;
    final i = _renderPolls < renderStatuses.length
        ? _renderPolls
        : renderStatuses.length - 1;
    _renderPolls++;
    return renderStatuses[i];
  }

  @override
  Float32List? copyRender(int job, {required int maxFrames}) => renderSamples;

  @override
  EngineResult cancelRender(int job) {
    cancelledRenders.add(job);
    return EngineResult.ok;
  }

  // ---- Bounce (#1202): scripted by the tests ----

  /// Admission of [bounce] and [recoverBounce].
  EngineResult bounceAdmission = EngineResult.ok;

  /// Receipt of [bounce] and [recoverBounce].
  EngineResult bounceResult = EngineResult.ok;

  /// Bounces sent, in order.
  final List<BounceRequest> bounces = [];

  /// Bounce Undos and Redos sent, in order.
  final List<BounceRecovery> bounceRecoveries = [];

  /// What [bounceGroup] answers, by track and direction.
  final Map<(int, {bool redo}), BounceGroup> bounceGroups = {};

  RequestAdmission _admitBounce(String kind) {
    calls.add(kind);
    if (!bounceAdmission.isOk) return (result: bounceAdmission, request: 0);
    final request = ++_fadeRequest;
    _fadeResults[request] = bounceResult;
    if (withholdReceipts) withheldRequests.add(request);
    return (result: EngineResult.ok, request: request);
  }

  @override
  RequestAdmission bounce(BounceRequest request) {
    bounces.add(request);
    return _admitBounce('bounce');
  }

  /// Imports sent, in order.
  final List<ImportRequest> imports = [];

  @override
  RequestAdmission importAudio(ImportRequest request) {
    imports.add(request);
    return _admitBounce('import');
  }

  @override
  RequestAdmission recoverBounce(BounceRecovery request) {
    bounceRecoveries.add(request);
    return _admitBounce(request.redo ? 'redoBounce' : 'undoBounce');
  }

  @override
  BounceGroup? bounceGroup({required int channel, required bool redo}) =>
      bounceGroups[(channel, redo: redo)];

  /// Tracks named by [withdrawBounce], in order.
  final List<int> withdrawals = [];

  /// Ends every withheld Bounce unapplied; [answerWithheld] delivers it.
  @override
  EngineResult withdrawBounce({required int channel}) {
    withdrawals.add(channel);
    if (withheldRequests.isEmpty) return EngineResult.invalid;
    for (final request in withheldRequests) {
      _fadeResults[request] = EngineResult.tracksChanged;
    }
    return EngineResult.ok;
  }

  @override
  void dispose() => calls.add('dispose');

  /// Waveform returned by [readVisual] (mutate in tests).
  Float32List visual = Float32List(0);

  @override
  Float32List readVisual() {
    calls.add('readVisual');
    return visual;
  }

  @override
  Float32List readTrackVisual(int channel) {
    calls.add('readTrackVisual');
    return visual;
  }

  /// What [readLoopNotes] returns.
  Float32List? loopNotes = Float32List(0);

  @override
  Float32List? readLoopNotes(int channel) {
    calls.add('readLoopNotes');
    return loopNotes;
  }

  /// Descriptors returned by [scanResults] once a scan has begun.
  List<PluginDescriptor> pluginScanResults = const [];

  /// Optional override for [scanPoll]; defaults to a finished scan that found
  /// every entry in [pluginScanResults].
  PluginScanProgress? scanProgressOverride;

  /// Result returned by [scanBegin] (set to a non-ok value to exercise the
  /// catalog's begin-failure path).
  EngineResult scanBeginResult = EngineResult.ok;

  bool _scanning = false;

  @override
  EngineResult scanBegin({bool rescan = false}) {
    calls.add('scanBegin');
    if (!scanBeginResult.isOk) return scanBeginResult;
    _scanning = true;
    return scanBeginResult;
  }

  @override
  PluginScanProgress scanPoll() =>
      scanProgressOverride ??
      PluginScanProgress(
        done: true,
        found: pluginScanResults.length,
        scanned: pluginScanResults.length,
        total: pluginScanResults.length,
      );

  @override
  List<PluginDescriptor> scanResults() =>
      _scanning ? pluginScanResults : const [];

  @override
  EngineResult scanCancel() {
    _scanning = false;
    calls.add('scanCancel');
    return EngineResult.ok;
  }

  /// Handle returned by [setLanePlugin] / [setMonitorPlugin]; set to `null` to
  /// simulate a load failure.
  PluginSlotHandle? nextSlotHandle = MockPluginSlotHandle('fake-plugin');

  /// Atomic structural recipes and callback-applied identities.
  final Map<(FxOwner, int, int), FxRecipe> recipes = {};
  final Map<(FxOwner, int, int), int> recipeRevisions = {};
  final Map<(FxOwner, int, int), int> pendingRecipeRevisions = {};
  EngineResult nextRecipeResult = EngineResult.ok;
  bool publishRecipes = true;

  @override
  EngineResult setFxRecipe({
    required FxOwner owner,
    required FxRecipe recipe,
    required int revision,
    int channel = 0,
    int lane = 0,
  }) {
    calls.add('setFxRecipe');
    if (!recipe.isValid || revision == 0) return EngineResult.invalid;
    final result = nextRecipeResult;
    if (!result.isOk) return result;
    final key = (owner, channel, lane);
    if (pendingRecipeRevisions.containsKey(key)) return EngineResult.notReady;
    recipes[key] = recipe;
    pendingRecipeRevisions[key] = revision;
    if (publishRecipes) publishRecipe(key);
    return result;
  }

  void publishRecipe((FxOwner, int, int) key) {
    final revision = pendingRecipeRevisions.remove(key);
    if (revision != null) recipeRevisions[key] = revision;
  }

  @override
  int fxRecipeRevision({
    required FxOwner owner,
    int channel = 0,
    int lane = 0,
  }) => recipeRevisions[(owner, channel, lane)] ?? 0;

  @override
  PluginSlotHandle? preparePlugin({required String pluginId}) {
    calls.add('preparePlugin');
    return nextSlotHandle;
  }

  @override
  EngineResult discardPreparedPlugin(PluginSlotHandle slot) {
    calls.add('discardPreparedPlugin');
    return EngineResult.ok;
  }

  @override
  EngineResult preparePluginParam(
    PluginSlotHandle slot,
    int paramId,
    double value,
  ) {
    calls.add('preparePluginParam');
    preparedPluginParams.add((slot: slot, paramId: paramId, value: value));
    return EngineResult.ok;
  }

  /// Values applied to detached hosts before their complete recipe is admitted.
  final List<({PluginSlotHandle slot, int paramId, double value})>
  preparedPluginParams = [];

  /// Plugin ids passed to [setLanePlugin], keyed by `(channel, lane, index)`.
  final Map<(int, int, int), String> lanePlugins = {};

  /// Plugin ids passed to [setMonitorPlugin], keyed by `(input, index)`.
  final Map<(int, int), String> monitorPlugins = {};

  /// Param surface returned by [pluginParamInfos] (the loaded plugin's knobs).
  List<PluginParamInfo> nextParamInfos = const [];

  /// Live values [pluginParamGet] returns, keyed by param id — lets a test
  /// simulate an editor moving a param (the D-SYNC inbound read-back).
  final Map<int, double> nextParamValues = {};

  /// Display strings [pluginParamValueText] returns, keyed by
  /// `(paramId, value)` — lets a test seed discrete step labels / continuous
  /// readouts. An absent key returns null (no text), as the real ABI does.
  final Map<(int, double), String> paramValueTexts = {};

  /// Every `(slot, paramId, value)` triple passed to [pluginParamSet], in call
  /// order — so a test can assert the RT-queued sets and their ordering.
  final List<({PluginSlotHandle slot, int paramId, double value})>
  pluginParamSets = [];

  @override
  PluginSlotHandle? setLanePlugin({
    required int channel,
    required int lane,
    required int index,
    required String pluginId,
  }) {
    calls.add('setLanePlugin');
    lanePlugins[(channel, lane, index)] = pluginId;
    return nextSlotHandle;
  }

  @override
  PluginSlotHandle? setMonitorPlugin({
    required int input,
    required int index,
    required String pluginId,
  }) {
    calls.add('setMonitorPlugin');
    monitorPlugins[(input, index)] = pluginId;
    return nextSlotHandle;
  }

  @override
  EngineResult clearLanePlugin({
    required int channel,
    required int lane,
    required int index,
  }) {
    calls.add('clearLanePlugin');
    return EngineResult.ok;
  }

  @override
  EngineResult clearMonitorPlugin({required int input, required int index}) {
    calls.add('clearMonitorPlugin');
    return EngineResult.ok;
  }

  @override
  List<PluginParamInfo> pluginParamInfos(PluginSlotHandle slot) {
    calls.add('pluginParamInfos');
    return nextParamInfos;
  }

  @override
  double pluginParamGet(PluginSlotHandle slot, int paramId) {
    calls.add('pluginParamGet');
    return nextParamValues[paramId] ?? 0;
  }

  @override
  String? pluginParamValueText(
    PluginSlotHandle slot,
    int paramId,
    double value,
  ) {
    calls.add('pluginParamValueText');
    return paramValueTexts[(paramId, value)];
  }

  @override
  EngineResult pluginParamSet(
    PluginSlotHandle slot,
    int paramId,
    double value,
  ) {
    calls.add('pluginParamSet');
    pluginParamSets.add((slot: slot, paramId: paramId, value: value));
    return EngineResult.ok;
  }

  /// Slots whose (fake) native editor is currently open.
  final Set<PluginSlotHandle> openEditors = {};

  @override
  EngineResult pluginEditorOpen(PluginSlotHandle slot) {
    calls.add('pluginEditorOpen');
    openEditors.add(slot);
    return EngineResult.ok;
  }

  @override
  EngineResult pluginEditorClose(PluginSlotHandle slot) {
    calls.add('pluginEditorClose');
    openEditors.remove(slot);
    return EngineResult.ok;
  }

  @override
  bool pluginEditorIsOpen(PluginSlotHandle slot) => openEditors.contains(slot);

  /// Fake opaque state returned by [pluginStateGet] (configure per test); the
  /// last blob passed to [pluginStateSet] is recorded for assertions.
  Uint8List nextState = Uint8List(0);
  final List<Uint8List> stateSets = [];

  @override
  Uint8List pluginStateGet(PluginSlotHandle slot) {
    calls.add('pluginStateGet');
    return nextState;
  }

  @override
  EngineResult pluginStateSet(PluginSlotHandle slot, Uint8List state) {
    calls.add('pluginStateSet');
    stateSets.add(state);
    return EngineResult.ok;
  }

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

  @override
  VolumeSpace? volumeSpace(String path) => freeBytes == null
      ? null
      : VolumeSpace(totalBytes: totalBytes, freeBytes: freeBytes!);

  /// What [volumeSpace] reports as free; `null` models a platform that
  /// cannot answer.
  int? freeBytes = 1 << 40;

  /// What [volumeSpace] reports as the volume's size.
  int totalBytes = 2 << 40;
}

class _LengthSnapshot extends EngineSnapshot {
  new(
    EngineSnapshot source,
    Map<int, int> lengths,
    LooperMode? mode,
    FakeAudioEngine engine,
  ) : super(
        clockSync: engine.simulatedClock,
        mixRevision: engine.mixRevision,
        inputPeaks: source.inputPeaks,
        monitorPeaks: source.monitorPeaks,
        outputPeaks: source.outputPeaks,
        outputBusCount: source.outputBusCount,
        outputLevels: source.outputLevels,
        outputMuted: source.outputMuted,
        outputMono: source.outputMono,
        outputBalances: source.outputBalances,
        outputFaultCounts: source.outputFaultCounts,
        tailResetRev: source.tailResetRev,
        perfFollowOutput: source.perfFollowOutput,
        perfCaptureBus: source.perfCaptureBus,
        perfOutputLevel: source.perfOutputLevel,
        perfOutputMuted: source.perfOutputMuted,
        perfCaptureMask: source.perfCaptureMask,
        perfOutputEnabledMask: source.perfOutputEnabledMask,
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
        isPerfArmed: source.isPerfArmed,
        perfFrames: source.perfFrames,
        perfOverruns: source.perfOverruns,
        perfZeroFilledFrames: source.perfZeroFilledFrames,
        perfStopped: source.perfStopped,
        perfStopReason: source.perfStopReason,
        perfOvers: source.perfOvers,
        perfCaptureStreams: source.perfCaptureStreams,
        perfCaptureFrameBytes: source.perfCaptureFrameBytes,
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
        recordStartRevision: source.recordStartRevision,
        recordStartResult: source.recordStartResult,
        clickMask: source.clickMask,
        clickVolume: source.clickVolume,
        countInBars: source.countInBars,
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
        songQueueRecord: source.songQueueRecord,
        followTempo: source.followTempo,
        tempoFollow: source.tempoFollow,
        pitchMode: source.pitchMode,
        loopQuantize: source.loopQuantize,
        loopQuantizeBypass: source.loopQuantizeBypass,
        quantize: engine.lastQuantize ?? source.quantize,
        recordTimingRevision: engine.recordTimingRevision,
        recordTimingResult: engine.recordTimingResult,
        autoRecord: source.autoRecord,
        overdubFeedback: source.overdubFeedback,
        tracks: [
          for (var channel = 0; channel < source.tracks.length; channel++)
            _LengthTrack(
              source.tracks[channel],
              lengths[channel],
              engine,
              channel,
            ),
        ],
      );
}

class _LengthTrack extends TrackSnapshot {
  new(TrackSnapshot source, int? bars, FakeAudioEngine engine, int channel)
    : super(
        imageRevision: engine.imageRevisions[channel] ?? source.imageRevision,
        solo: engine.trackSolo[channel] ?? source.solo,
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
        volume: engine.trackLevels[channel] ?? source.volume,
        muted: source.muted,
        lengthFrames: source.lengthFrames,
        undoDepth: source.undoDepth,
        rms: source.rms,
        peak: source.peak,
        clearRestore: source.clearRestore,
        redoDepth: source.redoDepth,
        historySeq: source.historySeq,
        multiple: source.multiple,
        syncDivisor: source.syncDivisor,
        lengthHistoryRefusals: source.lengthHistoryRefusals,
        takeSnaps: source.takeSnaps,
        takeSnapUndos: source.takeSnapUndos,
        inputMask: source.inputMask,
        outputMask: source.outputMask,
        layerInFlight: source.layerInFlight,
        // A take whose image has not had its first block yet (#1515).
        pending: source.pending || engine.pendingImages.containsKey(channel),
        pendingLaunch: source.pendingLaunch,
        countInCancelGrace: source.countInCancelGrace,
        lengthPresetBars: bars ?? source.lengthPresetBars,
        oneShot: engine.trackOneShot[channel] ?? source.oneShot,
        settledTakeId: source.settledTakeId,
        positionFrames: source.positionFrames,
        captureFrames: source.captureFrames,
        captureTargetFrames: source.captureTargetFrames,
        captureVizPoints: source.captureVizPoints,
        wait: source.wait,
        waitProgress: source.waitProgress,
        waitFrames: source.waitFrames,
        pendingTrigger: source.pendingTrigger,
        quantizeOverride: engine.lastQuantize == null
            ? source.quantizeOverride
            : engine.trackQuantize[channel],
        quantizeDivOverride: engine.lastQuantize == null
            ? source.quantizeDivOverride
            : engine.trackQuantizeDiv[channel],
        overdubFeedbackOverride: source.overdubFeedbackOverride,
        lanes: [
          for (var lane = 0; lane < _laneCount(source, engine, channel); lane++)
            _MixLane(
              lane < source.lanes.length
                  ? source.lanes[lane]
                  : const LaneSnapshot.empty(),
              engine,
              (channel, lane),
            ),
        ],
      );
}

/// The source's lanes, and as many more as reach a lane holding a heard
/// image ([FakeAudioEngine.heardLanes]).
int _laneCount(TrackSnapshot source, FakeAudioEngine engine, int channel) {
  var count = source.lanes.length;
  for (final (t, l) in engine.heardLanes) {
    if (t == channel && l >= count) count = l + 1;
  }
  return count;
}

class _MixLane extends LaneSnapshot {
  new(LaneSnapshot source, FakeAudioEngine engine, (int, int) key)
    : super(
        inputChannel: source.inputChannel,
        outputMask: source.outputMask,
        volume: engine.laneVol[key] ?? source.volume,
        pan: engine.lanePan[key] ?? source.pan,
        muted: source.muted,
        lengthFrames: source.lengthFrames,
        rms: source.rms,
        peak: source.peak,
        recoverable: source.recoverable,
        heard: source.heard || engine.heardLanes.contains(key),
        source: engine.laneSources[key] ?? source.source,
      );
}
