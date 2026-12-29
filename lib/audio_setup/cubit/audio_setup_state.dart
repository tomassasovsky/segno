part of 'audio_setup_cubit.dart';

/// A categorized audio-setup failure surfaced in the audio-settings error
/// banner.
enum AudioSetupError {
  /// The engine failed to open or reopen the device.
  openDeviceFailed,
}

/// How the last requested config turned out.
///
/// The Audio face has no Status tab: a figure shown both beside the setting
/// that decides it and on a page of its own is a figure that can disagree with
/// itself. So the Device tab reports the config's own outcome instead.
///
/// **There is no in-flight member, because there is no in-flight state.**
/// `LooperRepository.startEngine` is a synchronous FFI call — the device is
/// open, or it has failed, by the time it returns, and a slow driver blocks the
/// isolate rather than yielding a frame to draw a banner in. A "reopening…"
/// state would be unreachable UI.
enum ConfigPhase {
  /// The rig is running what the rows say.
  settled,

  /// The device is not running what was asked for — it either refused the
  /// config outright, or opened and negotiated something else. The selection
  /// has already moved to what it IS running; this is what says the request
  /// did not survive.
  refused,
}

/// Whether an apply is waiting on "Apply audio settings?" (pen 28/04).
enum ApplyPhase {
  /// Nothing is waiting.
  idle,

  /// Music is playing, so the request waits for "Stop audio and apply" or
  /// Cancel.
  confirming,
}

/// The audio settings being edited on the Device page and not yet applied
/// (#1270 Part 4, pen 28/01). Editing calls nothing; Apply opens the device
/// once with all of it.
class AudioDraft extends Equatable {
  /// Creates an [AudioDraft].
  const new({
    required this.playbackDeviceId,
    required this.captureDeviceId,
    required this.sampleRate,
    required this.bufferFrames,
    required this.maxLoopMinutes,
  });

  /// What [state] runs, as a draft.
  new of(AudioSetupState state)
    : playbackDeviceId = state.playbackDeviceId,
      captureDeviceId = state.captureDeviceId,
      sampleRate = state.sampleRate,
      bufferFrames = state.bufferFrames,
      maxLoopMinutes = state.maxLoopMinutes;

  /// The interface's playback half (empty = system default).
  final String playbackDeviceId;

  /// The interface's capture half (empty = system default).
  final String captureDeviceId;

  /// The sample rate in Hz.
  final int sampleRate;

  /// The buffer in frames.
  final int bufferFrames;

  /// The maximum loop length in whole minutes (`0` = engine default).
  final int maxLoopMinutes;

  /// Returns a copy with the given fields replaced.
  AudioDraft copyWith({
    String? playbackDeviceId,
    String? captureDeviceId,
    int? sampleRate,
    int? bufferFrames,
    int? maxLoopMinutes,
  }) => AudioDraft(
    playbackDeviceId: playbackDeviceId ?? this.playbackDeviceId,
    captureDeviceId: captureDeviceId ?? this.captureDeviceId,
    sampleRate: sampleRate ?? this.sampleRate,
    bufferFrames: bufferFrames ?? this.bufferFrames,
    maxLoopMinutes: maxLoopMinutes ?? this.maxLoopMinutes,
  );

  @override
  List<Object?> get props => [
    playbackDeviceId,
    captureDeviceId,
    sampleRate,
    bufferFrames,
    maxLoopMinutes,
  ];
}

/// Where the cable test stands (#1270 Part 3b, pen 28/03).
enum MeasurePhase {
  /// No cable test is open.
  idle,

  /// The cable dialog is open, choosing the output and input.
  cable,

  /// The pulse is out and the engine listens for it.
  running,

  /// The pulse came back: the offset is set and saved, and the dialog
  /// closes.
  done,

  /// No pulse came back: the dialog stays open to retry. The offset is
  /// unchanged.
  noReturn,

  /// The measurement was cancelled by something other than the player (a
  /// take, a stop, the device leaving). The offset is unchanged.
  cancelled,
}

/// Where a measurement through the interface's own loopback stands (#1541):
/// the automatic one, of a device, rate and buffer with no record offset
/// saved, or the one Measure runs.
enum LoopbackMeasure {
  /// Nothing to tell: no measurement runs, or the last one was saved.
  idle,

  /// The burst is out on the loopback.
  measuring,

  /// The loopback measurement did not return (or could not run): nothing was
  /// saved, and the record offset is what it was (0 after the automatic
  /// one). The cable test is the way to align.
  failed,
}

/// Why the last request was refused before anything changed (#1270 Part 3a).
class ApplyRefusal extends Equatable {
  /// Refused because [busyKind] is in flight: the guard table's name of the
  /// operation a device change must not overlap (`capture` for a take).
  const new busy(String this.busyKind)
    : overBudgetRate = null,
      overBudgetBuffer = null,
      refusedDevice = null,
      settingsRefused = false;

  /// Refused because the effects would not fit at [overBudgetRate] (D19).
  const new overBudgetRate(int this.overBudgetRate)
    : busyKind = null,
      overBudgetBuffer = null,
      refusedDevice = null,
      settingsRefused = false;

  /// Refused because the effects would not fit in [overBudgetBuffer]-frame
  /// blocks at the same rate (D19; a buffer below 64 frames, #1529).
  const new overBudgetBuffer(int this.overBudgetBuffer)
    : busyKind = null,
      overBudgetRate = null,
      refusedDevice = null,
      settingsRefused = false;

  /// Refused by the interface: [refusedDevice] would not open, and the
  /// previous one runs again.
  const new deviceRefused(String this.refusedDevice)
    : busyKind = null,
      overBudgetRate = null,
      overBudgetBuffer = null,
      settingsRefused = false;

  /// Refused by the interface for a change that moved neither the device nor
  /// the rates (a loop cap): the previous settings run again.
  const new settingsRefused()
    : busyKind = null,
      overBudgetRate = null,
      overBudgetBuffer = null,
      refusedDevice = null,
      settingsRefused = true;

  /// The blocking operation's `GuardKind` name, for a busy refusal.
  final String? busyKind;

  /// The sample rate the effects would not fit at.
  final int? overBudgetRate;

  /// The buffer, in frames, the effects would not fit in.
  final int? overBudgetBuffer;

  /// The interface that would not open.
  final String? refusedDevice;

  /// Whether the interface refused settings that moved neither the device
  /// nor the rates.
  final bool settingsRefused;

  @override
  List<Object?> get props => [
    busyKind,
    overBudgetRate,
    overBudgetBuffer,
    refusedDevice,
    settingsRefused,
  ];
}

/// Whether the audio device is currently open.
enum AudioSetupStatus {
  /// The engine is stopped; the device is closed.
  stopped,

  /// The engine is running; the device is open.
  running,

  /// The engine failed to start.
  error,
}

/// The most recent pinned-device connectivity transition, used to drive a
/// transient connect/disconnect banner. Derived in the cubit by diffing
/// `EngineStatus.devicePresent`; not a separate stream.
enum DeviceConnectivity {
  /// No transition to report.
  none,

  /// The pinned device just went absent (1→0).
  lost,

  /// The pinned device just came back (0→1) with every loop retained.
  restored,

  /// The pinned device just came back and the loops were retained except
  /// the tracks a still-unapplied Clear/Undo/Redo/cancel had made uncertain
  /// (named by [AudioSetupState.engineStatus]'s `reopen.droppedChannels`).
  /// Low stakes — the rig plays on — so it is a transient toast.
  restoredPartial,

  /// The pinned device just came back at another sample rate (or loop cap)
  /// and every loop was cleared; the saved Session is the way back. The one
  /// standing notice of the return, with the Sessions action, until the user
  /// acts (#1140).
  restoredCleared,

  /// The console booted with its pinned interface absent and waits for it:
  /// audio starts on its own when it appears (`AudioRecoveryCubit`). The
  /// stage holds the same red strip as [lost], with the waiting sentence.
  waiting,
}

/// State for the audio setup feature: the user's requested device options plus
/// the live engine status projected from the repository.
class AudioSetupState extends Equatable {
  /// Creates an [AudioSetupState].
  const new({
    this.sampleRate = defaultSampleRate,
    this.bufferFrames = defaultBufferFrames,
    this.maxLoopMinutes = 0,
    this.status = AudioSetupStatus.stopped,
    this.engineStatus = const EngineStatus(),
    this.loopback = const LoopbackInfo.none(),
    this.devices = const [],
    this.playbackDeviceId = '',
    this.captureDeviceId = '',
    this.deviceConnectivity = DeviceConnectivity.none,
    this.connectivityDeviceName = '',
    this.sharedPortDevice = '',
    this.sharedPortDismissed = false,
    this.phase = ConfigPhase.settled,
    this.requestedRate = 0,
    this.requestedBuffer = 0,
    this.actualRate = 0,
    this.actualBuffer = 0,
    this.error,
    this.errorDetail,
    this.applyPhase = ApplyPhase.idle,
    this.refusal,
    this.hasContent = false,
    this.measurePhase = MeasurePhase.idle,
    this.measureOutput = 1,
    this.measureInput = 1,
    this.loopbackMeasure = LoopbackMeasure.idle,
    this.playbackRunning = false,
    this.draft,
  });

  /// Requested sample rate in Hz.
  final int sampleRate;

  /// Requested buffer (period) size in frames.
  final int bufferFrames;

  /// Maximum loop length per track, in whole minutes. `0` defers to the engine
  /// default. Applied on the next start (buffers are allocated at start).
  final int maxLoopMinutes;

  /// High-level lifecycle status.
  final AudioSetupStatus status;

  /// Live engine/device status from the repository.
  final EngineStatus engineStatus;

  /// The detected cable-free loopback path (if any), which capture is routed
  /// to when no capture device is pinned.
  final LoopbackInfo loopback;

  /// The host's enumerated audio devices (playback + capture) for the pickers.
  final List<AudioDevice> devices;

  /// Selected playback device id, or empty for the system default.
  final String playbackDeviceId;

  /// Selected capture device id, or empty for the system default.
  final String captureDeviceId;

  /// What the last requested config is doing — the Device tab's own banner.
  final ConfigPhase phase;

  /// The rate that was ASKED for, kept only while [phase] is not settled.
  ///
  /// The banner names it: "reopening at 96 kHz", and on a refusal "could not
  /// open at 96 kHz". The SELECTION does not hold it — that snaps to whatever
  /// the device gave, so the rows never report a setting the rig is not
  /// running.
  final int requestedRate;

  /// The buffer that was asked for, on the same terms as [requestedRate].
  final int requestedBuffer;

  /// The rate the device is actually clocked at, kept only while [phase] is
  /// not settled.
  ///
  /// Distinct from [sampleRate] because the selection can only ever hold a
  /// value the chooser offers: a device that negotiates a rate outside
  /// [sampleRates] leaves the selection where it was, and this is where
  /// the real figure lives so the banner can still name it.
  final int actualRate;

  /// The period the device is actually running, on the same terms as
  /// [actualRate]. This is the one that drifts in practice — a negotiated
  /// buffer is an ALSA quantum or a driver's granularity step, rarely one of
  /// [bufferSizes].
  final int actualBuffer;

  /// The most recent pinned-device connectivity transition (drives the banner).
  final DeviceConnectivity deviceConnectivity;

  /// Name of the device involved in the latest [deviceConnectivity] transition.
  final String connectivityDeviceName;

  /// The interface that is on the USB port it should not use, the one whose
  /// controller the touch screens share, by name (SEG-302). Empty when it is
  /// on the right one, when that cannot be told, and off the console.
  final String sharedPortDevice;

  /// Whether the player dismissed the message about [sharedPortDevice]. It
  /// stays dismissed until the interface is plugged in again.
  final bool sharedPortDismissed;

  /// The categorized error when [status] is [AudioSetupStatus.error].
  final AudioSetupError? error;

  /// Engine error detail (e.g. result name) for [error].
  final String? errorDetail;

  /// Whether an apply waits on "Apply audio settings?".
  final ApplyPhase applyPhase;

  /// Why the last request was refused, or `null`; cleared by the next
  /// request that applies.
  final ApplyRefusal? refusal;

  /// Whether any track holds recorded material. While it does, the sample
  /// rate and the maximum loop length are locked: either would clear the
  /// engine (D2, the owner's Q3 answer).
  final bool hasContent;

  /// Where the cable test stands.
  final MeasurePhase measurePhase;

  /// The output the cable test sends on, 1-based as the jack is labelled.
  final int measureOutput;

  /// The input the cable test listens on, 1-based.
  final int measureInput;

  /// Where the loopback measurement of the running device, rate and buffer
  /// stands.
  final LoopbackMeasure loopbackMeasure;

  /// Whether a track or the backing track plays, so the cable test says it
  /// will stop them (D4).
  final bool playbackRunning;

  /// The settings edited and not yet applied, or `null` when the page shows
  /// what runs.
  final AudioDraft? draft;

  /// Whether the interface can measure itself through its own loopback.
  bool get hasLoopback => engineStatus.excludedInputMask != 0;

  /// What the page shows: the draft, or what runs.
  AudioDraft get shown => draft ?? AudioDraft.of(this);

  /// Playback (output) devices from [devices].
  List<AudioDevice> get playbackDevices =>
      devices.where((d) => !d.isInput).toList();

  /// Capture (input) devices from [devices].
  List<AudioDevice> get captureDevices =>
      devices.where((d) => d.isInput).toList();

  /// Selectable sample rates.
  static const sampleRates = [44100, 48000, 96000];

  /// Selectable buffer sizes.
  static const bufferSizes = [32, 64, 128, 256, 512];

  /// The sample rate a console opens at before anything is saved.
  static const defaultSampleRate = 48000;

  /// The buffer a console opens at before anything is saved: 32 frames at
  /// [defaultSampleRate] is the same 0.67 ms period as 64 at 96 kHz, for
  /// about half the CPU (#1529).
  static const defaultBufferFrames = 32;

  /// Selectable max-loop-length options, in minutes. `0` is the engine default.
  static const maxLoopMinuteOptions = [0, 1, 2, 5, 10];

  /// Returns a copy with the given fields replaced.
  AudioSetupState copyWith({
    int? sampleRate,
    int? bufferFrames,
    int? maxLoopMinutes,
    AudioSetupStatus? status,
    EngineStatus? engineStatus,
    LoopbackInfo? loopback,
    List<AudioDevice>? devices,
    String? playbackDeviceId,
    String? captureDeviceId,
    DeviceConnectivity? deviceConnectivity,
    String? connectivityDeviceName,
    String? sharedPortDevice,
    bool? sharedPortDismissed,
    ConfigPhase? phase,
    int? requestedRate,
    int? requestedBuffer,
    int? actualRate,
    int? actualBuffer,
    AudioSetupError? error,
    String? errorDetail,
    bool clearError = false,
    ApplyPhase? applyPhase,
    ApplyRefusal? refusal,
    bool clearRefusal = false,
    bool? hasContent,
    MeasurePhase? measurePhase,
    int? measureOutput,
    int? measureInput,
    LoopbackMeasure? loopbackMeasure,
    bool? playbackRunning,
    AudioDraft? draft,
    bool clearDraft = false,
  }) {
    return AudioSetupState(
      sampleRate: sampleRate ?? this.sampleRate,
      bufferFrames: bufferFrames ?? this.bufferFrames,
      maxLoopMinutes: maxLoopMinutes ?? this.maxLoopMinutes,
      status: status ?? this.status,
      engineStatus: engineStatus ?? this.engineStatus,
      loopback: loopback ?? this.loopback,
      devices: devices ?? this.devices,
      playbackDeviceId: playbackDeviceId ?? this.playbackDeviceId,
      captureDeviceId: captureDeviceId ?? this.captureDeviceId,
      deviceConnectivity: deviceConnectivity ?? this.deviceConnectivity,
      connectivityDeviceName:
          connectivityDeviceName ?? this.connectivityDeviceName,
      sharedPortDevice: sharedPortDevice ?? this.sharedPortDevice,
      sharedPortDismissed: sharedPortDismissed ?? this.sharedPortDismissed,
      phase: phase ?? this.phase,
      requestedRate: requestedRate ?? this.requestedRate,
      requestedBuffer: requestedBuffer ?? this.requestedBuffer,
      actualRate: actualRate ?? this.actualRate,
      actualBuffer: actualBuffer ?? this.actualBuffer,
      // [clearError] resets the error on a successful (re)start, since nullable
      // fields cannot otherwise be cleared through `?? this`.
      error: clearError ? null : (error ?? this.error),
      errorDetail: clearError ? null : (errorDetail ?? this.errorDetail),
      applyPhase: applyPhase ?? this.applyPhase,
      refusal: clearRefusal ? null : (refusal ?? this.refusal),
      hasContent: hasContent ?? this.hasContent,
      measurePhase: measurePhase ?? this.measurePhase,
      measureOutput: measureOutput ?? this.measureOutput,
      measureInput: measureInput ?? this.measureInput,
      loopbackMeasure: loopbackMeasure ?? this.loopbackMeasure,
      playbackRunning: playbackRunning ?? this.playbackRunning,
      draft: clearDraft ? null : (draft ?? this.draft),
    );
  }

  @override
  List<Object?> get props => [
    sampleRate,
    bufferFrames,
    maxLoopMinutes,
    status,
    engineStatus,
    loopback,
    devices,
    playbackDeviceId,
    captureDeviceId,
    deviceConnectivity,
    connectivityDeviceName,
    sharedPortDevice,
    sharedPortDismissed,
    phase,
    requestedRate,
    requestedBuffer,
    actualRate,
    actualBuffer,
    error,
    errorDetail,
    applyPhase,
    refusal,
    hasContent,
    measurePhase,
    measureOutput,
    measureInput,
    loopbackMeasure,
    playbackRunning,
    draft,
  ];
}
