import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:brightness_client/brightness_client.dart';
import 'package:brightness_repository/brightness_repository.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:console_facts_client/console_facts_client.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:controller_repository/controller_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:midi_device_repository/testing.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:power_key_client/power_key_client.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:screen_link_client/screen_link_client.dart';
import 'package:segno/app/app.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/appliance/cubit/idle_dim_cubit.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/audio_setup/view/device_page.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/control/view/external_pedals/external_pedals_page.dart';
import 'package:segno/control/view/external_pedals/external_setup_flows.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/model/owned_setting.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/performance/cubit/recording_destination_cubit.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/settings.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:segno/update/usb/cubit/usb_update_cubit.dart';
import 'package:segno/visualizer/visualizer.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:touch_calibration_client/touch_calibration_client.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';
import 'package:update_repository/update_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';
import 'package:wifi_client/wifi_client.dart';
import 'package:wifi_repository/wifi_repository.dart';

import '../../companion/helpers/fake_companion_server.dart';
import '../../helpers/helpers.dart';
import '../../helpers/link_streams.dart';
import '../../helpers/open_power.dart';

const _unsupportedWifi = WifiRepository(client: UnsupportedWifiClient());
const _unsupportedBrightness = BrightnessRepository(
  client: UnsupportedBrightnessClient(),
);
const _unknownDisplays = DisplayOutputsRepository(
  client: UnknownDisplayOutputs(),
);
const TouchCalibrationRepository _unsupportedTouch = TouchCalibrationRepository(
  client: UnsupportedTouchCalibrationClient(),
);

/// A console whose voltage alarm is [_alarm].
class _VoltageFactsClient(final Stream<bool> _alarm)
    extends FakeConsoleFactsClient {
  this : super(latency: Duration.zero);

  @override
  Stream<bool> undervoltage() => _alarm;
}

/// The unsupported repositories and clients [App] used to construct when a
/// caller omitted them. Storage built here shares its guard table with that
/// [App] and is disposed with the test; an injected storage stays its caller's.
({
  GuardRegistry guards,
  StorageRepository storage,
  PedalRepository pedal,
  ConsoleFactsRepository consoleFacts,
  UpdateRepository updates,
})
_passedClients(
  PerformanceRepository performance, {
  StorageRepository? storage,
  PedalRepository? pedal,
  ConsoleFactsClient? consoleFacts,
  UpdateRepository? updates,
  Future<void> Function()? powerOff,
  void Function(void Function() callback)? own,
}) {
  final guards = GuardRegistry();
  final resolvedStorage =
      storage ??
      StorageRepository(
        client: const UnsupportedUsbStorageClient(),
        exportsRoot: performance.exportsRoot,
        volumeSpace: performance.volumeSpace,
        guards: guards,
        storageIo: const le.NativeStorageIo(),
      );
  if (storage == null) {
    own?.call(() => unawaited(resolvedStorage.dispose()));
  }
  return (
    guards: guards,
    storage: resolvedStorage,
    pedal: pedal ?? PedalRepository(NoopPedalLink()),
    consoleFacts: ConsoleFactsRepository(
      client: consoleFacts ?? const UnsupportedConsoleFactsClient(),
    ),
    updates:
        updates ??
        UpdateRepository(
          backend: UnsupportedPlatformBackend(
            powerOff: powerOff ?? () async {},
            reboot: () async {},
          ),
        ),
  );
}

/// A supported update backend advertising v0.2.0 (current is v0.1.0), so the
/// app's startup availability check surfaces the update toast.
/// The store without what a fresh console's boot writes on its own: the
/// default pedal setup and the FX Stop notice decision (#1908).
Map<String, Object> _withoutBootWrites(Map<String, Object> values) => {
  for (final MapEntry(:key, :value) in values.entries)
    if (key != 'pedal.setup' && key != 'fx.stop_change_notice_shown')
      key: value,
};

class _FakeUpdateBackend implements PlatformUpdateBackend {
  @override
  bool get isSupported => true;
  @override
  String get channel => 'experimental';
  @override
  Future<void> setChannel(String channel) async {}
  @override
  Future<Version> currentVersion() async => Version.parse('0.1.0');
  @override
  Future<Version> stagedVersion() async => Version.none;
  @override
  Future<UpdateRecovery> recover() async => const UpdateRecovery();
  @override
  Future<Version?> interruptedInstall() async => null;
  @override
  Future<void> clearInterrupted() async {}
  @override
  Future<bool> installInProgress() async => false;
  @override
  Future<UpdateManifest?> fetchManifest() async => UpdateManifest(
    version: Version.parse('0.2.0'),
    bundle: 'b.raucb',
    notes: 'new stuff',
  );
  @override
  Stream<double> downloadAndStage(UpdateManifest manifest) =>
      Stream.fromIterable(const [1]);

  @override
  String get stagingDirectory => '';

  @override
  Stream<double> installPackage(String path) => Stream.fromIterable(const [1]);

  @override
  void discardPackage(String path) {}

  @override
  Future<void> powerOff() async {}

  @override
  Future<void> reboot() async {}
}

/// Same as [_FakeUpdateBackend], but [fetchManifest] waits until [complete] so
/// tests can open Settings → Updates before the availability toast would show.
class _DeferredUpdateBackend extends _FakeUpdateBackend {
  final Completer<UpdateManifest?> _manifest = Completer<UpdateManifest?>();

  void complete() {
    if (!_manifest.isCompleted) {
      _manifest.complete(
        UpdateManifest(
          version: Version.parse('0.2.0'),
          bundle: 'b.raucb',
          notes: 'new stuff',
        ),
      );
    }
  }

  @override
  Future<UpdateManifest?> fetchManifest() => _manifest.future;
}

/// Nothing newer to download, and v0.2.0 already staged by an earlier run.
class _StagedUpdateBackend extends _FakeUpdateBackend {
  Version staged = Version.parse('0.2.0');

  @override
  Future<Version> stagedVersion() async => staged;

  @override
  Future<UpdateManifest?> fetchManifest() async => null;
}

class _RecordingWindowService with LinkStreams implements MainScreenLink {
  new({this.openResult = true});

  bool? highContrast;

  @override
  void setHighContrast({required bool on}) => highContrast = on;

  /// What [open] reports — `false` simulates a window that never readies.
  final bool openResult;

  int openCalls = 0;
  int closeCalls = 0;
  bool failClose = false;
  int pushCalls = 0;
  bool _open = false;

  /// Every readout the app handed to the service.
  ///
  /// Deliberately records EVERY call rather than mirroring the real service's
  /// change-diff: a double that reimplements the logic under test proves
  /// nothing about it.
  final readouts = <PerformanceReadout>[];
  final deliveredReadouts = <PerformanceReadout>[];
  int failNextReadoutPushes = 0;
  Duration readoutFailDelay = Duration.zero;

  @override
  Future<bool> ping() async => false;

  @override
  Future<bool> showCalibrationArea(PanelInsets area) async => false;

  @override
  Future<bool> showCalibrationTarget(
    ({double x, double y})? target, {
    String label = '',
  }) async => false;

  @override
  Future<void> pushReadout(Map<String, Object?> map) async {
    final readout = PerformanceReadout.fromMap(map);
    readouts.add(readout);
    if (failNextReadoutPushes > 0) {
      failNextReadoutPushes--;
      if (readoutFailDelay > Duration.zero) {
        await Future<void>.delayed(readoutFailDelay);
      }
      throw const _WindowGone();
    }
    deliveredReadouts.add(readout);
  }

  bool get isOpen => _open;

  @override
  Future<bool> open() async {
    openCalls++;
    _open = openResult;
    return openResult;
  }

  @override
  Future<void> close() async {
    closeCalls++;
    _open = false;
    if (failClose) {
      throw StateError('window enumeration failed during disposal');
    }
  }

  /// Every waveform frame delivered, including a copy of its selected audio.
  final waveforms = <WaveformFrame>[];

  /// How many of the next waveform pushes are lost in flight. The real
  /// service reports that by completing the future with an error.
  int failNextWaveformPushes = 0;

  /// How long a failing push takes to REPORT its failure — a channel
  /// round-trip that rejects several polls late.
  Duration failDelay = Duration.zero;

  @override
  Future<void> pushWaveform(
    Float32List samples,
    double progress,
    String selectedTrack,
  ) async {
    pushCalls++;
    if (failNextWaveformPushes > 0) {
      failNextWaveformPushes--;
      if (failDelay > Duration.zero) await Future<void>.delayed(failDelay);
      throw const _WindowGone();
    }
    waveforms.add((
      samples: Float32List.fromList(samples),
      progress: progress,
      selectedTrack: selectedTrack,
    ));
  }
}

/// What a push into a window that is not there looks like.
class _WindowGone implements Exception {
  const new();
}

/// A MIDI source whose enumeration the test drives by hand, so a pinned
/// controller can be made to vanish and return through `refresh()`.

class _TrackFxStore extends FakeKeyValueStore {
  final releaseWrite = Completer<void>();
  bool writeEntered = false;
  bool refuseWrite = false;

  @override
  Future<void> setString(String key, String value) async {
    if (key == 'track_fx_chain.0') {
      writeEntered = true;
      await releaseWrite.future;
      if (refuseWrite) {
        throw StateError('FX storage unavailable during disposal');
      }
    }
    await super.setString(key, value);
  }
}

/// Reads the pedal setup only once [read] completes.
class _SlowPedalSetupStore extends FakeKeyValueStore {
  final read = Completer<void>();

  @override
  Future<String?> getString(String key) async {
    if (key == 'pedal.setup') await read.future;
    return await super.getString(key);
  }
}

class _ClickStore extends FakeKeyValueStore {
  Completer<void>? pendingWrite;
  bool writeEntered = false;
  bool refuseWrite = false;

  @override
  Future<void> setDouble(String key, double value) async {
    if (key == 'tempo.click_volume') {
      writeEntered = true;
      await pendingWrite?.future;
    }
    await super.setDouble(key, value);
    if (key == 'tempo.click_volume' && refuseWrite) {
      throw StateError('Click write failed after mutation');
    }
  }

  @override
  Future<void> remove(String key) async {
    if (key == 'tempo.click_volume' && refuseWrite) {
      throw StateError('Click compensation unavailable');
    }
    await super.remove(key);
  }
}

class _RecordStartStore extends FakeKeyValueStore {
  Completer<void>? pendingWrite;
  String blockedKey = 'looper.auto_record';
  bool writeEntered = false;
  bool refuseWrite = false;
  bool refuseNextRead = false;

  @override
  Future<int?> getInt(String key) async {
    if (key == 'tempo.count_in_bars' && refuseNextRead) {
      refuseNextRead = false;
      throw StateError('Recording start temporarily unreadable');
    }
    return await super.getInt(key);
  }

  Future<void> _beforeWrite(String key) async {
    if (key == blockedKey) {
      writeEntered = true;
      await pendingWrite?.future;
    }
  }

  void _afterWrite(String key) {
    if (key == blockedKey && refuseWrite) {
      throw StateError('Recording start write failed after mutation');
    }
  }

  @override
  Future<void> setInt(String key, int value) async {
    await _beforeWrite(key);
    await super.setInt(key, value);
    _afterWrite(key);
  }

  @override
  Future<void> setBool(String key, {required bool value}) async {
    await _beforeWrite(key);
    await super.setBool(key, value: value);
    _afterWrite(key);
  }

  @override
  Future<void> remove(String key) async {
    if ((key == 'tempo.count_in_bars' || key == 'looper.auto_record') &&
        refuseWrite) {
      throw StateError('Recording start compensation unavailable');
    }
    await super.remove(key);
  }
}

class _MonitorRestoreStore extends FakeKeyValueStore {
  bool refuseRead = true;
  bool refuseBootWrite = false;
  Completer<void>? readGate;

  @override
  Future<void> setString(String key, String value) async {
    if (refuseBootWrite && key == 'monitor_input_mode.0') {
      throw StateError('monitor boot image unavailable');
    }
    await super.setString(key, value);
  }

  @override
  Future<String?> getString(String key) async {
    if (key == 'monitor_input_mode.0') await readGate?.future;
    if (refuseRead && key == 'monitor_input_mode.0') {
      throw StateError('saved monitor temporarily unreadable');
    }
    return await super.getString(key);
  }
}

class _NoticeSessionRepository extends SessionRepository {
  new()
    : super(
        engine: FakeAudioEngine(),
        guards: GuardRegistry(),
        syncDirectory: (_) {},
      );

  final readEntered = Completer<void>();
  final readRelease = Completer<void>();
  bool refuseRead = false;

  @override
  Future<String> bundlePathOf(String id) async => id;

  @override
  Future<List<SessionSummary>> listSessions() async => const [
    SessionSummary(id: 'Replacement', name: 'Replacement'),
  ];

  @override
  Future<List<String>> listFolders() async => const [];

  @override
  Future<SessionPreview> readPreview(String id) async => SessionPreview(
    summary: SessionSummary(id: id, name: id),
    tracks: const [],
    fxCount: 0,
    sampleRate: 48000,
  );

  @override
  Future<OpenedSession> open(
    String directory, {
    FutureOr<SessionSettings> Function()? liveSettings,
    bool withoutTracks = false,
  }) async {
    if (!readEntered.isCompleted) readEntered.complete();
    await readRelease.future;
    if (refuseRead) throw StateError('session read unavailable');
    return (bundle: _bundle, conversion: null);
  }

  static final SessionBundle _bundle = (
    session: const Session(
      sampleRate: 48000,
      channels: 2,
      baseLengthFrames: 0,
      tracks: [],
      monitors: [
        SessionMonitor(
          input: 0,
          mode: 'on',
          outputMask: 16,
          volume: .65,
          muted: true,
          encoded: '',
        ),
      ],
    ),
    heardStems: const <(int, int), List<RecordedAudio>>{},
    laneStems: <(int, int), List<RecordedAudio>>{},
  );
}

class _ClickModeStore extends FakeKeyValueStore {
  Completer<void>? pendingWrite;
  bool writeEntered = false;
  bool refuseWrite = false;
  bool refuseNextRead = false;

  @override
  Future<int?> getInt(String key) async {
    if (key == 'tempo.click_mode' && refuseNextRead) {
      refuseNextRead = false;
      throw StateError('Hear click temporarily unreadable');
    }
    return await super.getInt(key);
  }

  @override
  Future<void> setInt(String key, int value) async {
    if (key == 'tempo.click_mode') {
      writeEntered = true;
      await pendingWrite?.future;
    }
    await super.setInt(key, value);
    if (key == 'tempo.click_mode' && refuseWrite) {
      throw StateError('Hear click write failed after mutation');
    }
  }

  @override
  Future<void> remove(String key) async {
    if (key == 'tempo.click_mode' && refuseWrite) {
      throw StateError('Hear click compensation unavailable');
    }
    await super.remove(key);
  }
}

/// Refuses every punch-in as the engine refuses one on a reversed track.
class _ReversedEngine extends FakeAudioEngine {
  @override
  le.EngineResult record({int channel = 0}) => le.EngineResult.reversed;
}

class _RefusingClickModeEngine extends FakeAudioEngine {
  bool refuseMode = false;

  @override
  le.EngineResult setClickMode(le.ClickMode mode) =>
      refuseMode ? le.EngineResult.invalid : super.setClickMode(mode);
}

class _DecayStore extends FakeKeyValueStore {
  Completer<void>? pendingWrite;
  bool writeEntered = false;
  bool refuseWrite = false;
  bool refuseCompensation = true;

  @override
  Future<void> setInt(String key, int value) async {
    if (key == 'looper.overdub_decay' ||
        key.startsWith('track_overdub_decay.')) {
      writeEntered = true;
      await pendingWrite?.future;
      await super.setInt(key, value);
      if (refuseWrite) throw StateError('Decay write failed after mutation');
      return;
    }
    await super.setInt(key, value);
  }

  @override
  Future<void> remove(String key) async {
    if ((key == 'looper.overdub_decay' ||
            key.startsWith('track_overdub_decay.')) &&
        refuseWrite &&
        refuseCompensation) {
      throw StateError('Decay compensation unavailable');
    }
    await super.remove(key);
  }
}

class _OneShotStore extends FakeKeyValueStore {
  Completer<void>? pendingWrite;
  bool writeEntered = false;
  bool refuseWrite = false;
  bool refuseCompensation = true;

  @override
  Future<void> setBool(String key, {required bool value}) async {
    if (key == 'looper.default_one_shot' || key.startsWith('track_one_shot.')) {
      writeEntered = true;
      await pendingWrite?.future;
      await super.setBool(key, value: value);
      if (refuseWrite) {
        throw StateError('Playback write failed after mutation');
      }
      return;
    }
    await super.setBool(key, value: value);
  }

  @override
  Future<void> remove(String key) async {
    if ((key == 'looper.default_one_shot' ||
            key.startsWith('track_one_shot.')) &&
        refuseWrite &&
        refuseCompensation) {
      throw StateError('Playback compensation unavailable');
    }
    await super.remove(key);
  }
}

class _LengthStore extends FakeKeyValueStore {
  Completer<void>? pendingWrite;
  bool writeEntered = false;
  bool refuseWrite = false;
  bool refuseNextRead = false;

  @override
  Future<int?> getInt(String key) async {
    if (key == 'tempo.length_preset.7' && refuseNextRead) {
      refuseNextRead = false;
      throw StateError('Record length preference temporarily unavailable');
    }
    return await super.getInt(key);
  }

  bool refuseCompensation = true;

  static bool _isLength(String key) =>
      key == 'looper.default_length_bars' ||
      key.startsWith('tempo.length_preset.');

  @override
  Future<void> setInt(String key, int value) async {
    if (_isLength(key)) {
      writeEntered = true;
      await pendingWrite?.future;
      await super.setInt(key, value);
      if (refuseWrite) {
        throw StateError('Record length write failed after mutation');
      }
      return;
    }
    await super.setInt(key, value);
  }

  @override
  Future<void> remove(String key) async {
    if (_isLength(key) && refuseWrite && refuseCompensation) {
      throw StateError('Record length compensation unavailable');
    }
    await super.remove(key);
  }
}

class _TimingStore extends FakeKeyValueStore {
  Completer<void>? pendingWrite;
  bool writeEntered = false;
  bool refuseWrite = false;
  bool refuseNextRead = false;

  bool _isTiming(String key) =>
      key == 'looper.quantize' ||
      key == 'tempo.quantize_div' ||
      key.startsWith('track_record_timing.');

  @override
  Future<int?> getInt(String key) async {
    if (key == 'track_record_timing.7' && refuseNextRead) {
      refuseNextRead = false;
      throw StateError('Record timing preference temporarily unavailable');
    }
    return await super.getInt(key);
  }

  Future<void> _beforeWrite(String key) async {
    if (_isTiming(key)) {
      writeEntered = true;
      await pendingWrite?.future;
    }
  }

  @override
  Future<void> setBool(String key, {required bool value}) async {
    await _beforeWrite(key);
    await super.setBool(key, value: value);
    if (_isTiming(key) && refuseWrite) {
      throw StateError('Record timing write failed after mutation');
    }
  }

  @override
  Future<void> setInt(String key, int value) async {
    await _beforeWrite(key);
    await super.setInt(key, value);
    if (_isTiming(key) && refuseWrite) {
      throw StateError('Record timing write failed after mutation');
    }
  }

  @override
  Future<void> remove(String key) async {
    if (_isTiming(key) && refuseWrite) {
      throw StateError('Record timing compensation unavailable');
    }
    await super.remove(key);
  }
}

class _PowerKey implements PowerKeySource {
  final _presses = StreamController<void>.broadcast();

  @override
  Stream<void> get presses => _presses.stream;

  void press() => _presses.add(null);

  bool get closed => _presses.isClosed;

  @override
  Future<void> close() => _presses.close();
}

class _ShutdownMidi extends MidiDeviceRepository {
  new(SettingsRepository settings)
    : super(
        captures: null,
        loadSavedDevice: settings.loadMidiDevice,
        saveSavedDevice: settings.saveMidiDevice,
        pollInterval: Duration.zero,
      );

  final _inputs = StreamController<MidiInputMessage>.broadcast();

  MidiInputSession get session => const MidiInputSession('shutdown-test', 1);
  @override
  Map<String, MidiInputSession> get sessions => {session.device: session};

  @override
  Stream<MidiInputMessage> get messages => _inputs.stream;

  void push(int value) => _inputs.add(
    MidiInputMessage(
      session,
      RawControllerInput(
        kind: ControllerSourceKind.midiCc,
        id: 21,
        value: value,
      ),
    ),
  );

  @override
  Future<void> dispose() async {
    await _inputs.close();
    await super.dispose();
  }
}

class _RefusingTimingEngine extends FakeAudioEngine {
  bool refuseTiming = false;

  @override
  le.EngineResult setRecordTimingSettings({
    required le.RecordTiming defaultTiming,
    required le.GridDivision rememberedDivision,
    required Map<int, le.RecordTiming> trackOverrides,
    required int editMask,
  }) => refuseTiming
      ? le.EngineResult.notReady
      : super.setRecordTimingSettings(
          defaultTiming: defaultTiming,
          rememberedDivision: rememberedDivision,
          trackOverrides: trackOverrides,
          editMask: editMask,
        );
}

/// Distinct track and mixed-output shapes expose a wrong waveform source.
class _WaveformAudioEngine extends FakeAudioEngine {
  final trackSamples = <int, Float32List>{};
  final mixedSamples = Float32List.fromList([0.9, 0.8, 0.7]);

  @override
  Float32List readVisual() => mixedSamples;

  @override
  Float32List readTrackVisual(int channel) {
    trackVisualReads++;
    return trackSamples[channel] ?? Float32List(0);
  }
}

const _named = PowerSnapshot(currentSessionName: 'set');

void main() {
  group('App', () {
    late FakeAudioEngine engine;
    late LooperRepository repository;
    late ControllerRepository controllerRepository;
    late MidiDeviceRepository midiDeviceRepository;
    late SettingsRepository settings;
    late SessionRepository sessionRepository;
    late PerformanceRepository performanceRepository;

    setUp(() {
      // Both are module-level and survive between tests: a leftover toast
      // makes the next identical toast a silent no-op, and a settings guard
      // left set makes openSegnoSettings return early forever after.
      // The `toastification` singleton also leaks across files under
      // `--optimization`, leaving a dead overlay the next toast renders into
      // nothing (#875). Reset it so every toast here gets a live overlay.
      resetSegnoNavigatorForTest();
      engine = FakeAudioEngine();
      repository = LooperRepository(
        engine: engine,
        ticker: const Stream<void>.empty(),
      );
      controllerRepository = ControllerRepository(sources: const []);
      settings = SettingsRepository(store: FakeKeyValueStore());
      sessionRepository = SessionRepository(
        guards: GuardRegistry(),
        engine: FakeAudioEngine(),
        syncDirectory: (_) {},
        // A root that is never made, so the Setup home's session count lists
        // nothing.
        sessionsRoot: () async =>
            '${Directory.systemTemp.path}/segno-app-test-no-sessions',
      );
      final exports = Directory.systemTemp.createTempSync('segno-app-exports-');
      addTearDown(() => exports.deleteSync(recursive: true));
      performanceRepository = PerformanceRepository(
        bootId: () => '',
        storageIo: le.NativeStorageIo.new,
        guards: GuardRegistry(),
        engine: FakeAudioEngine(),
        exportsRoot: () async => exports.path,
      );
      // No MIDI backend by default; the MIDI-specific test below wires its own.
      midiDeviceRepository = MidiDeviceRepository(
        captures: null,
        loadSavedDevice: settings.loadMidiDevice,
        saveSavedDevice: settings.saveMidiDevice,
      );
      addTearDown(repository.dispose);
      addTearDown(controllerRepository.dispose);
      addTearDown(midiDeviceRepository.dispose);
    });

    Future<void> pumpApp(
      WidgetTester tester,
      MainScreenLink windowService, {
      Future<void> Function()? powerOff,
      PowerKeySource? powerKeySource,
      ConsoleFactsClient? consoleFacts,
      StorageRepository? storage,
      CompanionRepository? companion,
    }) async {
      final clients = _passedClients(
        performanceRepository,
        storage: storage,
        consoleFacts: consoleFacts,
        powerOff: powerOff,
        own: addTearDown,
      );
      await tester.pumpWidget(
        App(
          storage: clients.storage,
          consoleFacts: clients.consoleFacts,
          guards: clients.guards,
          pedalRepository: clients.pedal,
          updates: clients.updates,
          wifi: _unsupportedWifi,
          brightness: _unsupportedBrightness,
          displayOutputs: _unknownDisplays,
          touchCalibration: _unsupportedTouch,
          mixSettings: testMixSettings(repository, settings: settings),
          repository: repository,
          controllerRepository: controllerRepository,
          midiDeviceRepository: midiDeviceRepository,
          settings: settings,
          readout: ReadoutRepository(link: windowService),
          sessionRepository: sessionRepository,
          performanceRepository: performanceRepository,
          backingRepository: testBackingRepository(),
          console: testConsoleServices(powerKey: powerKeySource),
          fxCatalogue: TestFxCatalogue(),
          companionRepository: companion,
        ),
      );
      watchNotices(tester);
      await tester.pumpAndSettle();
    }

    group('phones and tablets (SEG-295)', () {
      late FakeCompanionServer server;

      setUp(() => server = FakeCompanionServer());

      /// Lets the settings load, which reads real files.
      Future<void> started(WidgetTester tester) async {
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump();
        }
      }

      testWidgets('open no port until the player turns them on', (
        tester,
      ) async {
        final companion = companionRepository(
          server: server,
          settings: await companionSettings(enabled: false),
        );
        await pumpApp(tester, _RecordingWindowService(), companion: companion);
        await started(tester);
        expect(server.binds, 0);

        unawaited(companion.setEnabled(enabled: true));
        await tester.pump();
        expect(server.openPort, kCompanionPort);
      });

      testWidgets('are let in after the first frame, which waits for nothing', (
        tester,
      ) async {
        server.gate = Completer<void>();
        final companion = companionRepository(
          server: server,
          settings: await companionSettings(),
        );
        await pumpApp(tester, _RecordingWindowService(), companion: companion);
        await started(tester);

        // The stage is up while the port still opens.
        expect(find.byType(LooperPage), findsOneWidget);
        expect(server.binds, 1);
        expect(companion.state.status, CompanionStatus.starting);

        server.gate!.complete();
        await tester.pump();
        expect(companion.state.status, CompanionStatus.on);
        expect(server.openPort, kCompanionPort);
      });

      testWidgets('see the name that the player gives the console', (
        tester,
      ) async {
        final companion = companionRepository(
          server: server,
          settings: await companionSettings(),
        );
        await pumpApp(
          tester,
          _RecordingWindowService(),
          companion: companion,
          consoleFacts: FakeConsoleFactsClient(latency: Duration.zero),
        );
        await started(tester);

        final facts = tester
            .element(find.byType(LooperPage))
            .read<ConsoleFactsCubit>();
        await tester.runAsync(() => facts.rename('Stage left'));
        await started(tester);
        expect(companion.consoleName, 'Stage left');

        await tester.runAsync(() => facts.rename(''));
        await started(tester);
        expect(companion.consoleName, 'VAMP 16');
      });
    });

    Future<void> pumpAppWithUpdates(
      WidgetTester tester,
      UpdateRepository updates,
    ) async {
      final clients = _passedClients(
        performanceRepository,
        updates: updates,
        own: addTearDown,
      );
      await tester.pumpWidget(
        App(
          console: testConsoleServices(),
          fxCatalogue: TestFxCatalogue(),
          guards: clients.guards,
          storage: clients.storage,
          pedalRepository: clients.pedal,
          updates: clients.updates,
          wifi: _unsupportedWifi,
          brightness: _unsupportedBrightness,
          displayOutputs: _unknownDisplays,
          touchCalibration: _unsupportedTouch,
          consoleFacts: clients.consoleFacts,
          mixSettings: testMixSettings(repository, settings: settings),
          repository: repository,
          controllerRepository: controllerRepository,
          midiDeviceRepository: midiDeviceRepository,
          settings: settings,
          readout: ReadoutRepository(link: NoopMainScreenLink()),
          sessionRepository: sessionRepository,
          performanceRepository: performanceRepository,
          backingRepository: testBackingRepository(),
        ),
      );
      watchNotices(tester);
      await tester.pumpAndSettle();
    }

    // Setup › Appearance › Text size (SEG-229): Large grows the band's
    // caption and keeps its tempo readout at the board's size.
    for (final size in StageTextSize.values) {
      testWidgets('Text size ${size.name} sizes the small text only', (
        tester,
      ) async {
        await tester.runAsync(
          () => settings.saveAppearance(AppearanceSettings(textSize: size)),
        );
        await pumpApp(tester, NoopMainScreenLink());
        // The saved choices are read off the fake clock.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        double drawn(String key) {
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.byKey(Key(key)),
              matching: find.byType(RichText),
            ),
          );
          return paragraph.textScaler.scale(paragraph.text.style!.fontSize!);
        }

        expect(
          drawn('stage_band_signature'),
          size == StageTextSize.large ? 24 : 20,
        );
        expect(drawn('stage_band_bpm'), 44);
      });
    }

    testWidgets('the saved refresh rate paces the engine from startup', (
      tester,
    ) async {
      await tester.runAsync(() => settings.saveRefreshHz(120));
      await pumpApp(tester, NoopMainScreenLink());
      // The saved choices are read off the fake clock.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(repository.pollInterval, const Duration(microseconds: 8333));
    });

    testWidgets('disposal logs a window close failure and retires delivery', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final directory = Directory.systemTemp.createTempSync('segno-window-');
        AppLog.close();
        addTearDown(() {
          AppLog.close();
          directory.deleteSync(recursive: true);
        });
        await AppLog.init(directory: directory);
        final window = _RecordingWindowService();
        await pumpApp(tester, window);
        expect(window.openCalls, 1);
        final context = tester.element(find.byType(TracksView));
        final control = context.read<ControlCubit>();
        final looper = context.read<LooperBloc>();
        window.failClose = true;
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpEventQueue();
        expect(window.closeCalls, 1);
        expect(window.ready.hasListener, isFalse);
        expect(control.isClosed, isTrue);
        expect(looper.isClosed, isTrue);
        expect(tester.takeException(), isNull);
        final log = File('${directory.path}/${AppLog.fileName}')
            .readAsStringSync();
        expect(
          'waveform display teardown failed'.allMatches(log),
          hasLength(1),
        );
        expect(log, contains('window enumeration failed during disposal'));
        expect(log, contains('_RecordingWindowService.close'));
      });
    });

    testWidgets('disposal logs FX persistence failure after closing owners', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final logDirectory = Directory.systemTemp.createTempSync(
          'segno-dispose-',
        );
        AppLog.close();
        addTearDown(() {
          AppLog.close();
          logDirectory.deleteSync(recursive: true);
        });
        await AppLog.init(directory: logDirectory);
        final store = _TrackFxStore()..refuseWrite = true;
        // Stream cancellation uses a cached real-zone future in this SDK, so
        // the complete disposal journey stays inside runAsync.
        final settings = SettingsRepository(store: store);
        final engine = FakeAudioEngine();
        final repository = LooperRepository(
          engine: engine,
          ticker: const Stream<void>.empty(),
        );
        final controllers = ControllerRepository(sources: const []);
        final midi = MidiDeviceRepository(
          captures: null,
          loadSavedDevice: settings.loadMidiDevice,
          saveSavedDevice: settings.saveMidiDevice,
        );
        final performance = PerformanceRepository(
          bootId: () => '',
          storageIo: le.NativeStorageIo.new,
          guards: GuardRegistry(),
          engine: engine,
          exportsRoot: () async => '.',
        );
        addTearDown(() => unawaited(repository.dispose()));
        addTearDown(() => unawaited(controllers.dispose()));
        addTearDown(() => unawaited(midi.dispose()));
        addTearDown(performance.dispose);
        final clients = _passedClients(performance, own: addTearDown);
        await tester.pumpWidget(
          App(
            console: testConsoleServices(),
            fxCatalogue: TestFxCatalogue(),
            guards: clients.guards,
            storage: clients.storage,
            pedalRepository: clients.pedal,
            updates: clients.updates,
            wifi: _unsupportedWifi,
            brightness: _unsupportedBrightness,
            displayOutputs: _unknownDisplays,
            touchCalibration: _unsupportedTouch,
            consoleFacts: clients.consoleFacts,
            mixSettings: testMixSettings(repository, settings: settings),
            repository: repository,
            controllerRepository: controllers,
            midiDeviceRepository: midi,
            settings: settings,
            readout: ReadoutRepository(link: NoopMainScreenLink()),
            sessionRepository: SessionRepository(
              guards: GuardRegistry(),
              engine: engine,
              syncDirectory: (_) {},
            ),
            performanceRepository: performance,
            backingRepository: testBackingRepository(),
          ),
        );
        watchNotices(tester);
        await tester.pumpAndSettle();
        final context = tester.element(find.byType(TracksView));
        final looper = context.read<LooperBloc>();
        final control = context.read<ControlCubit>();
        final power = context.read<PowerCubit>();
        final closed = <String>{};
        context.read<TempoSettings>().stream.listen(
          (_) {},
          onDone: () => closed.add('tempo'),
        );
        context.read<RecordSettings>().stream.listen(
          (_) {},
          onDone: () => closed.add('record'),
        );
        context.read<RecordTimingSettings>().stream.listen(
          (_) {},
          onDone: () => closed.add('timing'),
        );
        repository.setTrackEffects(
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        );
        looper.add(
          const LooperBusEffectParamChanged(
            FxAddress(stage: FxStage.track),
            0,
            1,
            .65,
          ),
        );
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(store.writeEntered, isTrue);
        expect(closed, isEmpty);
        store.releaseWrite.complete();
        await pumpEventQueue();
        await tester.pumpAndSettle();
        expect(closed, {'tempo', 'record', 'timing'});
        expect(looper.isClosed, isTrue);
        expect(control.isClosed, isTrue);
        expect(power.isClosed, isTrue);
        expect(tester.takeException(), isNull);
        final log = File('${logDirectory.path}/${AppLog.fileName}')
            .readAsStringSync();
        expect('application teardown failed'.allMatches(log), hasLength(1));
        expect(log, contains('FX storage unavailable during disposal'));
        expect(log, contains('_TrackFxStore.setString'));
      });
    });

    testWidgets('shutdown flushes the track editor before its debounce', (
      tester,
    ) async {
      final store = _TrackFxStore();
      settings = SettingsRepository(store: store);
      String? savedAtHalt;
      await pumpApp(
        tester,
        NoopMainScreenLink(),
        powerOff: () async {
          savedAtHalt = await settings.loadTrackFxChain(0);
        },
      );
      final tracksContext = tester.element(find.byType(TracksView));
      final shellContext = tester.element(find.byType(LooperPage));
      final looper = tracksContext.read<LooperBloc>();
      expect(repository.onLaneChainChanged, isNotNull);
      repository.setTrackEffects(
        channel: 0,
        effects: [BuiltInEffect(type: TrackEffectType.delay)],
      );
      looper.add(
        const LooperBusEffectParamChanged(
          FxAddress(stage: FxStage.track),
          0,
          1,
          0.65,
        ),
      );
      await tester.pump();
      expect(await settings.loadTrackFxChain(0), isNull);
      final power = tracksContext.read<PowerCubit>()
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await tester.pump();
      // No virtual time has elapsed: shutdown, not the debounce timer,
      // must begin the edit's persistence and await it before goodbye.
      expect(store.writeEntered, isTrue);
      expect(power.state.phase, PowerPhase.saving);
      expect(await settings.loadTrackFxChain(0), isNull);
      store.releaseWrite.complete();
      await tester.pump();
      final saved = await settings.loadTrackFxChain(0);
      expect(saved, isNotNull);
      expect(identical(looper, shellContext.read<LooperBloc>()), isTrue);
      expect(
        (decodeFxChain(saved).entries.single as BuiltInEffect).params[1],
        0.65,
      );
      expect(power.state.isUiUp, isTrue);
      looper
        ..add(const LooperRecordPressed(0))
        ..add(const LooperClearPressed(0));
      await tester.pump();
      expect(engine.recordCalls, 0);
      expect(engine.clearCalls, 0);
      await tester.pumpAndSettle();
      expect(power.state.phase, PowerPhase.goodbye);
      await tester.pump(const Duration(seconds: 3));
      expect(savedAtHalt, saved);
    });

    for (final recovery in ['Retry', 'Session', 'Power']) {
      testWidgets('Fade startup notice resolves through $recovery', (
        tester,
      ) async {
        final store = FakeKeyValueStore()
          ..values['looper.fade_durations'] =
              '{"defaultMs":501,"overrides":{}}';
        settings = SettingsRepository(store: store);
        final bundles = _NoticeSessionRepository();
        sessionRepository = bundles;
        var halted = false;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => halted = true,
        );
        expect(noticeTitles(tester), contains('Fade duration needs recovery'));
        if (recovery == 'Session') {
          final context = tester.element(find.byType(TracksView));
          bundles.readRelease.complete();
          final loading = context.read<SessionCubit>().open('Replacement');
          await tester.pumpAndSettle();
          await loading;
          expect(
            context.read<SessionCubit>().state.outcome,
            SessionOutcome.loaded,
          );
        } else if (recovery == 'Power') {
          final context = tester.element(find.byType(TracksView));
          final power = context.read<PowerCubit>()
            ..open(_named)
            ..shutDown(_named, save: () async {});
          await tester.pumpAndSettle();
          expect(halted, isFalse);
          store.values.remove('looper.fade_durations');
          power.retry(_named, save: () async {});
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 6));
          expect(halted, isTrue);
        } else {
          store.values.remove('looper.fade_durations');
          await tapRetry(tester, AppNoticeId.fadeSettings);
          await tester.pumpAndSettle();
        }
        expect(
          noticeTitles(tester),
          isNot(contains('Fade duration needs recovery')),
        );
        expect(noticeUp(tester, AppNoticeId.fadeSettings), isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    }

    testWidgets('power off waits for an ordinary Click preference', (
      tester,
    ) async {
      final store = _ClickStore();
      settings = SettingsRepository(store: store);
      var halted = false;
      final window = _RecordingWindowService();
      await pumpApp(tester, window, powerOff: () async => halted = true);
      final context = tester.element(find.byType(TracksView));
      final tempo = context.read<TempoCubit>();
      final power = context.read<PowerCubit>();
      store.pendingWrite = Completer<void>();
      unawaited(tempo.setClickVolume(1.5));
      await tester.pump();
      expect(store.writeEntered, isTrue);
      power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await tester.pump(const Duration(milliseconds: 100));
      expect(power.state.phase, PowerPhase.saving);
      expect(halted, isFalse);
      store.pendingWrite!.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(halted, isTrue);
      expect(store.values['tempo.click_volume'], 1.5);
      expect(tempo.state.confirmedClickVolume, 1.5);
    });

    testWidgets('Click refusal prevents halt and visible Retry recovers', (
      tester,
    ) async {
      final store = _ClickStore();
      settings = SettingsRepository(store: store);
      var halted = false;
      await pumpApp(
        tester,
        NoopMainScreenLink(),
        powerOff: () async => halted = true,
      );
      final context = tester.element(find.byType(TracksView));
      final tempo = context.read<TempoCubit>();
      final power = context.read<PowerCubit>();
      store.refuseWrite = true;
      unawaited(tempo.setClickVolume(1.5));
      await tester.pump();
      // The owed rollback makes Click unavailable until Retry.
      expect(tempo.state.confirmedClickVolume, isNull);
      power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await tester.pumpAndSettle();
      expect(power.state.phase, PowerPhase.saveFailed);
      expect(find.text('Segno is staying on'), findsOneWidget);
      expect(find.byKey(const Key('power_retry')), findsOneWidget);
      expect(halted, isFalse);
      store.refuseWrite = false;
      await tester.tap(find.byKey(const Key('power_retry')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(halted, isTrue);
      expect(store.values.containsKey('tempo.click_volume'), isFalse);
    });

    testWidgets('power off retires held Click before refusing later MIDI', (
      tester,
    ) async {
      final store = _ClickStore();
      settings = SettingsRepository(store: store);
      final midi = _ShutdownMidi(settings);
      midiDeviceRepository = midi;
      addTearDown(() => unawaited(midi.dispose()));
      var haltCalls = 0;
      await pumpApp(
        tester,
        NoopMainScreenLink(),
        powerOff: () async => haltCalls++,
      );
      final context = tester.element(find.byType(TracksView));
      final control = context.read<ControlCubit>();
      final tempo = context.read<TempoCubit>();
      final power = context.read<PowerCubit>();
      final editor = Object();
      control.beginMidiEdit(device: 'shutdown-test', owner: editor);
      MidiSaveResult? saved;
      unawaited(
        control
            .saveMidiMapping(
              MidiMapping(
                id: 'shutdown-click',
                source: MidiSource(
                  device: 'shutdown-test',
                  kind: ControllerSourceKind.midiCc,
                  number: 21,
                ),
                behavior: MidiBehavior.momentary,
                controls: [
                  MidiParameterControl(
                    key: '{"ctl":"clickVolume"}',
                    low: .125,
                    high: .75,
                  ),
                ],
              ),
              owner: editor,
              create: true,
            )
            .then((result) => saved = result),
      );
      await tester.pumpAndSettle();
      expect(saved?.saved, isTrue);
      control.endMidiEdit(editor);
      midi.push(127);
      await tester.pumpAndSettle();
      expect(tempo.state.confirmedClickVolume, 1.5);
      power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await tester.pumpAndSettle();
      expect(power.state.phase, PowerPhase.goodbye);
      expect(tempo.state.confirmedClickVolume, .25);
      expect(store.values['tempo.click_volume'], .25);
      expect(haltCalls, 0);

      // A new controller event after the final flush must not start a save.
      store
        ..writeEntered = false
        ..pendingWrite = Completer<void>();
      midi.push(127);
      await tester.pump();
      expect(store.writeEntered, isFalse);
      expect(tempo.state.confirmedClickVolume, .25);
      store.pendingWrite!.complete();
      await tester.pump(const Duration(seconds: 2));
      expect(haltCalls, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    for (final failedRestore in [false, true]) {
      testWidgets('Foot Mixer live input gain; failed restore=$failedRestore', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(1920, 1080);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        settings = SettingsRepository(
          store: _MonitorRestoreStore()..refuseRead = failedRestore,
        );
        engine.nextSnapshot = engine.nextSnapshot.copyWith(inputChannels: 2);
        repository.startEngine(const EngineConfig());
        await pumpApp(tester, NoopMainScreenLink());
        final context = tester.element(find.byType(TracksView));
        final monitor = context.read<MonitorCubit>();
        final control = context.read<ControlCubit>()
          ..setMode(InteractionMode.mixer)
          ..selectFootMixerDomain(FootMixerDomain.inputs);
        await tester.pumpAndSettle();
        // Input 1 is selected, so its column's figure is the first.
        String gain() => tester
            .widgetList<FootFigure>(find.byKey(const Key('foot_mixer_gain')))
            .first
            .text;
        expect(gain(), '100%');
        await tester.tap(find.byKey(const Key('foot_pedal_undo')));
        await tester.pumpAndSettle();
        expect(repository.monitorVolume(0), closeTo(.95, 1e-9));
        expect(gain(), '95%');
        // External/MIDI controllers share this exact transaction owner.
        await context.read<MixSettingsCoordinator>().setControllerValues({
          const MonitorVolumeTarget(0): .4,
        });
        await tester.pumpAndSettle();
        expect(gain(), '40%');
        expect(repository.monitorVolume(0), .4);
        await context.read<MixSettingsCoordinator>().setControllerValues({
          const MonitorVolumeTarget(0): .98,
        });
        await tester.pumpAndSettle();
        expect(gain(), '98%');
        await tester.tap(find.byKey(const Key('foot_pedal_clear')));
        await tester.pumpAndSettle();
        expect(repository.monitorVolume(0), .98);
        expect(gain(), '98%');
        expect(control.state.footMixer.domain, FootMixerDomain.inputs);
        expect(monitor.state.restoreFailed, failedRestore);
        if (failedRestore) expect(monitor.state.inputs, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));
      });
    }

    testWidgets(
      'Foot Mixer mute caption follows admitted input after failed restore',
      (tester) async {
        tester.view.physicalSize = const Size(1920, 1080);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        settings = SettingsRepository(store: _MonitorRestoreStore());
        engine.nextSnapshot = engine.nextSnapshot.copyWith(inputChannels: 2);
        repository.startEngine(const EngineConfig());
        await pumpApp(tester, NoopMainScreenLink());
        final context = tester.element(find.byType(TracksView));
        final monitor = context.read<MonitorCubit>();
        context.read<ControlCubit>()
          ..setMode(InteractionMode.mixer)
          ..selectFootMixerDomain(FootMixerDomain.inputs);
        await tester.pumpAndSettle();
        final pedal = find.byKey(const Key('foot_pedal_track1'));
        final hold = await tester.startGesture(tester.getCenter(pedal));
        await tester.pump(const Duration(milliseconds: 801));
        await hold.up();
        await tester.pumpAndSettle();
        expect(repository.monitorMuted(0), isTrue);
        expect(await settings.loadMonitorMute(0), isTrue);
        expect(monitor.state.restoreFailed, isTrue);
        expect(monitor.state.inputs, isEmpty);
        expect(
          find.descendant(of: pedal, matching: find.textContaining('Unmute ')),
          findsOneWidget,
        );
        expect(find.text('Muted · Live volume'), findsOneWidget);
        final unmute = await tester.startGesture(tester.getCenter(pedal));
        await tester.pump(const Duration(milliseconds: 801));
        await unmute.up();
        await tester.pumpAndSettle();
        expect(repository.monitorMuted(0), isFalse);
        expect(
          find.descendant(of: pedal, matching: find.textContaining('Mute ')),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));
      },
    );

    for (final cancelLoad in [false, true]) {
      testWidgets(
        'monitor notice yields during Session load; cancel=$cancelLoad',
        (tester) async {
          final store = _MonitorRestoreStore()
            ..refuseRead = false
            ..readGate = Completer<void>();
          settings = SettingsRepository(store: store);
          await settings.saveMonitorInputMode(0, mode: 'on');
          await settings.saveMonitorOutput(0, 8);
          final bundles = _NoticeSessionRepository()..refuseRead = cancelLoad;
          sessionRepository = bundles;
          addTearDown(() {
            if (!bundles.readRelease.isCompleted) {
              bundles.readRelease.complete();
            }
          });
          repository.startEngine(const EngineConfig());
          await pumpApp(tester, NoopMainScreenLink());
          final context = tester.element(find.byType(TracksView));
          final monitor = context.read<MonitorCubit>();
          final session = context.read<SessionCubit>();
          final load = session.open('Replacement');
          expect(
            context.read<FxChainPersistence>().sessionTransitionActive,
            isTrue,
          );
          store.readGate!.complete();
          await bundles.readEntered.future;
          await tester.pumpAndSettle();
          expect(monitor.state.restoreFailed, isTrue);
          expect(noticeUp(tester, AppNoticeId.monitorRestore), isFalse);
          expect(
            noticeTitles(tester),
            isNot(contains('Input monitoring needs recovery')),
          );
          bundles.readRelease.complete();
          await load;
          await tester.pumpAndSettle();
          expect(noticeSaid(AppNoticeId.session), isTrue);
          if (cancelLoad) {
            expect(session.state.status, SessionStatus.failure);
            expect(monitor.state.restoreFailed, isTrue);
            const retry = AppNoticeId.monitorRestore;
            expect(noticeUp(tester, retry), isTrue);
            await tapRetry(tester, retry);
            await tester.pumpAndSettle();
            expect(monitor.state.forInput(0).outputMask, 8);
          } else {
            expect(session.state.outcome, SessionOutcome.loaded);
            expect(monitor.state.forInput(0).outputMask, 16);
            expect(monitor.state.forInput(0).volume, .65);
          }
          expect(monitor.state.restoreFailed, isFalse);
          expect(noticeUp(tester, AppNoticeId.monitorRestore), isFalse);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 100));
        },
      );
    }

    testWidgets('monitor notice yields to actionable Session boot Retry', (
      tester,
    ) async {
      // The power sheet is drawn for the console's 1920 x 1080.
      _console(tester);
      final store = _MonitorRestoreStore();
      settings = SettingsRepository(store: store);
      final bundles = _NoticeSessionRepository();
      bundles.readRelease.complete();
      sessionRepository = bundles;
      repository.startEngine(const EngineConfig());
      await pumpApp(tester, NoopMainScreenLink());
      final context = tester.element(find.byType(TracksView));
      final monitor = context.read<MonitorCubit>();
      final session = context.read<SessionCubit>();
      expect(noticeUp(tester, AppNoticeId.monitorRestore), isTrue);
      store
        ..refuseRead = false
        ..refuseBootWrite = true;
      await tester.tap(find.byKey(const Key('stage_menu_button')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const Key('stage_menu_sessions')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library_page')), findsOneWidget);
      // Catalog refresh is unrelated work; it must not suppress Monitor Retry.
      expect(noticeUp(tester, AppNoticeId.monitorRestore), isTrue);
      await tester.tap(find.byKey(const Key('library_row_Replacement')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('library_open_session')));
      await tester.pumpAndSettle();
      expect(session.state.bootRecoveryRequired, isTrue);
      expect(session.state.error, SessionError.bootPersistence);
      expect(engine.snapshot().isRunning, isFalse);
      expect(noticeUp(tester, AppNoticeId.monitorRestore), isFalse);
      expect(monitor.state.inputs, isEmpty);
      expect(noticeUp(tester, AppNoticeId.sessionBootRecovery), isTrue);
      expect(noticeSaid(AppNoticeId.session), isFalse);
      const retry = AppNoticeId.sessionBootRecovery;
      expect(noticeUp(tester, retry), isTrue);
      expect(retryUp(tester), isTrue);
      final power = context.read<PowerCubit>()..open(_named);
      await tester.pumpAndSettle();
      expect(noticeUp(tester, AppNoticeId.sessionBootRecovery), isFalse);
      expect(noticeUp(tester, AppNoticeId.monitorRestore), isFalse);
      power.dismiss();
      await tester.pumpAndSettle();
      expect(noticeUp(tester, retry), isTrue);
      expect(noticeUp(tester, AppNoticeId.monitorRestore), isFalse);
      await tapRetry(tester, retry);
      await tester.pumpAndSettle();
      expect(session.state.bootRecoveryRequired, isTrue);
      expect(monitor.state.inputs, isEmpty);
      expect(find.byKey(const Key('library_page')), findsOneWidget);
      expect(noticeSaid(AppNoticeId.session), isFalse);
      expect(retryUp(tester), isTrue);
      store.refuseBootWrite = false;
      await tapRetry(tester);
      await tester.pumpAndSettle();
      expect(session.state.bootRecoveryRequired, isFalse);
      expect(session.state.outcome, SessionOutcome.loaded);
      expect(monitor.state.restoreFailed, isFalse);
      expect(monitor.state.forInput(0).outputMask, 16);
      expect(monitor.state.forInput(0).volume, .65);
      expect(await settings.loadMonitorOutput(0), 16);
      expect(noticeUp(tester, AppNoticeId.sessionBootRecovery), isFalse);
      expect(noticeUp(tester, AppNoticeId.monitorRestore), isFalse);
      expect(retryUp(tester), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    });

    testWidgets('initial monitor restore failure exposes persistent Retry', (
      tester,
    ) async {
      final store = _MonitorRestoreStore();
      settings = SettingsRepository(store: store);
      await settings.saveMonitorInputMode(0, mode: 'on');
      await settings.saveMonitorOutput(0, 8);
      await settings.saveMonitorVolume(0, .35);
      await settings.saveMonitorMute(0, muted: true);
      await pumpApp(tester, NoopMainScreenLink());
      final monitor = tester
          .element(find.byType(TracksView))
          .read<MonitorCubit>();
      expect(monitor.state.restoreFailed, isTrue);
      expect(noticeTitles(tester), contains('Input monitoring needs recovery'));
      await tapRetry(tester);
      await tester.pumpAndSettle();
      expect(monitor.state.restoreFailed, isTrue);
      expect(retryUp(tester), isTrue);
      store.refuseRead = false;
      await tapRetry(tester);
      await tester.pumpAndSettle();
      expect(monitor.state.restoreFailed, isFalse);
      expect(monitor.state.forInput(0).mode, MonitorMode.on);
      expect(monitor.state.forInput(0).outputMask, 8);
      expect(
        noticeTitles(tester),
        isNot(contains('Input monitoring needs recovery')),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    });

    for (final projectBeforeFrame in [false, true]) {
      testWidgets(
        'idle monitor failure requests frame; projected=$projectBeforeFrame',
        (tester) async {
          final gate = Completer<void>();
          final store = _MonitorRestoreStore()..readGate = gate;
          settings = SettingsRepository(store: store);
          await pumpApp(tester, NoopMainScreenLink());
          final monitor = tester
              .element(find.byType(TracksView))
              .read<MonitorCubit>();
          expect(tester.binding.hasScheduledFrame, isFalse);
          final failed = monitor.stream.firstWhere(
            (state) => state.restoreFailed,
          );
          gate.complete();
          await failed;
          // Drain stream listeners without pumping a frame: failure itself must
          // request one, rather than depending on another player interaction.
          await Future<void>.value();
          expect(tester.binding.hasScheduledFrame, isTrue);
          if (projectBeforeFrame) monitor.projectFromRepository();
          await tester.pumpAndSettle();
          expect(
            noticeTitles(tester).contains('Input monitoring needs recovery'),
            !projectBeforeFrame,
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 100));
        },
      );
    }

    testWidgets(
      'Session projection retires monitor recovery across Power overlay',
      (tester) async {
        // The power sheet is drawn for the console's 1920 x 1080.
        _console(tester);
        final store = _MonitorRestoreStore();
        settings = SettingsRepository(store: store);
        await pumpApp(tester, NoopMainScreenLink());
        final monitor = tester
            .element(find.byType(TracksView))
            .read<MonitorCubit>();
        expect(noticeUp(tester, AppNoticeId.monitorRestore), isTrue);
        final power = tester.element(find.byType(TracksView)).read<PowerCubit>()
          ..open(_named);
        await tester.pumpAndSettle();
        expect(noticeUp(tester, AppNoticeId.monitorRestore), isFalse);
        power.dismiss();
        await tester.pumpAndSettle();
        expect(noticeUp(tester, AppNoticeId.monitorRestore), isTrue);
        power.open(_named);
        await tester.pumpAndSettle();
        monitor.projectFromRepository();
        await tester.pumpAndSettle();
        power.dismiss();
        await tester.pumpAndSettle();
        expect(noticeUp(tester, AppNoticeId.monitorRestore), isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));
      },
    );

    for (final malformed in [false, true]) {
      testWidgets(
        'Record length startup recovery stays reachable; malformed=$malformed',
        (tester) async {
          final store = _LengthStore()..refuseNextRead = !malformed;
          store.values.addAll({
            'looper.mode': LooperMode.free.code,
            'looper.default_length_bars': 4,
            'tempo.length_preset.7': malformed ? 65 : 0,
          });
          final before = Map<String, Object>.of(store.values);
          settings = SettingsRepository(store: store);
          await pumpApp(tester, NoopMainScreenLink());
          final context = tester.element(find.byType(TracksView));
          final length = context.read<RecordOptionsCubit>();
          expect(length.state.options.recordLengthReady, isFalse);
          expect(
            noticeTitles(tester),
            contains('Record length needs recovery'),
          );
          await tester.pump(const Duration(seconds: 6));
          expect(
            noticeTitles(tester),
            contains('Record length needs recovery'),
          );
          expect(retryUp(tester), isTrue);
          await tapRetry(tester);
          await tester.pumpAndSettle();
          expect(length.state.options.recordLengthReady, isTrue);
          expect(
            noticeTitles(tester),
            isNot(contains('Record length needs recovery')),
          );
          if (malformed) {
            // Retry removes only the unreadable key, then restores the rest.
            expect(store.values.containsKey('tempo.length_preset.7'), isFalse);
            before.remove('tempo.length_preset.7');
            for (final entry in before.entries) {
              expect(store.values[entry.key], entry.value);
            }
            expect(length.state.options.defaultLengthBars, 4);
            expect(repository.trackLengthPresetOverrides, isEmpty);
          } else {
            expect(_withoutBootWrites(store.values), before);
            expect(
              noticeTitles(tester),
              isNot(contains('Record length needs recovery')),
            );
            expect(length.state.options.defaultLengthBars, 4);
            expect(length.state.options.trackLengthPresetOverrides, {7: 0});
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 100));
        },
      );
    }

    for (final malformed in [false, true]) {
      testWidgets(
        'Record timing startup recovery is reachable; malformed=$malformed',
        (tester) async {
          final store = _TimingStore()..refuseNextRead = !malformed;
          store.values.addAll({
            'looper.quantize': true,
            'tempo.quantize_div': 3,
            'track_record_timing.7': malformed ? 7 : 0,
          });
          final before = Map<String, Object>.of(store.values);
          settings = SettingsRepository(store: store);
          await pumpApp(tester, NoopMainScreenLink());
          final context = tester.element(find.byType(TracksView));
          final timing = context.read<RecordTimingCubit>();
          expect(timing.state.recordTimingReady, isFalse);
          expect(
            noticeTitles(tester),
            contains('Record timing needs recovery'),
          );
          await tester.pump(const Duration(seconds: 6));
          expect(
            noticeTitles(tester),
            contains('Record timing needs recovery'),
          );
          await tapRetry(tester);
          await tester.pumpAndSettle();
          expect(timing.state.recordTimingReady, isTrue);
          expect(
            noticeTitles(tester),
            isNot(contains('Record timing needs recovery')),
          );
          if (malformed) {
            // Retry removes only the unreadable key; the rest survive.
            expect(store.values.containsKey('track_record_timing.7'), isFalse);
            before.remove('track_record_timing.7');
            for (final entry in before.entries) {
              expect(store.values[entry.key], entry.value);
            }
            expect(timing.state.defaultTiming, RecordTiming.quarter);
            expect(repository.trackRecordTimingOverrides, isEmpty);
          } else {
            expect(_withoutBootWrites(store.values), before);
            expect(
              noticeTitles(tester),
              isNot(contains('Record timing needs recovery')),
            );
            expect(timing.state.defaultTiming, RecordTiming.quarter);
            expect(timing.state.trackOverrides, {7: RecordTiming.immediately});
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 100));
        },
      );
    }

    for (final malformed in [false, true]) {
      testWidgets('recording-start startup recovery remains actionable; '
          'malformed=$malformed', (tester) async {
        final store = _RecordStartStore()..refuseNextRead = !malformed;
        store.values['tempo.count_in_bars'] = malformed ? 3 : 4;
        store.values['looper.auto_record'] = false;
        final before = Map<String, Object>.of(store.values);
        settings = SettingsRepository(store: store);
        await pumpApp(tester, NoopMainScreenLink());
        final tempo = tester
            .element(find.byType(TracksView))
            .read<TempoCubit>();
        expect(tempo.state.recordStartSnapshot, isNull);
        expect(
          noticeTitles(tester),
          contains('Recording start needs recovery'),
        );
        await tester.pump(const Duration(seconds: 6));
        expect(
          noticeTitles(tester),
          contains('Recording start needs recovery'),
        );
        await tapRetry(tester);
        await tester.pumpAndSettle();
        // A transient read reads cleanly on Retry; a pair that stays
        // unreadable is repaired to (0, false).
        expect(tempo.state.recordStartReady, isTrue);
        expect(
          _withoutBootWrites(store.values),
          malformed
              ? {'tempo.count_in_bars': 0, 'looper.auto_record': false}
              : before,
        );
        expect(
          tempo.state.recordStartSnapshot?.settings.countInBars,
          malformed ? 0 : 4,
        );
        expect(tempo.state.recordStartSnapshot?.settings.soundStart, isFalse);
        expect(
          noticeTitles(tester),
          isNot(contains('Recording start needs recovery')),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));
      });
    }

    testWidgets('Hear click Retry preserves independent recording recovery', (
      tester,
    ) async {
      final store = FakeKeyValueStore();
      store.values['tempo.click_mode'] = 4;
      store.values['tempo.count_in_bars'] = 3;
      settings = SettingsRepository(store: store);
      await pumpApp(tester, NoopMainScreenLink());
      final tempo = tester.element(find.byType(TracksView)).read<TempoCubit>();
      expect(noticeSaid(AppNoticeId.clickModeSettings), isTrue);
      expect(noticeSaid(AppNoticeId.recordStartSettings), isTrue);

      store.values['tempo.click_mode'] = 0;
      await tapRetry(tester, AppNoticeId.clickModeSettings);
      await tester.pumpAndSettle();
      expect(tempo.state.clickModeReady, isTrue);
      expect(tempo.state.recordStartReady, isFalse);
      expect(noticeUp(tester, AppNoticeId.clickModeSettings), isFalse);
      expect(noticeSaid(AppNoticeId.recordStartSettings), isTrue);
      expect(noticeTitles(tester), contains('Recording start needs recovery'));

      store.values['tempo.count_in_bars'] = 2;
      await tapRetry(tester, AppNoticeId.recordStartSettings);
      await tester.pumpAndSettle();
      expect(tempo.state.recordStartReady, isTrue);
      expect(noticeUp(tester, AppNoticeId.recordStartSettings), isFalse);
    });

    for (final customName in [false, true]) {
      testWidgets(
        'Sound without input identifies its track; named=$customName',
        (tester) async {
          final store = FakeKeyValueStore();
          store.values['tempo.count_in_bars'] = 0;
          store.values['looper.auto_record'] = true;
          settings = SettingsRepository(store: store);
          await pumpApp(tester, NoopMainScreenLink());
          final context = tester.element(find.byType(TracksView));
          if (customName) {
            unawaited(context.read<TracksCubit>().rename(3, 'Harmony'));
            await tester.pumpAndSettle();
          }
          expect(
            context.read<TempoCubit>().state.confirmedRecordStart?.soundStart,
            isTrue,
          );
          final initialCalls = engine.recordCalls;
          expect(repository.record(channel: 3), EngineResult.invalid);
          await tester.pumpAndSettle();
          // Said on the track it was pressed for, whose card names it.
          expect(noticeTracks(AppNoticeId.recordingInputRequired), [3]);
          expect(saidTitles, contains('Choose recording inputs'));
          expect(find.text(customName ? 'Harmony' : 'TRACK 4'), findsWidgets);
          expect(engine.recordCalls, initialCalls);
          expect(engine.lastRecordImage, isNull);
          expect(engine.pendingImages, isEmpty);
          await tester.pump(const Duration(seconds: 6));
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );
    }

    testWidgets("a take that records its Post effects in, since they don't "
        'fit live, says so on its track (#1713)', (tester) async {
      repository = LooperRepository(
        engine: engine,
        ticker: const Stream<void>.empty(),
      );
      addTearDown(repository.dispose);
      await pumpApp(tester, NoopMainScreenLink());
      repository.startEngine(const EngineConfig());
      final rack = [
        for (final type in [
          TrackEffectType.dualOctaver,
          TrackEffectType.ampCab,
          TrackEffectType.roomVerb,
        ])
          BuiltInEffect(type: type),
      ];
      // Room for the input's chain, not for the take's Post copy beside it.
      expect(
        repository.setMonitorEffects(
          input: 0,
          effects: [for (var i = 0; i < 3; i++) ...rack],
        ),
        EngineResult.ok,
      );
      expect(repository.record(), EngineResult.ok);
      // The take lands on the next projection (any write), and says so
      // then, once it holds its image.
      repository.setVolume(.5, channel: 5);
      await tester.pumpAndSettle();
      expect(noticeTracks(AppNoticeId.fxTakePrinted), [0]);
      expect(
        saidTitles,
        contains("This take's Post effects are recorded into it"),
      );
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('the app hands the session catalogue to the Sessions face, '
        'which asks for it on entry (#1910)', (tester) async {
      _console(tester);
      final bundles = _NoticeSessionRepository();
      bundles.readRelease.complete();
      sessionRepository = bundles;
      repository.startEngine(const EngineConfig());
      await pumpApp(tester, NoopMainScreenLink());
      final context = tester.element(find.byType(TracksView));
      final control = context.read<ControlCubit>();
      expect(control.state.sessionCatalogue.sessions, isEmpty);

      control.setMode(InteractionMode.sessions);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('foot_sessions_view')), findsOneWidget);
      expect(
        [for (final s in control.state.sessionCatalogue.sessions) s.id],
        ['Replacement'],
      );
      expect(find.text('Replacement'), findsOneWidget);
    });

    testWidgets('a Record press on a reversed track says overdub is '
        'unavailable', (tester) async {
      engine = _ReversedEngine();
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        tracks: [
          const le.TrackSnapshot(
            state: le.TrackState.overdubbing,
            volume: 1,
            muted: false,
            lengthFrames: 48000,
            undoDepth: 0,
            rms: 0,
            peak: 0,
            reversed: true,
          ),
          for (var channel = 1; channel < 8; channel++)
            const le.TrackSnapshot.empty(),
        ],
      );
      repository = LooperRepository(
        engine: engine,
        ticker: const Stream<void>.empty(),
      );
      addTearDown(repository.dispose);
      await pumpApp(tester, NoopMainScreenLink());
      expect(repository.record(), EngineResult.reversed);
      await tester.pumpAndSettle();
      expect(noticeTracks(AppNoticeId.overdubRefused), [0]);
      expect(
        saidTitles,
        contains('Overdub is unavailable while the track is reversed'),
      );
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('a damaged signal is said once, on the outputs by their own '
        'names (SEG-73)', (tester) async {
      final ticks = StreamController<void>.broadcast(sync: true);
      addTearDown(ticks.close);
      void counts(int first, int second) =>
          engine.nextSnapshot = engine.nextSnapshot.copyWith(
            outputChannels: 4,
            outputBusCount: 2,
            isRunning: true,
            devicePresent: true,
            outputFaultCounts: [first, second],
          );
      repository = LooperRepository(engine: engine, ticker: ticks.stream);
      addTearDown(repository.dispose);
      expect(repository.startEngine(const EngineConfig()).isOk, isTrue);
      counts(0, 0);
      await pumpApp(tester, NoopMainScreenLink());
      ticks.add(null);
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(TracksView));
      unawaited(context.read<OutputsCubit>().rename(1, 'Phones'));
      await tester.pumpAndSettle();
      expect(context.read<OutputsCubit>().state.names[1], 'Phones');
      // The Power screen holds it, and it is said when that goes.
      noticesOf(tester).setHeld(held: true);
      for (var i = 1; i <= 3; i++) {
        counts(i, i);
        ticks.add(null);
        await tester.pump();
      }
      expect(noticeUp(tester, AppNoticeId.outputFault), isFalse);
      noticesOf(tester).setHeld(held: false);
      await tester.pump();
      expect(saidTitles.where((title) => title.startsWith('Damaged')), [
        'Damaged signal on Outputs 1–2 and Phones',
      ]);
      // A name that loads late corrects the warning that is up.
      unawaited(context.read<OutputsCubit>().rename(0, 'Main'));
      await tester.pump();
      expect(noticeTitles(tester), ['Damaged signal on Main and Phones']);
      // The same device in a new engine lifetime: it is not said again.
      final said = saidTitles.length;
      expect(repository.startEngine(const EngineConfig()).isOk, isTrue);
      ticks.add(null);
      await tester.pump();
      counts(4, 4);
      ticks.add(null);
      await tester.pump();
      expect(saidTitles, hasLength(said));
      // Another device takes the warning down and ends the run, so its own
      // first fault is said.
      engine.runningDeviceName = 'Other Device';
      ticks.add(null);
      await tester.pump();
      expect(noticeUp(tester, AppNoticeId.outputFault), isFalse);
      counts(5, 4);
      ticks.add(null);
      await tester.pump();
      expect(saidTitles.last, 'Damaged signal on Outputs 1–2');
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('an Undo or Redo of a length edit that did nothing says so, '
        'in any mode (#1168)', (tester) async {
      final ticks = StreamController<void>.broadcast(sync: true);
      addTearDown(ticks.close);
      le.EngineSnapshot rig(int refusals) => engine.nextSnapshot.copyWith(
        tracks: [
          le.TrackSnapshot(
            state: le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 48000,
            undoDepth: 1,
            rms: 0,
            peak: 0,
            lengthHistoryRefusals: refusals,
          ),
          for (var channel = 1; channel < 8; channel++)
            const le.TrackSnapshot.empty(),
        ],
      );
      engine.nextSnapshot = rig(0);
      repository = LooperRepository(engine: engine, ticker: ticks.stream);
      addTearDown(repository.dispose);
      await pumpApp(tester, NoopMainScreenLink());
      ticks.add(null);
      await tester.pump();
      expect(noticeUp(tester, AppNoticeId.lengthHistoryRefused), isFalse);
      engine.nextSnapshot = rig(1);
      ticks.add(null);
      await tester.pumpAndSettle();
      expect(noticeTracks(AppNoticeId.lengthHistoryRefused), [0]);
      expect(
        saidTitles,
        contains('The length change was not undone or redone'),
      );
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    for (final undoKeepsPress in [true, false]) {
      testWidgets('a first loop trimmed to its beat says so on its track, '
          '${undoKeepsPress ? 'with' : 'without'} the Undo line '
          '(SEG-226)', (tester) async {
        final ticks = StreamController<void>.broadcast(sync: true);
        addTearDown(ticks.close);
        le.EngineSnapshot rig(int snaps) => engine.nextSnapshot.copyWith(
          tracks: [
            le.TrackSnapshot(
              state: le.TrackState.playing,
              volume: 1,
              muted: false,
              lengthFrames: 48000,
              undoDepth: 1,
              rms: 0,
              peak: 0,
              takeSnaps: snaps,
              takeSnapUndos: undoKeepsPress ? snaps : 0,
            ),
            for (var channel = 1; channel < 8; channel++)
              const le.TrackSnapshot.empty(),
          ],
        );
        engine.nextSnapshot = rig(0);
        repository = LooperRepository(engine: engine, ticker: ticks.stream);
        addTearDown(repository.dispose);
        await pumpApp(tester, NoopMainScreenLink());
        ticks.add(null);
        await tester.pump();
        expect(noticeUp(tester, AppNoticeId.autoLoopDetected), isFalse);
        engine.nextSnapshot = rig(1);
        ticks.add(null);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(noticeTracks(AppNoticeId.autoLoopDetected), [0]);
        expect(find.text('Loop trimmed to the beat'), findsOneWidget);
        expect(
          find.text('Undo keeps your press'),
          undoKeepsPress ? findsOneWidget : findsNothing,
        );
        await tester.pump(const Duration(seconds: 6));
        expect(noticeUp(tester, AppNoticeId.autoLoopDetected), isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    }

    testWidgets('a tapped tempo the audio thread refused says it is too '
        'slow, and a tap refused at once says why (SEG-293)', (tester) async {
      final ticks = StreamController<void>.broadcast(sync: true);
      addTearDown(ticks.close);
      repository = LooperRepository(engine: engine, ticker: ticks.stream);
      addTearDown(repository.dispose);
      await pumpApp(tester, NoopMainScreenLink());
      ticks.add(null);
      await tester.pump();
      expect(noticeUp(tester, AppNoticeId.tempoRefused), isFalse);
      engine.nextSnapshot = engine.nextSnapshot.copyWith(tapTempoRefusals: 1);
      ticks.add(null);
      await tester.pumpAndSettle();
      expect(noticeUp(tester, AppNoticeId.tempoRefused), isTrue);
      expect(saidTitles.last, 'Too slow: the loops would be too long.');
      for (final (result, title) in [
        (le.EngineResult.notRunning, 'Start the audio interface first.'),
        (le.EngineResult.invalid, 'Tempo not changed'),
      ]) {
        engine.tapTempoResult = result;
        repository.tapTempo();
        await tester.pumpAndSettle();
        expect(saidTitles.last, title);
      }
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets("the stage's MIDI clock readout leads to Clock & sync, and a "
        'lost clock is said', (tester) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ticks = StreamController<void>.broadcast(sync: true);
      addTearDown(ticks.close);
      repository = LooperRepository(engine: engine, ticker: ticks.stream);
      addTearDown(repository.dispose);
      await pumpApp(tester, NoopMainScreenLink());
      await tester.pumpAndSettle();
      void clock(le.ClockState state, {int losses = 0}) {
        engine.simulatedClock = le.ClockSyncSnapshot(
          state: state,
          applied: engine.simulatedClock.applied,
          receipt: engine.simulatedClock.receipt,
          losses: losses,
        );
        ticks.add(null);
      }

      // This rig has a message up, which the readout makes way for.
      final notices = tester
          .element(find.byType(TracksView))
          .read<NoticesCubit>();
      if (notices.state.banner case final banner?) {
        notices.clear(banner.notice.id);
      }
      clock(le.ClockState.synced);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('stage_band_clock_state')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('midi_sync_page')), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      clock(le.ClockState.lost, losses: 1);
      await tester.pump();
      expect(noticeSaid(AppNoticeId.midiClockLost), isTrue);
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      // The readout has made way, for the encoder too.
      expect(
        tester
            .widget<ExcludeFocus>(
              find
                  .ancestor(
                    of: find.byKey(const Key('stage_band_clock')),
                    matching: find.byType(ExcludeFocus),
                  )
                  .first,
            )
            .excluding,
        isTrue,
      );
      await tester.pump(const Duration(seconds: 12));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    for (final blockedKey in ['tempo.count_in_bars', 'looper.auto_record']) {
      testWidgets('power off waits for complete start pair: $blockedKey', (
        tester,
      ) async {
        final store = _RecordStartStore()..blockedKey = blockedKey;
        settings = SettingsRepository(store: store);
        var haltCalls = 0;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => haltCalls++,
        );
        final context = tester.element(find.byType(TracksView));
        final tempo = context.read<TempoCubit>();
        final power = context.read<PowerCubit>();
        expect(tempo.state.confirmedRecordStart?.countInBars, 1);
        expect(tempo.state.confirmedRecordStart?.soundStart, isFalse);
        store.pendingWrite = Completer<void>();
        unawaited(tempo.setSoundStart(enabled: true));
        await tester.pump();
        expect(store.writeEntered, isTrue);
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pump(const Duration(milliseconds: 100));
        expect(power.state.phase, PowerPhase.saving);
        expect(haltCalls, 0);
        expect(tempo.state.confirmedRecordStart?.countInBars, 1);
        expect(tempo.state.confirmedRecordStart?.soundStart, isFalse);
        store.pendingWrite!.complete();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        expect(haltCalls, 1);
        expect(store.values['tempo.count_in_bars'], 0);
        expect(store.values['looper.auto_record'], isTrue);
        expect(
          context.read<TempoSettings>().recordStartOwner.durable.countInBars,
          0,
        );
        expect(
          context.read<TempoSettings>().recordStartOwner.durable.soundStart,
          isTrue,
        );
      });
    }

    for (final retry in [false, true]) {
      testWidgets('uncertain start pair keeps power on; retry=$retry', (
        tester,
      ) async {
        final store = _RecordStartStore();
        settings = SettingsRepository(store: store);
        var haltCalls = 0;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => haltCalls++,
        );
        final context = tester.element(find.byType(TracksView));
        final tempo = context.read<TempoCubit>();
        final power = context.read<PowerCubit>();
        store.refuseWrite = true;
        unawaited(tempo.setSoundStart(enabled: true));
        await tester.pumpAndSettle();
        expect(tempo.state.confirmedRecordStart?.countInBars, 1);
        expect(tempo.state.confirmedRecordStart?.soundStart, isFalse);
        expect(tempo.state.recordStartSnapshot, isNull);
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.saveFailed);
        expect(haltCalls, 0);
        expect(noticeUp(tester, AppNoticeId.recordStartSettings), isFalse);
        store.refuseWrite = false;
        await tester.tap(
          find.byKey(Key(retry ? 'power_retry' : 'power_stay_on')),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        expect(haltCalls, retry ? 1 : 0);
        if (!retry) {
          expect(
            noticeTitles(tester),
            contains('Recording start needs recovery'),
          );
          expect(tempo.state.recordStartSnapshot, isNull);
          await tapRetry(tester);
          await tester.pumpAndSettle();
          expect(
            noticeTitles(tester),
            isNot(contains('Recording start needs recovery')),
          );
        }
        expect(store.values.containsKey('tempo.count_in_bars'), isFalse);
        expect(store.values.containsKey('looper.auto_record'), isFalse);
        expect(
          context.read<TempoSettings>().recordStartOwner.durable.countInBars,
          1,
        );
        expect(
          context.read<TempoSettings>().recordStartOwner.durable.soundStart,
          isFalse,
        );
      });
    }

    testWidgets('compensated start refusal permits normal shutdown', (
      tester,
    ) async {
      final store = FakeKeyValueStore();
      settings = SettingsRepository(store: store);
      var haltCalls = 0;
      await pumpApp(
        tester,
        NoopMainScreenLink(),
        powerOff: () async => haltCalls++,
      );
      repository.startEngine(const EngineConfig());
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(TracksView));
      final tempo = context.read<TempoCubit>();
      final power = context.read<PowerCubit>();
      engine.recordStartResult = le.EngineResult.invalid;
      bool? accepted;
      unawaited(
        context
            .read<TempoSettings>()
            .recordStartControl
            .setCountInBars(4)
            .then((v) => accepted = v.isOk),
      );
      await tester.pumpAndSettle();
      expect(accepted, isFalse);
      expect(tempo.state.recordStartSnapshot?.settings.countInBars, 1);
      expect(store.values.containsKey('tempo.count_in_bars'), isFalse);
      expect(store.values.containsKey('looper.auto_record'), isFalse);
      expect(repository.recordStartRecoveryRequired, isFalse);
      power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await tester.pumpAndSettle();
      expect(power.state.phase, PowerPhase.goodbye);
      await tester.pump(const Duration(seconds: 6));
      expect(haltCalls, 1);
    });

    for (final malformed in [false, true]) {
      testWidgets(
        'Hear click startup recovery remains actionable; malformed=$malformed',
        (tester) async {
          final store = _ClickModeStore()..refuseNextRead = !malformed;
          store.values['tempo.click_mode'] = malformed ? 4 : 0;
          final before = Map<String, Object>.of(store.values);
          settings = SettingsRepository(store: store);
          await pumpApp(tester, NoopMainScreenLink());
          final tempo = tester
              .element(find.byType(TracksView))
              .read<TempoCubit>();
          expect(tempo.state.clickModeSnapshot, isNull);
          expect(noticeTitles(tester), contains('Hear click needs attention'));
          await tester.pump(const Duration(seconds: 6));
          expect(noticeTitles(tester), contains('Hear click needs attention'));
          await tapRetry(tester);
          await tester.pumpAndSettle();
          // A transient read reads cleanly on Retry; malformed data that
          // stays unreadable is repaired to Off.
          expect(tempo.state.clickModeReady, isTrue);
          expect(
            _withoutBootWrites(store.values),
            before..['tempo.click_mode'] = 0,
          );
          expect(tempo.state.clickModeSnapshot?.mode, ClickMode.off);
          expect(
            noticeTitles(tester),
            isNot(contains('Hear click needs attention')),
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 100));
        },
      );
    }

    testWidgets('power off waits for ordinary Hear click persistence', (
      tester,
    ) async {
      final store = _ClickModeStore();
      settings = SettingsRepository(store: store);
      var haltCalls = 0;
      await pumpApp(
        tester,
        NoopMainScreenLink(),
        powerOff: () async => haltCalls++,
      );
      final context = tester.element(find.byType(TracksView));
      final tempo = context.read<TempoCubit>();
      final power = context.read<PowerCubit>();
      expect(tempo.state.clickModeSnapshot?.mode, ClickMode.recFirst);
      store.pendingWrite = Completer<void>();
      unawaited(tempo.setClickMode(ClickMode.playRec));
      await tester.pump();
      expect(store.writeEntered, isTrue);
      power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await tester.pump(const Duration(milliseconds: 100));
      expect(power.state.phase, PowerPhase.saving);
      expect(haltCalls, 0);
      expect(tempo.state.clickMode, ClickMode.recFirst);
      store.pendingWrite!.complete();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
      expect(haltCalls, 1);
      expect(store.values['tempo.click_mode'], 3);
      expect(
        context.read<TempoSettings>().clickModeOwner.durable,
        ClickMode.playRec,
      );
    });

    for (final retry in [false, true]) {
      testWidgets('uncertain Hear click keeps power on; retry=$retry', (
        tester,
      ) async {
        final store = _ClickModeStore();
        settings = SettingsRepository(store: store);
        var haltCalls = 0;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => haltCalls++,
        );
        final context = tester.element(find.byType(TracksView));
        final tempo = context.read<TempoCubit>();
        final power = context.read<PowerCubit>();
        store.refuseWrite = true;
        unawaited(tempo.setClickMode(ClickMode.playRec));
        await tester.pumpAndSettle();
        expect(tempo.state.clickMode, ClickMode.recFirst);
        expect(tempo.state.clickModeSnapshot, isNull);
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.saveFailed);
        expect(haltCalls, 0);
        expect(noticeUp(tester, AppNoticeId.clickModeSettings), isFalse);
        store.refuseWrite = false;
        await tester.tap(
          find.byKey(Key(retry ? 'power_retry' : 'power_stay_on')),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        expect(haltCalls, retry ? 1 : 0);
        if (!retry) {
          expect(noticeTitles(tester), contains('Hear click needs attention'));
          expect(tempo.state.clickModeSnapshot, isNull);
          await tapRetry(tester);
          await tester.pumpAndSettle();
          expect(
            noticeTitles(tester),
            isNot(contains('Hear click needs attention')),
          );
        }
        expect(store.values.containsKey('tempo.click_mode'), isFalse);
        expect(
          context.read<TempoSettings>().clickModeOwner.durable,
          ClickMode.recFirst,
        );
      });
    }

    // Decay, Fade, the backing mix and click pan have no native receipt, and
    // the instruments apply through their repository (no owed value), so
    // nothing can owe a value a restart lands.
    for (final key in OwnedSetting.values.where(
      (key) => !const {
        OwnedSetting.decay,
        OwnedSetting.fade,
        OwnedSetting.backingMix,
        OwnedSetting.clickPan,
        OwnedSetting.instruments,
      }.contains(key),
    )) {
      testWidgets(
        'a restart that lands the owed value clears its recovery notice; '
        '${key.name}',
        (tester) async {
          settings = SettingsRepository(store: FakeKeyValueStore());
          await pumpApp(tester, NoopMainScreenLink());
          repository.startEngine(const EngineConfig());
          await tester.pump(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();
          final tempo = tester
              .element(find.byType(TracksView))
              .read<TempoSettings>();
          // The playback owners are the App's own. Their view forwards to
          // them, and its state carries each one's readiness.
          final playback = tester
              .element(find.byType(TracksView))
              .read<PlaybackOptionsCubit>();
          final record = tester
              .element(find.byType(TracksView))
              .read<RecordSettings>();
          final timing = tester
              .element(find.byType(TracksView))
              .read<RecordTimingSettings>();
          final (toast, ready) = switch (key) {
            OwnedSetting.clickVolume => (
              AppNoticeId.clickSettings,
              () => tempo.clickVolumeOwner.ready,
            ),
            OwnedSetting.hearClick => (
              AppNoticeId.clickModeSettings,
              () => tempo.clickModeOwner.ready,
            ),
            OwnedSetting.recordStart => (
              AppNoticeId.recordStartSettings,
              () => tempo.recordStartOwner.ready,
            ),
            OwnedSetting.oneShot => (
              AppNoticeId.oneShotSettings,
              () => playback.state.oneShotReady,
            ),
            OwnedSetting.recordLength => (
              AppNoticeId.recordLengthSettings,
              () => record.owner.ready,
            ),
            OwnedSetting.recordTiming => (
              AppNoticeId.recordTimingSettings,
              () => timing.owner.ready,
            ),
            // Follow tempo, Pitch and Quantize read as null until their owner
            // is ready.
            OwnedSetting.followTempo => (
              AppNoticeId.followTempoSettings,
              () => playback.state.followTempo != null,
            ),
            OwnedSetting.pitchMode => (
              AppNoticeId.pitchModeSettings,
              () => playback.state.pitchMode != null,
            ),
            OwnedSetting.loopQuantize => (
              AppNoticeId.loopQuantizeSettings,
              () => playback.state.loopQuantize != null,
            ),
            OwnedSetting.decay ||
            OwnedSetting.fade ||
            OwnedSetting.backingMix ||
            OwnedSetting.clickPan ||
            OwnedSetting.instruments => throw StateError('No receipt'),
          };
          engine
            ..publishClickCommands = key != OwnedSetting.clickVolume
            ..publishClickModeCommands = key != OwnedSetting.hearClick
            ..publishRecordStartCommands = key != OwnedSetting.recordStart
            // The Audio & tempo vectors settle on request results (#1179).
            ..settingResult =
                key == OwnedSetting.followTempo ||
                    key == OwnedSetting.pitchMode ||
                    key == OwnedSetting.loopQuantize
                ? le.EngineResult.invalid
                : le.EngineResult.ok
            ..commandsAreSettled = false;
          unawaited(switch (key) {
            OwnedSetting.clickVolume => tempo.clickVolumeOwner.set(1.5),
            OwnedSetting.hearClick => tempo.clickModeOwner.set(
              ClickMode.playRec,
            ),
            OwnedSetting.recordStart => tempo.recordStartControl.setCountInBars(
              2,
            ),
            OwnedSetting.oneShot => playback.setTrackOneShot(
              channel: 2,
              oneShot: true,
            ),
            OwnedSetting.recordLength => record.setDefaultLengthBars(4),
            OwnedSetting.recordTiming => timing.setTiming(RecordTiming.quarter),
            OwnedSetting.followTempo => playback.setFollowTempo(
              follow: false,
              channel: 2,
            ),
            OwnedSetting.pitchMode => playback.setPitchMode(
              mode: PitchMode.followsSpeed,
              channel: 2,
            ),
            OwnedSetting.loopQuantize => playback.setLoopQuantize(
              value: const LoopQuantize(LoopQuantizeNote.eighth),
              channel: 2,
            ),
            OwnedSetting.decay ||
            OwnedSetting.fade ||
            OwnedSetting.backingMix ||
            OwnedSetting.clickPan ||
            OwnedSetting.instruments => throw StateError('No receipt'),
          });
          await tester.pump(const Duration(milliseconds: 600));
          await tester.pump();
          expect(noticeUp(tester, toast), isTrue);
          expect(ready(), isFalse);
          repository.stopEngine();
          engine
            ..publishClickCommands = true
            ..publishClickModeCommands = true
            ..publishRecordStartCommands = true
            ..settingResult = le.EngineResult.ok
            ..commandsAreSettled = true;
          repository.startEngine(const EngineConfig());
          await tester.pump(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();
          expect(ready(), isTrue);
          expect(noticeUp(tester, toast), isFalse);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 600));
        },
      );
    }

    testWidgets('compensated Hear click refusal permits normal shutdown', (
      tester,
    ) async {
      final rejectingEngine = _RefusingClickModeEngine();
      engine = rejectingEngine;
      repository = LooperRepository(
        engine: engine,
        ticker: const Stream<void>.empty(),
      );
      final store = FakeKeyValueStore();
      settings = SettingsRepository(store: store);
      var haltCalls = 0;
      await pumpApp(
        tester,
        NoopMainScreenLink(),
        powerOff: () async => haltCalls++,
      );
      repository.startEngine(const EngineConfig());
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(TracksView));
      final tempo = context.read<TempoCubit>();
      final power = context.read<PowerCubit>();
      rejectingEngine.refuseMode = true;
      bool? accepted;
      unawaited(
        context
            .read<TempoSettings>()
            .clickModeOwner
            .set(ClickMode.rec)
            .then((v) => accepted = v.isOk),
      );
      await tester.pumpAndSettle();
      expect(accepted, isFalse);
      expect(tempo.state.clickModeSnapshot?.mode, ClickMode.recFirst);
      expect(store.values.containsKey('tempo.click_mode'), isFalse);
      expect(repository.clickModeRecoveryRequired, isFalse);
      power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await tester.pumpAndSettle();
      expect(power.state.phase, PowerPhase.goodbye);
      await tester.pump(const Duration(seconds: 6));
      expect(haltCalls, 1);
    });

    for (final releasedBeforeShutdown in [false, true]) {
      testWidgets(
        'owed click release blocks power off; prior=$releasedBeforeShutdown',
        (tester) async {
          final rejectingEngine = _RefusingClickModeEngine();
          engine = rejectingEngine;
          repository = LooperRepository(
            engine: engine,
            ticker: const Stream<void>.empty(),
          );
          final store = FakeKeyValueStore();
          settings = SettingsRepository(store: store);
          final midi = _ShutdownMidi(settings);
          midiDeviceRepository = midi;
          addTearDown(() => unawaited(midi.dispose()));
          var haltCalls = 0;
          await pumpApp(
            tester,
            NoopMainScreenLink(),
            powerOff: () async => haltCalls++,
          );
          repository.startEngine(const EngineConfig());
          await tester.pumpAndSettle();
          final context = tester.element(find.byType(TracksView));
          final control = context.read<ControlCubit>();
          final tempo = context.read<TempoCubit>();
          final power = context.read<PowerCubit>();
          final editor = Object();
          control.beginMidiEdit(device: 'shutdown-test', owner: editor);
          MidiSaveResult? saved;
          final beforeSave = engine.clickModeRequests.length;
          unawaited(
            control
                .saveMidiMapping(
                  MidiMapping(
                    id: 'held-click-mode-shutdown',
                    source: MidiSource(
                      device: 'shutdown-test',
                      kind: ControllerSourceKind.midiCc,
                      number: 21,
                    ),
                    behavior: MidiBehavior.momentary,
                    controls: [
                      MidiParameterControl(
                        key: '{"ctl":"clickMode"}',
                        low: 0,
                        high: 1,
                      ),
                    ],
                  ),
                  owner: editor,
                  create: true,
                )
                .then((result) => saved = result),
          );
          await tester.pumpAndSettle();
          expect(saved?.saved, isTrue);
          expect(engine.clickModeRequests.length, beforeSave);
          control.endMidiEdit(editor);
          midi.push(127);
          await tester.pumpAndSettle();
          expect(tempo.state.clickModeSnapshot?.mode, ClickMode.playRec);
          expect(
            context.read<TempoSettings>().clickModeOwner.durable,
            ClickMode.off,
          );
          rejectingEngine.refuseMode = true;
          if (releasedBeforeShutdown) {
            midi.push(0);
            await tester.pumpAndSettle();
            expect(noticeSaid(AppNoticeId.clickModeSettings), isTrue);
            expect(tempo.state.clickMode, ClickMode.playRec);
          }
          final stopCalls = engine.stopCalls;
          power
            ..open(_named)
            ..shutDown(_named, save: () async {});
          await tester.pumpAndSettle();
          expect(power.state.phase, PowerPhase.saveFailed);
          expect(haltCalls, 0);
          expect(engine.stopCalls, stopCalls);
          expect(tempo.state.clickMode, ClickMode.playRec);
          expect(store.values['tempo.click_mode'], 0);
          expect(noticeUp(tester, AppNoticeId.clickModeSettings), isFalse);
          expect(
            find.byKey(const Key('power_retry')).hitTestable(),
            findsOneWidget,
          );
          final commandsBeforeLateInput = engine.clickModeRequests.length;
          midi.push(127);
          await tester.pumpAndSettle();
          expect(engine.clickModeRequests.length, commandsBeforeLateInput);
          rejectingEngine.refuseMode = false;
          await tester.tap(find.byKey(const Key('power_retry')));
          await tester.pumpAndSettle();
          expect(tempo.state.clickMode, ClickMode.off);
          expect(power.state.phase, PowerPhase.goodbye);
          await tester.pump(const Duration(seconds: 6));
          expect(haltCalls, 1);
        },
      );
    }

    for (final channel in <int?>[null, 7]) {
      testWidgets('power off waits for ordinary Record timing at $channel', (
        tester,
      ) async {
        final store = _TimingStore();
        settings = SettingsRepository(store: store);
        var halted = false;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => halted = true,
        );
        final context = tester.element(find.byType(TracksView));
        final timing = context.read<RecordTimingCubit>();
        final power = context.read<PowerCubit>();
        store.pendingWrite = Completer<void>();
        if (channel == null) {
          unawaited(timing.setTiming(RecordTiming.half));
        } else {
          unawaited(
            timing.setTrackTiming(
              channel: channel,
              timing: RecordTiming.eighth,
            ),
          );
        }
        await tester.pump();
        expect(store.writeEntered, isTrue);
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pump(const Duration(milliseconds: 100));
        expect(power.state.phase, PowerPhase.saving);
        expect(halted, isFalse);
        store.pendingWrite!.complete();
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        expect(halted, isTrue);
        if (channel == null) {
          expect(store.values['looper.quantize'], true);
          expect(store.values['tempo.quantize_div'], 2);
        } else {
          expect(store.values['track_record_timing.7'], 5);
        }
      });
    }

    for (final retry in [false, true]) {
      testWidgets('Record timing failure keeps power on; retry=$retry', (
        tester,
      ) async {
        final store = _TimingStore();
        settings = SettingsRepository(store: store);
        var halted = false;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => halted = true,
        );
        final context = tester.element(find.byType(TracksView));
        final timing = context.read<RecordTimingCubit>();
        final power = context.read<PowerCubit>();
        store.refuseWrite = true;
        unawaited(timing.setTiming(RecordTiming.half));
        await tester.pumpAndSettle();
        expect(timing.state.defaultTiming, RecordTiming.immediately);
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.saveFailed);
        expect(halted, isFalse);
        store.refuseWrite = false;
        await tester.tap(
          find.byKey(Key(retry ? 'power_retry' : 'power_stay_on')),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        expect(halted, retry);
        if (!retry) {
          // Staying on reopens input, but cannot prove a failed rollback.
          expect(
            noticeTitles(tester),
            contains('Record timing needs recovery'),
          );
          expect(timing.state.recordTimingReady, isFalse);
          unawaited(timing.setTiming(RecordTiming.half));
          await tester.pumpAndSettle();
          expect(timing.state.defaultTiming, RecordTiming.immediately);
          expect(timing.state.recordTimingReady, isFalse);
          // Explicit timing recovery restores the exact absent checkpoint.
          await tapRetry(tester);
          await tester.pumpAndSettle();
          expect(
            noticeTitles(tester),
            isNot(contains('Record timing needs recovery')),
          );
        }
        expect(store.values.containsKey('looper.quantize'), isFalse);
        expect(store.values.containsKey('tempo.quantize_div'), isFalse);
        if (!retry) {
          unawaited(timing.setTiming(RecordTiming.half));
          await tester.pumpAndSettle();
          expect(timing.state.defaultTiming, RecordTiming.half);
          expect(store.values['tempo.quantize_div'], 2);
        }
      });
    }

    for (final channel in <int?>[null, 7]) {
      testWidgets('power off waits for ordinary Decay at $channel', (
        tester,
      ) async {
        final store = _DecayStore();
        settings = SettingsRepository(store: store);
        var halted = false;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => halted = true,
        );
        final context = tester.element(find.byType(TracksView));
        final decay = context.read<PlaybackOptionsCubit>();
        final power = context.read<PowerCubit>();
        store.pendingWrite = Completer<void>();
        if (channel == null) {
          unawaited(decay.setOverdubDecay(65));
        } else {
          unawaited(decay.setTrackOverdubDecay(channel: channel, percent: 65));
        }
        await tester.pump();
        expect(store.writeEntered, isTrue);
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pump(const Duration(milliseconds: 100));
        expect(power.state.phase, PowerPhase.saving);
        expect(halted, isFalse);
        store.pendingWrite!.complete();
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        expect(halted, isTrue);
        final key = channel == null
            ? 'looper.overdub_decay'
            : 'track_overdub_decay.$channel';
        expect(store.values[key], 65);
      });
    }

    for (final retry in [false, true]) {
      testWidgets('Decay refusal stays on; recovery choice retry=$retry', (
        tester,
      ) async {
        final store = _DecayStore();
        settings = SettingsRepository(store: store);
        var halted = false;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => halted = true,
        );
        final context = tester.element(find.byType(TracksView));
        final decay = context.read<PlaybackOptionsCubit>();
        final power = context.read<PowerCubit>();
        store.refuseWrite = true;
        unawaited(decay.setOverdubDecay(80));
        await tester.pumpAndSettle();
        expect(decay.state.overdubDecay, 0);
        expect(noticeSaid(AppNoticeId.decaySettings), isTrue);
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.saveFailed);
        expect(noticeUp(tester, AppNoticeId.decaySettings), isFalse);
        expect(find.text('Segno is staying on'), findsOneWidget);
        expect(halted, isFalse);
        store.refuseWrite = false;
        await tester.tap(
          find.byKey(Key(retry ? 'power_retry' : 'power_stay_on')),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        expect(halted, retry);
        if (!retry) {
          // The owed rollback keeps Decay unavailable until its own Retry.
          expect(
            noticeTitles(tester),
            contains('Decay settings need recovery'),
          );
          await tapRetry(tester);
          await tester.pumpAndSettle();
          expect(
            noticeTitles(tester),
            isNot(contains('Decay settings need recovery')),
          );
        }
        expect(store.values.containsKey('looper.overdub_decay'), isFalse);
        if (!retry) {
          unawaited(decay.setOverdubDecay(25));
          await tester.pumpAndSettle();
          expect(decay.state.overdubDecay, 25);
          expect(store.values['looper.overdub_decay'], 25);
        }
      });
    }

    for (final decay in [true, false]) {
      testWidgets('compensated ${decay ? 'Decay' : 'Loop/Once'} refusal '
          'permits normal shutdown', (tester) async {
        final decayStore = _DecayStore()..refuseCompensation = false;
        final onceStore = _OneShotStore()..refuseCompensation = false;
        settings = SettingsRepository(store: decay ? decayStore : onceStore);
        var halted = false;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => halted = true,
        );
        final context = tester.element(find.byType(TracksView));
        final options = context.read<PlaybackOptionsCubit>();
        final power = context.read<PowerCubit>();
        decayStore.refuseWrite = true;
        onceStore.refuseWrite = true;
        if (decay) {
          unawaited(options.setOverdubDecay(80));
        } else {
          unawaited(options.setDefaultOneShot(value: true));
        }
        await tester.pumpAndSettle();
        // The write was refused and its rollback landed: nothing is owed.
        expect(options.state.overdubDecay, 0);
        expect(options.state.defaultOneShot, isFalse);
        expect(decayStore.values.containsKey('looper.overdub_decay'), isFalse);
        expect(
          onceStore.values.containsKey('looper.default_one_shot'),
          isFalse,
        );
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.goodbye);
        await tester.pump(const Duration(seconds: 6));
        expect(halted, isTrue);
      });
    }

    testWidgets('power off releases held Decay and rejects later MIDI', (
      tester,
    ) async {
      final store = _DecayStore();
      settings = SettingsRepository(store: store);
      final midi = _ShutdownMidi(settings);
      midiDeviceRepository = midi;
      addTearDown(() => unawaited(midi.dispose()));
      var haltCalls = 0;
      await pumpApp(
        tester,
        NoopMainScreenLink(),
        powerOff: () async => haltCalls++,
      );
      final context = tester.element(find.byType(TracksView));
      final control = context.read<ControlCubit>();
      final decay = context.read<PlaybackOptionsCubit>();
      final power = context.read<PowerCubit>();
      final editor = Object();
      control.beginMidiEdit(device: 'shutdown-test', owner: editor);
      MidiSaveResult? saved;
      unawaited(
        control
            .saveMidiMapping(
              MidiMapping(
                id: 'shutdown-decay',
                source: MidiSource(
                  device: 'shutdown-test',
                  kind: ControllerSourceKind.midiCc,
                  number: 21,
                ),
                behavior: MidiBehavior.momentary,
                controls: [
                  MidiParameterControl(
                    key: '{"ctl":"overdubDecay"}',
                    low: .2,
                    high: .8,
                  ),
                  MidiParameterControl(
                    key: '{"ctl":"trackOverdubDecay","index":7}',
                    low: 0,
                    high: .75,
                  ),
                ],
              ),
              owner: editor,
              create: true,
            )
            .then((result) => saved = result),
      );
      await tester.pumpAndSettle();
      expect(saved?.saved, isTrue);
      control.endMidiEdit(editor);
      midi.push(127);
      await tester.pumpAndSettle();
      expect(decay.state.overdubDecay, 80);
      expect(decay.state.trackOverdubDecayOverrides, {7: 75});
      power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await tester.pumpAndSettle();
      expect(power.state.phase, PowerPhase.goodbye);
      expect(decay.state.overdubDecay, 20);
      expect(decay.state.trackOverdubDecayOverrides, {7: 0});
      expect(store.values['looper.overdub_decay'], 20);
      expect(store.values['track_overdub_decay.7'], 0);
      store.writeEntered = false;
      midi.push(127);
      await tester.pump();
      expect(store.writeEntered, isFalse);
      expect(decay.state.overdubDecay, 20);
      expect(decay.state.trackOverdubDecayOverrides, {7: 0});
      await tester.pump(const Duration(seconds: 2));
      expect(haltCalls, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    for (final channel in <int?>[null, 7]) {
      testWidgets('power off waits for ordinary OneShot at $channel', (
        tester,
      ) async {
        final store = _OneShotStore();
        settings = SettingsRepository(store: store);
        var halted = false;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => halted = true,
        );
        final context = tester.element(find.byType(TracksView));
        final once = context.read<PlaybackOptionsCubit>();
        final power = context.read<PowerCubit>();
        store.pendingWrite = Completer<void>();
        if (channel == null) {
          unawaited(once.setDefaultOneShot(value: true));
        } else {
          unawaited(once.setTrackOneShot(channel: channel, oneShot: true));
        }
        await tester.pump();
        expect(store.writeEntered, isTrue);
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pump(const Duration(milliseconds: 100));
        expect(power.state.phase, PowerPhase.saving);
        expect(halted, isFalse);
        store.pendingWrite!.complete();
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        expect(halted, isTrue);
        final key = channel == null
            ? 'looper.default_one_shot'
            : 'track_one_shot.$channel';
        expect(store.values[key], true);
      });
    }

    for (final retry in [false, true]) {
      testWidgets('OneShot refusal stays on; recovery choice retry=$retry', (
        tester,
      ) async {
        final store = _OneShotStore();
        settings = SettingsRepository(store: store);
        var halted = false;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => halted = true,
        );
        final context = tester.element(find.byType(TracksView));
        final once = context.read<PlaybackOptionsCubit>();
        final power = context.read<PowerCubit>();
        store.refuseWrite = true;
        unawaited(once.setDefaultOneShot(value: true));
        await tester.pumpAndSettle();
        expect(once.state.defaultOneShot, isFalse);
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.saveFailed);
        expect(find.text('Segno is staying on'), findsOneWidget);
        expect(halted, isFalse);
        store.refuseWrite = false;
        await tester.tap(
          find.byKey(Key(retry ? 'power_retry' : 'power_stay_on')),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        expect(halted, retry);
        if (!retry) {
          // The owed rollback keeps Loop/Once unavailable until its Retry.
          expect(
            noticeTitles(tester),
            contains('Playback settings need recovery'),
          );
          await tapRetry(tester);
          await tester.pumpAndSettle();
          expect(
            noticeTitles(tester),
            isNot(contains('Playback settings need recovery')),
          );
        }
        expect(store.values.containsKey('looper.default_one_shot'), isFalse);
        if (!retry) {
          unawaited(once.setDefaultOneShot(value: true));
          await tester.pumpAndSettle();
          expect(once.state.defaultOneShot, isTrue);
          expect(store.values['looper.default_one_shot'], true);
        }
      });
    }

    testWidgets('power off releases held OneShot and rejects later MIDI', (
      tester,
    ) async {
      final store = _OneShotStore();
      settings = SettingsRepository(store: store);
      final midi = _ShutdownMidi(settings);
      midiDeviceRepository = midi;
      addTearDown(() => unawaited(midi.dispose()));
      var haltCalls = 0;
      await pumpApp(
        tester,
        NoopMainScreenLink(),
        powerOff: () async => haltCalls++,
      );
      final context = tester.element(find.byType(TracksView));
      final control = context.read<ControlCubit>();
      final once = context.read<PlaybackOptionsCubit>();
      final power = context.read<PowerCubit>();
      final editor = Object();
      control.beginMidiEdit(device: 'shutdown-test', owner: editor);
      MidiSaveResult? saved;
      unawaited(
        control
            .saveMidiMapping(
              MidiMapping(
                id: 'shutdown-once',
                source: MidiSource(
                  device: 'shutdown-test',
                  kind: ControllerSourceKind.midiCc,
                  number: 21,
                ),
                behavior: MidiBehavior.momentary,
                controls: [
                  MidiParameterControl(
                    key: '{"ctl":"defaultOneShot"}',
                    low: 0,
                    high: 1,
                  ),
                  MidiParameterControl(
                    key: '{"ctl":"trackOneShot","index":7}',
                    low: 0,
                    high: 1,
                  ),
                ],
              ),
              owner: editor,
              create: true,
            )
            .then((result) => saved = result),
      );
      await tester.pumpAndSettle();
      expect(saved?.saved, isTrue);
      control.endMidiEdit(editor);
      midi.push(127);
      await tester.pumpAndSettle();
      expect(once.state.defaultOneShot, isTrue);
      expect(once.state.trackOneShotOverrides, {7: true});
      power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await tester.pumpAndSettle();
      expect(power.state.phase, PowerPhase.goodbye);
      expect(once.state.defaultOneShot, isFalse);
      expect(once.state.trackOneShotOverrides, {7: false});
      expect(store.values['looper.default_one_shot'], false);
      expect(store.values['track_one_shot.7'], false);
      store.writeEntered = false;
      midi.push(127);
      await tester.pump();
      expect(store.writeEntered, isFalse);
      expect(once.state.defaultOneShot, isFalse);
      expect(once.state.trackOneShotOverrides, {7: false});
      await tester.pump(const Duration(seconds: 2));
      expect(haltCalls, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    for (final channel in <int?>[null, 7]) {
      testWidgets('power off waits for ordinary Record length at $channel', (
        tester,
      ) async {
        final store = _LengthStore();
        settings = SettingsRepository(store: store);
        store.values['looper.mode'] = LooperMode.free.code;
        var halted = false;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => halted = true,
        );
        final context = tester.element(find.byType(TracksView));
        final length = context.read<RecordOptionsCubit>();
        final power = context.read<PowerCubit>();
        store.pendingWrite = Completer<void>();
        if (channel == null) {
          unawaited(length.setDefaultLengthBars(4));
        } else {
          unawaited(length.setTrackRecordLength(channel: channel, bars: 4));
        }
        await tester.pump();
        expect(store.writeEntered, isTrue);
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pump(const Duration(milliseconds: 100));
        expect(power.state.phase, PowerPhase.saving);
        expect(halted, isFalse);
        store.pendingWrite!.complete();
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        expect(halted, isTrue);
        final key = channel == null
            ? 'looper.default_length_bars'
            : 'tempo.length_preset.$channel';
        expect(store.values[key], 4);
      });
    }

    for (final retry in [false, true]) {
      testWidgets(
        'Record length refusal stays on; recovery choice retry=$retry',
        (tester) async {
          final store = _LengthStore();
          settings = SettingsRepository(store: store);
          store.values['looper.mode'] = LooperMode.free.code;
          var halted = false;
          await pumpApp(
            tester,
            NoopMainScreenLink(),
            powerOff: () async => halted = true,
          );
          final context = tester.element(find.byType(TracksView));
          final length = context.read<RecordOptionsCubit>();
          final power = context.read<PowerCubit>();
          store.refuseWrite = true;
          unawaited(length.setDefaultLengthBars(4));
          await tester.pumpAndSettle();
          expect(length.state.options.defaultLengthBars, 0);
          power
            ..open(_named)
            ..shutDown(_named, save: () async {});
          await tester.pumpAndSettle();
          expect(power.state.phase, PowerPhase.saveFailed);
          expect(find.text('Segno is staying on'), findsOneWidget);
          expect(halted, isFalse);
          store.refuseWrite = false;
          await tester.tap(
            find.byKey(Key(retry ? 'power_retry' : 'power_stay_on')),
          );
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 6));
          expect(halted, retry);
          if (!retry) {
            // The owed rollback keeps Record length unavailable until Retry.
            expect(
              noticeTitles(tester),
              contains('Record length needs recovery'),
            );
            await tapRetry(tester);
            await tester.pumpAndSettle();
            expect(
              noticeTitles(tester),
              isNot(contains('Record length needs recovery')),
            );
          }
          expect(
            store.values.containsKey('looper.default_length_bars'),
            isFalse,
          );
          if (!retry) {
            unawaited(length.setDefaultLengthBars(4));
            await tester.pumpAndSettle();
            expect(length.state.options.defaultLengthBars, 4);
            expect(store.values['looper.default_length_bars'], 4);
          }
        },
      );
    }

    testWidgets('compensated Record length refusal permits normal shutdown', (
      tester,
    ) async {
      final store = _LengthStore()..refuseCompensation = false;
      settings = SettingsRepository(store: store);
      var halted = false;
      await pumpApp(
        tester,
        NoopMainScreenLink(),
        powerOff: () async => halted = true,
      );
      final context = tester.element(find.byType(TracksView));
      final length = context.read<RecordOptionsCubit>();
      final power = context.read<PowerCubit>();
      store.refuseWrite = true;
      unawaited(length.setDefaultLengthBars(4));
      await tester.pumpAndSettle();
      // The write was refused and its rollback landed: nothing is owed.
      expect(length.state.options.defaultLengthBars, 0);
      expect(store.values.containsKey('looper.default_length_bars'), isFalse);
      power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await tester.pumpAndSettle();
      expect(power.state.phase, PowerPhase.goodbye);
      await tester.pump(const Duration(seconds: 6));
      expect(halted, isTrue);
    });

    testWidgets('compensated timing refusal does not block power off', (
      tester,
    ) async {
      final rejectingEngine = _RefusingTimingEngine();
      engine = rejectingEngine;
      repository = LooperRepository(
        engine: engine,
        ticker: const Stream<void>.empty(),
      );
      final store = FakeKeyValueStore();
      settings = SettingsRepository(store: store);
      var haltCalls = 0;
      await pumpApp(
        tester,
        NoopMainScreenLink(),
        powerOff: () async => haltCalls++,
      );
      repository.startEngine(const EngineConfig());
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(TracksView));
      final timing = context.read<RecordTimingCubit>();
      final power = context.read<PowerCubit>();
      rejectingEngine.refuseTiming = true;
      bool? accepted;
      unawaited(
        context
            .read<RecordTimingSettings>()
            .setTiming(RecordTiming.quarter)
            .then((v) => accepted = v.isOk),
      );
      await tester.pumpAndSettle();
      expect(accepted, isFalse);
      expect(timing.state.defaultTiming, RecordTiming.immediately);
      expect(timing.state.recordTimingReady, isTrue);
      expect(store.values.containsKey('looper.quantize'), isFalse);
      expect(store.values.containsKey('tempo.quantize_div'), isFalse);
      expect(repository.recordTimingRecoveryRequired, isFalse);
      power
        ..open(_named)
        ..shutDown(_named, save: () async {});
      await tester.pumpAndSettle();
      expect(power.state.phase, PowerPhase.goodbye);
      expect(find.byKey(const Key('power_retry')), findsNothing);
      // Let both the goodbye and the earlier refusal toast finish.
      await tester.pump(const Duration(seconds: 6));
      expect(haltCalls, 1);
    });

    for (final releasedBeforeShutdown in [false, true]) {
      testWidgets('power off waits for an owed timing release; '
          'releasedBeforeShutdown=$releasedBeforeShutdown', (tester) async {
        final rejectingEngine = _RefusingTimingEngine();
        engine = rejectingEngine;
        repository = LooperRepository(
          engine: engine,
          ticker: const Stream<void>.empty(),
        );
        final store = FakeKeyValueStore();
        settings = SettingsRepository(store: store);
        final midi = _ShutdownMidi(settings);
        midiDeviceRepository = midi;
        addTearDown(() => unawaited(midi.dispose()));
        var haltCalls = 0;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => haltCalls++,
        );
        repository.startEngine(const EngineConfig());
        await tester.pumpAndSettle();
        final context = tester.element(find.byType(TracksView));
        final control = context.read<ControlCubit>();
        final timing = context.read<RecordTimingCubit>();
        final power = context.read<PowerCubit>();
        final editor = Object();
        control.beginMidiEdit(device: 'shutdown-test', owner: editor);
        MidiSaveResult? saved;
        unawaited(
          control
              .saveMidiMapping(
                MidiMapping(
                  id: 'held-timing-shutdown',
                  source: MidiSource(
                    device: 'shutdown-test',
                    kind: ControllerSourceKind.midiCc,
                    number: 21,
                  ),
                  behavior: MidiBehavior.momentary,
                  controls: [
                    MidiParameterControl(
                      key: '{"ctl":"trackRecordTiming","index":0}',
                      low: 0,
                      high: 1,
                    ),
                  ],
                ),
                owner: editor,
                create: true,
              )
              .then((result) => saved = result),
        );
        await tester.pumpAndSettle();
        expect(saved?.saved, isTrue);
        control.endMidiEdit(editor);
        midi.push(127);
        await tester.pumpAndSettle();
        expect(timing.state.trackOverrides[0], RecordTiming.sixteenth);
        expect(
          context
              .read<RecordTimingSettings>()
              .durableRecordTimingSnapshot
              .trackOverrides[0],
          RecordTiming.immediately,
        );
        rejectingEngine.refuseTiming = true;
        if (releasedBeforeShutdown) {
          midi.push(0);
          await tester.pumpAndSettle();
          expect(noticeSaid(AppNoticeId.recordTimingSettings), isTrue);
          expect(timing.state.trackOverrides[0], RecordTiming.sixteenth);
        }
        final stopCalls = engine.stopCalls;
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.saveFailed);
        expect(find.byKey(const Key('power_retry')), findsOneWidget);
        expect(haltCalls, 0);
        expect(engine.stopCalls, stopCalls);
        expect(timing.state.trackOverrides[0], RecordTiming.sixteenth);
        expect(store.values['track_record_timing.0'], 0);
        expect(noticeUp(tester, AppNoticeId.recordTimingSettings), isFalse);
        expect(
          find.byKey(const Key('power_retry')).hitTestable(),
          findsOneWidget,
        );

        rejectingEngine.refuseTiming = false;
        await tester.tap(find.byKey(const Key('power_retry')));
        await tester.pumpAndSettle();
        expect(timing.state.trackOverrides[0], RecordTiming.immediately);
        expect(power.state.phase, PowerPhase.goodbye);
        await tester.pump(const Duration(seconds: 6));
        expect(haltCalls, 1);
      });
    }

    testWidgets(
      'Record timing held memory survives capture and safe power key',
      (tester) async {
        // The power sheet is drawn for the console's 1920 x 1080.
        _console(tester);
        final ticker = StreamController<void>.broadcast();
        repository = LooperRepository(engine: engine, ticker: ticker.stream);
        addTearDown(repository.dispose);
        addTearDown(() => unawaited(ticker.close()));
        final store = _TimingStore();
        store.values['tempo.quantize_div'] = 3;
        settings = SettingsRepository(store: store);
        final midi = _ShutdownMidi(settings);
        midiDeviceRepository = midi;
        addTearDown(() => unawaited(midi.dispose()));
        final key = _PowerKey();
        var halted = false;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerKeySource: key,
          powerOff: () async => halted = true,
        );
        repository.startEngine(const EngineConfig());
        ticker.add(null);
        await tester.pumpAndSettle();
        final context = tester.element(find.byType(TracksView));
        final control = context.read<ControlCubit>();
        final timing = context.read<RecordTimingCubit>();
        final power = context.read<PowerCubit>();
        final editor = Object();
        control.beginMidiEdit(device: 'shutdown-test', owner: editor);
        MidiSaveResult? saved;
        unawaited(
          control
              .saveMidiMapping(
                MidiMapping(
                  id: 'capture-timing',
                  source: MidiSource(
                    device: 'shutdown-test',
                    kind: ControllerSourceKind.midiCc,
                    number: 21,
                  ),
                  behavior: MidiBehavior.momentary,
                  controls: [
                    MidiParameterControl(
                      key: '{"ctl":"defaultRecordTiming"}',
                      low: 0,
                      high: 1,
                    ),
                  ],
                ),
                owner: editor,
                create: true,
              )
              .then((result) => saved = result),
        );
        await tester.pumpAndSettle();
        expect(saved?.saved, isTrue);
        control.endMidiEdit(editor);
        midi.push(127);
        await tester.pumpAndSettle();
        expect(timing.state.defaultTiming, RecordTiming.sixteenth);
        expect(
          context
              .read<RecordTimingSettings>()
              .durableRecordTimingSnapshot
              .defaultTiming,
          RecordTiming.immediately,
        );
        expect(
          context
              .read<RecordTimingSettings>()
              .durableRecordTimingSnapshot
              .rememberedDivision,
          GridDivision.quarter,
        );

        // Only the engine seam is simulated. The live repository, owner,
        // controller, Bloc, power-key host, gate and dialog are production.
        engine.nextSnapshot = engine.snapshot().copyWith(
          looperMode: le.LooperMode.multi,
          tracks: [
            const le.TrackSnapshot(
              state: le.TrackState.recording,
              volume: 1,
              muted: false,
              lengthFrames: 1000,
              undoDepth: 0,
              rms: 0,
              peak: 0,
            ),
            for (var i = 1; i < 8; i++) const le.TrackSnapshot.empty(),
          ],
        );
        ticker.add(null);
        await tester.pumpAndSettle();
        expect(timing.state.captureLocked, isTrue);
        midi.push(0);
        await tester.pumpAndSettle();
        expect(timing.state.defaultTiming, RecordTiming.sixteenth);
        expect(
          context
              .read<RecordTimingSettings>()
              .durableRecordTimingSnapshot
              .defaultTiming,
          RecordTiming.immediately,
        );
        expect(
          context
              .read<RecordTimingSettings>()
              .durableRecordTimingSnapshot
              .rememberedDivision,
          GridDivision.quarter,
        );
        final stopCalls = engine.stopCalls;
        key.press();
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.refuse);
        expect(find.byKey(const Key('power_keep_playing')), findsOneWidget);
        expect(halted, isFalse);
        expect(engine.stopCalls, stopCalls);
        expect(repository.state.tracks.first.isCapturing, isTrue);
        await tester.tap(find.byKey(const Key('power_keep_playing')));
        await tester.pumpAndSettle();

        // The player ends capture; the owed release can now retire safely.
        engine.nextSnapshot = engine.snapshot().copyWith(
          tracks: [for (var i = 0; i < 8; i++) const le.TrackSnapshot.empty()],
        );
        ticker.add(null);
        await tester.pumpAndSettle();
        expect(timing.state.defaultTiming, RecordTiming.immediately);
        expect(timing.state.rememberedDivision, GridDivision.quarter);
        expect(engine.stopCalls, stopCalls);
        key.press();
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.options);
        expect(find.byKey(const Key('power_shut_down')), findsOneWidget);
        expect(halted, isFalse);
        await tester.pump(PowerCubit.turnedHold);
        power.shutDown(_named, save: () async {});
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 3));
        expect(halted, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'Record length release during capture keeps actual power key safe',
      (tester) async {
        // The power sheet is drawn for the console's 1920 x 1080.
        _console(tester);
        final ticker = StreamController<void>.broadcast();
        repository = LooperRepository(engine: engine, ticker: ticker.stream);
        addTearDown(repository.dispose);
        addTearDown(() => unawaited(ticker.close()));
        final store = _LengthStore();
        store.values['looper.mode'] = LooperMode.free.code;
        settings = SettingsRepository(store: store);
        final midi = _ShutdownMidi(settings);
        midiDeviceRepository = midi;
        addTearDown(() => unawaited(midi.dispose()));
        final key = _PowerKey();
        var halted = false;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerKeySource: key,
          powerOff: () async => halted = true,
        );
        repository.startEngine(const EngineConfig());
        ticker.add(null);
        await tester.pumpAndSettle();
        final context = tester.element(find.byType(TracksView));
        final control = context.read<ControlCubit>();
        final length = context.read<RecordOptionsCubit>();
        final power = context.read<PowerCubit>();
        final editor = Object();
        control.beginMidiEdit(device: 'shutdown-test', owner: editor);
        MidiSaveResult? saved;
        unawaited(
          control
              .saveMidiMapping(
                MidiMapping(
                  id: 'capture-length',
                  source: MidiSource(
                    device: 'shutdown-test',
                    kind: ControllerSourceKind.midiCc,
                    number: 21,
                  ),
                  behavior: MidiBehavior.momentary,
                  controls: [
                    MidiParameterControl(
                      key: '{"ctl":"defaultRecordLength"}',
                      low: 0,
                      high: 4 / 64,
                    ),
                  ],
                ),
                owner: editor,
                create: true,
              )
              .then((result) => saved = result),
        );
        await tester.pumpAndSettle();
        expect(saved?.saved, isTrue);
        control.endMidiEdit(editor);
        midi.push(127);
        await tester.pumpAndSettle();
        expect(length.state.options.defaultLengthBars, 4);
        expect(
          context
              .read<RecordSettings>()
              .durableRecordLengthSnapshot
              .defaultBars,
          0,
        );

        // Only the engine seam is simulated. The live repository, owner,
        // controller, Bloc, power-key host, gate and dialog are production.
        engine.nextSnapshot = engine.snapshot().copyWith(
          looperMode: le.LooperMode.free,
          tracks: [
            const le.TrackSnapshot(
              state: le.TrackState.recording,
              volume: 1,
              muted: false,
              lengthFrames: 1000,
              undoDepth: 0,
              rms: 0,
              peak: 0,
              lengthPresetBars: 4,
            ),
            for (var i = 1; i < 8; i++) const le.TrackSnapshot.empty(),
          ],
        );
        ticker.add(null);
        await tester.pumpAndSettle();
        expect(length.state.options.recordLengthCaptureLocked, isTrue);
        midi.push(0);
        await tester.pumpAndSettle();
        expect(length.state.options.defaultLengthBars, 4);
        expect(
          context
              .read<RecordSettings>()
              .durableRecordLengthSnapshot
              .defaultBars,
          0,
        );
        final stopCalls = engine.stopCalls;
        key.press();
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.refuse);
        expect(find.byKey(const Key('power_keep_playing')), findsOneWidget);
        expect(halted, isFalse);
        expect(engine.stopCalls, stopCalls);
        expect(repository.state.tracks.first.isCapturing, isTrue);
        await tester.tap(find.byKey(const Key('power_keep_playing')));
        await tester.pumpAndSettle();

        // The player ends capture; the owed release can now retire safely.
        engine.nextSnapshot = engine.snapshot().copyWith(
          tracks: [for (var i = 0; i < 8; i++) const le.TrackSnapshot.empty()],
        );
        ticker.add(null);
        await tester.pumpAndSettle();
        expect(length.state.options.defaultLengthBars, 0);
        expect(engine.stopCalls, stopCalls);
        key.press();
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.options);
        expect(find.byKey(const Key('power_shut_down')), findsOneWidget);
        expect(halted, isFalse);
        await tester.pump(PowerCubit.turnedHold);
        power.shutDown(_named, save: () async {});
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 3));
        expect(halted, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'power off releases held Record length and rejects later MIDI',
      (tester) async {
        final store = _LengthStore();
        settings = SettingsRepository(store: store);
        store.values['looper.mode'] = LooperMode.free.code;
        final midi = _ShutdownMidi(settings);
        midiDeviceRepository = midi;
        addTearDown(() => unawaited(midi.dispose()));
        var haltCalls = 0;
        await pumpApp(
          tester,
          NoopMainScreenLink(),
          powerOff: () async => haltCalls++,
        );
        final context = tester.element(find.byType(TracksView));
        final control = context.read<ControlCubit>();
        final length = context.read<RecordOptionsCubit>();
        final power = context.read<PowerCubit>();
        final editor = Object();
        control.beginMidiEdit(device: 'shutdown-test', owner: editor);
        MidiSaveResult? saved;
        unawaited(
          control
              .saveMidiMapping(
                MidiMapping(
                  id: 'shutdown-length',
                  source: MidiSource(
                    device: 'shutdown-test',
                    kind: ControllerSourceKind.midiCc,
                    number: 21,
                  ),
                  behavior: MidiBehavior.momentary,
                  controls: [
                    MidiParameterControl(
                      key: '{"ctl":"defaultRecordLength"}',
                      low: 0,
                      high: 4 / 64,
                    ),
                    MidiParameterControl(
                      key: '{"ctl":"trackRecordLength","index":7}',
                      low: 0,
                      high: 4 / 64,
                    ),
                  ],
                ),
                owner: editor,
                create: true,
              )
              .then((result) => saved = result),
        );
        await tester.pumpAndSettle();
        expect(saved?.saved, isTrue);
        control.endMidiEdit(editor);
        midi.push(127);
        await tester.pumpAndSettle();
        expect(length.state.options.defaultLengthBars, 4);
        expect(length.state.options.trackLengthPresetOverrides, {7: 4});
        power
          ..open(_named)
          ..shutDown(_named, save: () async {});
        await tester.pumpAndSettle();
        expect(power.state.phase, PowerPhase.goodbye);
        expect(length.state.options.defaultLengthBars, 0);
        expect(length.state.options.trackLengthPresetOverrides, {7: 0});
        expect(store.values['looper.default_length_bars'], 0);
        expect(store.values['tempo.length_preset.7'], 0);
        store.writeEntered = false;
        midi.push(127);
        await tester.pump();
        expect(store.writeEntered, isFalse);
        expect(length.state.options.defaultLengthBars, 0);
        expect(length.state.options.trackLengthPresetOverrides, {7: 0});
        await tester.pump(const Duration(seconds: 2));
        expect(haltCalls, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    for (final redo in [false, true]) {
      testWidgets('explains a refused ${redo ? 'redo' : 'undo'} without '
          'leaving Tracks', (tester) async {
        await pumpApp(tester, NoopMainScreenLink());
        engine.nextHistoryModeGate = le.EngineResult.modeMismatch;
        final result = redo ? repository.redo() : repository.undo();
        expect(result, EngineResult.modeMismatch);
        await tester.pump();
        await tester.pump();
        final message = noticesOf(tester).state.message?.notice;
        final l10n = lookupAppLocalizations(const Locale('en'));
        expect(message?.id, AppNoticeId.recoveryRefused);
        expect(message?.title(l10n), 'Loop does not fit this mode');
        expect(
          message?.body?.call(l10n),
          'Choose Free in Loop settings, then ${redo ? 'Redo' : 'Undo'} '
          'again',
        );
        expect(find.byType(TracksView), findsOneWidget);
        expect(engine.historyModeGateCalls.last, (channels: 1, redo: redo));
        // The message goes by itself; it does not force a mode change.
        await tester.pump(const Duration(seconds: 10));
        expect(noticesOf(tester).state.message, isNull);
        expect(repository.settledLooperMode, LooperMode.multi);
      });
    }

    testWidgets('a pending edit asks for a retry, not a different mode', (
      tester,
    ) async {
      await pumpApp(tester, NoopMainScreenLink());
      engine.nextHistoryModeGate = le.EngineResult.notReady;
      expect(repository.redo(), EngineResult.notReady);
      await tester.pump();
      await tester.pump();
      final l10n = lookupAppLocalizations(const Locale('en'));
      String? title() => noticesOf(tester).state.message?.notice.title(l10n);
      expect(title(), 'Recovery is not ready yet');
      expect(
        noticesOf(tester).state.message?.notice.body?.call(l10n),
        'Let the current change finish, then try again',
      );
      // A different refusal replaces the message instead of stacking it.
      engine.nextHistoryModeGate = le.EngineResult.modeMismatch;
      repository.undo();
      await tester.pump();
      await tester.pump();
      expect(title(), 'Loop does not fit this mode');
      await tester.pump(const Duration(seconds: 11));
      expect(title(), isNull);
    });

    for (final redo in [false, true]) {
      testWidgets('a Bounce ${redo ? 'Redo' : 'Undo'} behind a newer edit '
          'says what to undo first', (tester) async {
        await pumpApp(tester, NoopMainScreenLink());
        engine.bounceGroups[(0, redo: redo)] = const le.BounceGroup(
          destination: 1,
          sources: {0},
          whole: false,
        );
        final result = redo ? repository.redo() : repository.undo();
        expect(result, EngineResult.tracksChanged);
        await tester.pump();
        await tester.pump();
        final message = noticesOf(tester).state.message?.notice;
        final l10n = lookupAppLocalizations(const Locale('en'));
        expect(message?.title(l10n), 'Tracks changed since the Bounce');
        expect(
          message?.body?.call(l10n),
          redo
              ? 'Undo the newer change on its tracks, then Redo'
              : 'First undo the newer change on its tracks',
        );
      });
    }

    group('USB-C power (#1352)', () {
      const stale = PedalPowerSupply(
        profile: PedalPowerProfile.matches,
        millivolts: 20000,
        milliamps: 3000,
        maxMilliamps: 4700,
      );

      Future<(FakePedalLink, PedalRepository)> pumpWithPedal(
        WidgetTester tester, {
        ConsoleFactsClient? facts,
      }) async {
        final link = FakePedalLink();
        final pedal = PedalRepository(link);
        link.hello();
        final clients = _passedClients(
          performanceRepository,
          pedal: pedal,
          consoleFacts: facts,
          own: addTearDown,
        );
        await tester.pumpWidget(
          App(
            console: testConsoleServices(),
            fxCatalogue: TestFxCatalogue(),
            guards: clients.guards,
            storage: clients.storage,
            pedalRepository: clients.pedal,
            updates: clients.updates,
            wifi: _unsupportedWifi,
            brightness: _unsupportedBrightness,
            displayOutputs: _unknownDisplays,
            touchCalibration: _unsupportedTouch,
            consoleFacts: clients.consoleFacts,
            mixSettings: testMixSettings(repository, settings: settings),
            repository: repository,
            controllerRepository: controllerRepository,
            midiDeviceRepository: midiDeviceRepository,
            settings: settings,
            readout: ReadoutRepository(link: NoopMainScreenLink()),
            sessionRepository: sessionRepository,
            performanceRepository: performanceRepository,
            backingRepository: testBackingRepository(),
          ),
        );
        watchNotices(tester);
        await tester.pump();
        return (link, pedal);
      }

      Future<void> report(
        WidgetTester tester,
        FakePedalLink link,
        PedalPowerSupply supply,
      ) async {
        link
          ..hello()
          ..emit(PdStatusMessage(supply));
        await tester.pumpAndSettle();
      }

      testWidgets('a pedal plugged into a CTRL jack is said until it is '
          'unplugged, and Set up opens External pedals and teaches it '
          '(SEG-238)', (tester) async {
        _console(tester);
        final (link, pedal) = await pumpWithPedal(tester);
        Future<void> expression({int? value}) async {
          link.emit(
            CtrlMessage(
              jack: PedalCtrlJack.ctrl2,
              kind: value == null
                  ? PedalCtrlKind.none
                  : PedalCtrlKind.expression,
              value: value ?? 0,
            ),
          );
          // Not settled: the message's time line would run out first.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }

        // Pedals are judged once the stored setup has been read.
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
        expect(noticeSaid(AppNoticeId.pedalPlugged), isFalse);
        await expression(value: 20);
        expect(noticeUp(tester, AppNoticeId.pedalPlugged), isTrue);
        await expression();
        expect(noticeUp(tester, AppNoticeId.pedalPlugged), isFalse);

        await expression(value: 20);
        await pressNoticeAction(tester, AppNoticeId.pedalPlugged);
        // The page waits for the stored setup before it opens.
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        await tester.pumpAndSettle();
        final page = tester.widget<ExternalPedalsPage>(
          find.byType(ExternalPedalsPage),
        );
        expect(page.focus, PedalCtrlJack.ctrl2);
        expect(find.byType(TravelFlow), findsOneWidget);
        expect(noticeUp(tester, AppNoticeId.pedalPlugged), isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(pedal.helloTimeout);
      });

      group('a pedal on a CTRL jack at start-up (SEG-238)', () {
        late _SlowPedalSetupStore store;

        Future<(PedalRepository, void Function(PedalCtrlKind))> start(
          WidgetTester tester, {
          PedalSetup? stored,
        }) async {
          _console(tester);
          store = _SlowPedalSetupStore();
          settings = SettingsRepository(store: store);
          if (stored != null) store.values['pedal.setup'] = stored.encode();
          final (link, pedal) = await pumpWithPedal(tester);
          return (
            pedal,
            (PedalCtrlKind kind) => link.emit(
              CtrlMessage(jack: PedalCtrlJack.ctrl2, kind: kind, value: 20),
            ),
          );
        }

        Future<void> settle(WidgetTester tester) async {
          for (var i = 0; i < 5; i++) {
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            await tester.pump(const Duration(milliseconds: 50));
          }
        }

        Future<void> end(WidgetTester tester, PedalRepository pedal) async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(pedal.helloTimeout);
        }

        testWidgets('is not said when the stored setup, read later, knows it', (
          tester,
        ) async {
          final (pedal, plug) = await start(
            tester,
            stored: const PedalSetup().copyWith(
              external: ExternalPedalSetup().withJack(
                PedalCtrlJack.ctrl2,
                ExternalJackSetup(
                  type: ExternalJackType.expression,
                  expression: ExternalExpressionSetup(
                    calibration: ExpressionCalibration(heel: 0, toe: 255),
                  ),
                ),
              ),
            ),
          );
          plug(PedalCtrlKind.expression);
          await settle(tester);
          expect(noticeSaid(AppNoticeId.pedalPlugged), isFalse);
          store.read.complete();
          await settle(tester);
          expect(noticeSaid(AppNoticeId.pedalPlugged), isFalse);
          // Another kind of pedal there is new: the setup has been read.
          plug(PedalCtrlKind.switchPedal);
          await settle(tester);
          expect(noticeSaid(AppNoticeId.pedalPlugged), isTrue);
          await end(tester, pedal);
        });

        testWidgets('is said once, after the read, when it is new', (
          tester,
        ) async {
          final (pedal, plug) = await start(tester);
          plug(PedalCtrlKind.expression);
          await settle(tester);
          expect(noticeSaid(AppNoticeId.pedalPlugged), isFalse);
          store.read.complete();
          await settle(tester);
          expect(noticeUp(tester, AppNoticeId.pedalPlugged), isTrue);
          plug(PedalCtrlKind.expression);
          await settle(tester);
          expect(
            _noticeLog!.shown.where(
              (notice) => notice.id == AppNoticeId.pedalPlugged,
            ),
            hasLength(1),
          );
          await end(tester, pedal);
        });

        testWidgets('is not said when the read fails', (tester) async {
          final (pedal, plug) = await start(tester);
          plug(PedalCtrlKind.expression);
          await settle(tester);
          store.read.completeError(StateError('storage unavailable'));
          await settle(tester);
          plug(PedalCtrlKind.switchPedal);
          await settle(tester);
          expect(noticeSaid(AppNoticeId.pedalPlugged), isFalse);
          await end(tester, pedal);
        });
      });

      testWidgets('a stale contract raises the power-cycle banner until a '
          'fresh one arrives', (tester) async {
        final (link, pedal) = await pumpWithPedal(tester);
        await report(tester, link, stale);
        expect(noticeUp(tester, AppNoticeId.powerCycle), isTrue);
        expect(noticeSaid(AppNoticeId.weakCharger), isFalse);

        await report(
          tester,
          link,
          const PedalPowerSupply(
            profile: PedalPowerProfile.matches,
            millivolts: 20000,
            milliamps: 4700,
            maxMilliamps: 4700,
          ),
        );
        expect(noticeUp(tester, AppNoticeId.powerCycle), isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(pedal.helloTimeout);
      });

      testWidgets('Not now holds the banner off for the rest of the boot', (
        tester,
      ) async {
        final (link, pedal) = await pumpWithPedal(tester);
        await report(tester, link, stale);
        await pressNoticeAction(tester, AppNoticeId.powerCycle);
        await tester.pumpAndSettle();
        expect(noticeUp(tester, AppNoticeId.powerCycle), isFalse);
        // A changed but still stale contract does not bring it back.
        await report(
          tester,
          link,
          const PedalPowerSupply(
            profile: PedalPowerProfile.matches,
            millivolts: 20000,
            milliamps: 3000,
            maxMilliamps: 4500,
          ),
        );
        expect(noticeUp(tester, AppNoticeId.powerCycle), isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(pedal.helloTimeout);
      });

      testWidgets('the banner has its words and Not now only: the console '
          'powers off with its own button', (tester) async {
        final (link, pedal) = await pumpWithPedal(tester);
        await report(tester, link, stale);
        final notice = noticesOf(tester).state.banners
            .firstWhere((shown) => shown.notice.id == AppNoticeId.powerCycle)
            .notice;
        expect(notice.action?.id, AppNoticeId.powerCycleDismiss);
        expect(notice.secondary, isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(pedal.helloTimeout);
      });

      group('too little voltage (SEG-102)', () {
        const fresh = PedalPowerSupply(
          profile: PedalPowerProfile.matches,
          millivolts: 20000,
          milliamps: 4700,
          maxMilliamps: 4700,
        );
        const weak = PedalPowerSupply(
          profile: PedalPowerProfile.matches,
          millivolts: 20000,
          milliamps: 3250,
          maxMilliamps: 3250,
        );
        late StreamController<bool> alarm;

        setUp(() => alarm = StreamController<bool>());
        tearDown(() => alarm.close());

        Future<(FakePedalLink, PedalRepository)> pumpPower(
          WidgetTester tester,
        ) => pumpWithPedal(tester, facts: _VoltageFactsClient(alarm.stream));

        /// Makes the voltage [low], long enough for the message to follow.
        Future<void> voltage(WidgetTester tester, {required bool low}) async {
          alarm.add(low);
          await tester.pump();
          await tester.pump(
            low
                ? ConsoleFactsRepository.lowPowerHold
                : ConsoleFactsRepository.lowPowerSettle,
          );
          await tester.pump();
        }

        Future<void> end(WidgetTester tester, PedalRepository pedal) async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(pedal.helloTimeout);
        }

        testWidgets('is said until the voltage recovers', (tester) async {
          final (_, pedal) = await pumpPower(tester);
          alarm.add(true);
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          expect(noticeUp(tester, AppNoticeId.lowPower), isFalse);
          await tester.pump(ConsoleFactsRepository.lowPowerHold);
          await tester.pump();
          expect(noticeUp(tester, AppNoticeId.lowPower), isTrue);
          await voltage(tester, low: false);
          expect(noticeUp(tester, AppNoticeId.lowPower), isFalse);
          await end(tester, pedal);
        });

        testWidgets('dismissed, stays away until the supply recovers and '
            'fails again', (tester) async {
          final (link, pedal) = await pumpPower(tester);
          await voltage(tester, low: true);
          noticesOf(tester).state.banners
              .firstWhere((shown) => shown.notice.id == AppNoticeId.lowPower)
              .notice
              .secondary!
              .onPressed();
          await tester.pump();
          expect(noticeUp(tester, AppNoticeId.lowPower), isFalse);
          await report(tester, link, fresh);
          expect(noticeUp(tester, AppNoticeId.lowPower), isFalse);
          await voltage(tester, low: false);
          await voltage(tester, low: true);
          expect(noticeUp(tester, AppNoticeId.lowPower), isTrue);
          await end(tester, pedal);
        });

        testWidgets('is the one message while the charger is weak too', (
          tester,
        ) async {
          final (link, pedal) = await pumpPower(tester);
          await voltage(tester, low: true);
          await report(tester, link, weak);
          expect(noticeUp(tester, AppNoticeId.lowPower), isTrue);
          expect(noticeSaid(AppNoticeId.weakCharger), isFalse);
          await end(tester, pedal);
        });

        testWidgets('takes the place of a weak-charger message on screen', (
          tester,
        ) async {
          final (link, pedal) = await pumpPower(tester);
          alarm.add(true);
          await tester.pump();
          await tester.pump(const Duration(seconds: 5));
          link
            ..hello()
            ..emit(const PdStatusMessage(weak));
          await tester.pump();
          await tester.pump();
          expect(noticeUp(tester, AppNoticeId.weakCharger), isTrue);
          await tester.pump(const Duration(seconds: 1));
          await tester.pump();
          expect(noticeUp(tester, AppNoticeId.weakCharger), isFalse);
          expect(noticeUp(tester, AppNoticeId.lowPower), isTrue);
          await end(tester, pedal);
        });

        int weakSaid() => _noticeLog!.shown
            .where((notice) => notice.id == AppNoticeId.weakCharger)
            .length;

        /// Makes the voltage normal long enough to count, over a weak charger
        /// whose board is still linked when it does.
        Future<void> recover(WidgetTester tester, FakePedalLink link) async {
          alarm.add(false);
          await tester.pump();
          await tester.pump(
            ConsoleFactsRepository.lowPowerSettle - const Duration(seconds: 1),
          );
          link
            ..hello()
            ..emit(const PdStatusMessage(weak));
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          await tester.pump();
        }

        testWidgets('a charger that drops while the voltage is low is said '
            'once it recovers', (tester) async {
          final (link, pedal) = await pumpPower(tester);
          await report(tester, link, fresh);
          await voltage(tester, low: true);
          await report(tester, link, weak);
          expect(weakSaid(), 0);
          await recover(tester, link);
          expect(noticeUp(tester, AppNoticeId.lowPower), isFalse);
          expect(noticeUp(tester, AppNoticeId.weakCharger), isTrue);
          await tester.pumpAndSettle();
          // Said now, so the next recovery does not repeat it.
          await voltage(tester, low: true);
          await recover(tester, link);
          expect(weakSaid(), 1);
          await end(tester, pedal);
        });

        testWidgets('a weak-charger message it replaced is said again once '
            'the voltage recovers', (tester) async {
          final (link, pedal) = await pumpPower(tester);
          alarm.add(true);
          await tester.pump();
          await tester.pump(const Duration(seconds: 5));
          link
            ..hello()
            ..emit(const PdStatusMessage(weak));
          await tester.pump();
          await tester.pump();
          expect(noticeUp(tester, AppNoticeId.weakCharger), isTrue);
          await tester.pump(const Duration(seconds: 1));
          await tester.pump();
          expect(noticeUp(tester, AppNoticeId.weakCharger), isFalse);
          await recover(tester, link);
          expect(noticeUp(tester, AppNoticeId.weakCharger), isTrue);
          expect(weakSaid(), 2);
          await end(tester, pedal);
        });

        testWidgets('a weak-charger message gone before the voltage dropped '
            'is not repeated when it recovers', (tester) async {
          final (link, pedal) = await pumpPower(tester);
          await report(tester, link, weak);
          noticesOf(tester).clear(AppNoticeId.weakCharger);
          await tester.pump();
          expect(weakSaid(), 1);
          await voltage(tester, low: true);
          await recover(tester, link);
          await report(tester, link, weak);
          expect(weakSaid(), 1);
          await end(tester, pedal);
        });

        testWidgets('a charger that drops while the voltage is low is said '
            'once when the voltage recovers under the Power screen, after it '
            'goes', (tester) async {
          final (link, pedal) = await pumpPower(tester);
          final power = tester
              .element(find.byType(TracksView))
              .read<PowerCubit>();
          await report(tester, link, fresh);
          await voltage(tester, low: true);
          await report(tester, link, weak);
          power.open(_named);
          await tester.pump();
          await recover(tester, link);
          expect(weakSaid(), 0);
          power.dismiss();
          await tester.pump();
          await tester.pump();
          expect(noticeUp(tester, AppNoticeId.weakCharger), isTrue);
          await report(tester, link, weak);
          expect(weakSaid(), 1);
          await end(tester, pedal);
        });

        testWidgets('a charger that drops under the Power screen is said once '
            'after it goes', (tester) async {
          final (link, pedal) = await pumpPower(tester);
          final power = tester
              .element(find.byType(TracksView))
              .read<PowerCubit>();
          await report(tester, link, fresh);
          power.open(_named);
          await tester.pump();
          await report(tester, link, weak);
          expect(weakSaid(), 0);
          power.dismiss();
          await tester.pump();
          await tester.pump();
          expect(noticeUp(tester, AppNoticeId.weakCharger), isTrue);
          await report(tester, link, weak);
          expect(weakSaid(), 1);
          await end(tester, pedal);
        });

        testWidgets('waits behind the power-cycle message, which names the '
            'fix, and follows its Not now', (tester) async {
          final (link, pedal) = await pumpPower(tester);
          await voltage(tester, low: true);
          await report(tester, link, stale);
          expect(noticeUp(tester, AppNoticeId.powerCycle), isTrue);
          expect(noticeUp(tester, AppNoticeId.lowPower), isFalse);
          await pressNoticeAction(tester, AppNoticeId.powerCycle);
          await tester.pumpAndSettle();
          expect(noticeUp(tester, AppNoticeId.powerCycle), isFalse);
          expect(noticeUp(tester, AppNoticeId.lowPower), isTrue);
          await end(tester, pedal);
        });
      });

      testWidgets('a charger under 90 W is said once, with no banner', (
        tester,
      ) async {
        final (link, pedal) = await pumpWithPedal(tester);
        await report(
          tester,
          link,
          const PedalPowerSupply(
            profile: PedalPowerProfile.matches,
            millivolts: 20000,
            milliamps: 3250,
            maxMilliamps: 3250,
          ),
        );
        expect(noticeSaid(AppNoticeId.weakCharger), isTrue);
        expect(noticeUp(tester, AppNoticeId.powerCycle), isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(pedal.helloTimeout);
      });

      PedalPowerSupply offering(int milliamps) => PedalPowerSupply(
        profile: PedalPowerProfile.matches,
        millivolts: 20000,
        milliamps: milliamps,
        maxMilliamps: milliamps,
      );
      List<String> chargerMessages() => [
        for (final title in saidTitles)
          if (title.startsWith('This charger offers')) title,
      ];

      testWidgets('a charger that drops during the session is said each time '
          'it drops (SEG-38)', (tester) async {
        final (link, pedal) = await pumpWithPedal(tester);
        await report(tester, link, offering(5000));
        // A drop that leaves enough is not said.
        await report(tester, link, offering(4700));
        expect(chargerMessages(), isEmpty);

        await report(tester, link, offering(3250));
        expect(chargerMessages(), ['This charger offers 65 W']);
        await report(tester, link, offering(2250));
        expect(chargerMessages(), [
          'This charger offers 65 W',
          'This charger offers 45 W',
        ]);

        // Offering more is not a drop, though it is still too little.
        await report(tester, link, offering(3250));
        expect(chargerMessages(), hasLength(2));
        await report(tester, link, offering(5000));
        await report(tester, link, offering(3250));
        expect(chargerMessages(), hasLength(3));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(pedal.helloTimeout);
      });

      testWidgets('a weak charger that holds steady is said once, also after '
          'the link or the contract comes back (SEG-38)', (tester) async {
        final (link, pedal) = await pumpWithPedal(tester);
        for (var second = 0; second < 5; second++) {
          await report(tester, link, offering(3250));
          await tester.pump(const Duration(seconds: 1));
        }
        expect(chargerMessages(), hasLength(1));

        // The board reads no contract for a moment.
        await report(
          tester,
          link,
          const PedalPowerSupply(profile: PedalPowerProfile.matches),
        );
        await report(tester, link, offering(3250));
        expect(chargerMessages(), hasLength(1));

        await tester.pump(pedal.helloTimeout * 2);
        expect(pedal.powerSupply, isNull);
        await report(tester, link, offering(3250));
        expect(pedal.powerSupply, isNotNull);
        expect(chargerMessages(), hasLength(1));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(pedal.helloTimeout);
      });
    });

    testWidgets('shows the startup update toast when a build is available', (
      tester,
    ) async {
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      expect(noticeSaid(AppNoticeId.update), isTrue);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('Update… on the message opens the Updates page', (
      tester,
    ) async {
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      await pressNoticeAction(tester, AppNoticeId.update);
      await tester.pumpAndSettle();
      expect(find.byType(UpdatesSettingsPage), findsOneWidget);
      expect(noticeUp(tester, AppNoticeId.update), isFalse);
      // Pop so the navigator's open-route guard clears for later tests in
      // this file that also open Settings.
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
    });

    testWidgets('Not now puts this version off', (tester) async {
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      await pressNoticeAction(tester, AppNoticeId.update, secondary: true);
      await tester.pump();
      expect(noticeUp(tester, AppNoticeId.update), isFalse);
      final context = tester.element(find.byType(TracksView));
      final updates = context.read<UpdateCubit>().state;
      expect(updates.dismissed, contains(updates.available!.version));
      expect(updates.shouldNotify, isFalse);
    });

    testWidgets('no update message while Settings Updates is already open', (
      tester,
    ) async {
      final backend = _DeferredUpdateBackend();
      await pumpAppWithUpdates(tester, UpdateRepository(backend: backend));
      // NOT awaited: openUpdateSettings awaits navigator.push, which
      // resolves only when the route is POPPED. Awaiting it here deadlocks
      // the test on its own first statement.
      unawaited(openUpdateSettings());
      await tester.pumpAndSettle();
      backend.complete();
      await tester.pumpAndSettle();
      expect(find.byType(UpdatesSettingsPage), findsOneWidget);
      expect(noticeSaid(AppNoticeId.update), isFalse);
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
    });

    testWidgets('a build that lands staged says it is ready, and Open Updates '
        'lands on Install and restart (SEG-180)', (tester) async {
      _console(tester);
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      final context = tester.element(find.byType(TracksView));
      expect(noticeSaid(AppNoticeId.updateReady), isFalse);
      unawaited(context.read<UpdateCubit>().startDownload());
      await tester.pumpAndSettle();
      expect(noticeSaid(AppNoticeId.updateReady), isTrue);
      expect(saidTitles.last, 'Segno 0.2.0 is ready to install');

      await pressNoticeAction(tester, AppNoticeId.updateReady);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('updates_install_restart')), findsOneWidget);
      expect(noticeUp(tester, AppNoticeId.updateReady), isFalse);
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
    });

    testWidgets('a USB update that fails away from its page is said once '
        'nothing covers the message bar, and its button opens Install from '
        'USB (SEG-253)', (tester) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      final context = tester.element(find.byType(TracksView));
      unawaited(openAboutSettings());
      await tester.pumpAndSettle();
      context.read<UsbUpdateCubit>().emit(
        const UsbUpdateState(
          phase: UsbUpdatePhase.failed,
          error: UsbUpdateError.removed,
        ),
      );
      await tester.pumpAndSettle();
      expect(noticeSaid(AppNoticeId.usbUpdateFailed), isFalse);
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
      expect(noticeSaid(AppNoticeId.usbUpdateFailed), isTrue);
      expect(saidTitles.last, 'USB update failed');

      await pressNoticeAction(tester, AppNoticeId.usbUpdateFailed);
      await tester.pumpAndSettle();
      expect(find.byType(UsbUpdatePage), findsOneWidget);
      expect(
        find.text('The USB drive was removed before the package was copied.'),
        findsOneWidget,
      );
      expect(noticeUp(tester, AppNoticeId.usbUpdateFailed), isFalse);
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
      expect(noticeUp(tester, AppNoticeId.usbUpdateFailed), isFalse);
    });

    testWidgets('a USB run leaves the encoder on Install from USB back on '
        'Updates, and a failure seen there is not shown again (SEG-253)', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      final usb = tester
          .element(find.byType(TracksView))
          .read<UsbUpdateCubit>();
      final back = find.byKey(const Key('setup_leading')).hitTestable();
      unawaited(openUpdateSettings());
      await tester.pumpAndSettle();
      final load = find.byKey(const Key('updates_load_usb'));
      Focus.of(
        tester.element(find.descendant(of: load, matching: find.byType(Text))),
      ).requestFocus();
      await tester.pumpAndSettle();
      final focused = FocusManager.instance.primaryFocus;
      expect(focused?.debugLabel, 'UpdatesUsb');

      unawaited(openUsbUpdate());
      await tester.pumpAndSettle();
      // Its bar runs until the copy ends, so nothing settles.
      usb.emit(const UsbUpdateState(phase: UsbUpdatePhase.installing));
      await tester.pump();
      await tester.tap(back);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(UsbUpdatePage), findsNothing);
      expect(FocusManager.instance.primaryFocus, focused);

      unawaited(openUsbUpdate());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      usb.emit(
        const UsbUpdateState(
          phase: UsbUpdatePhase.failed,
          error: UsbUpdateError.failed,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(back);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // On its way out: Updates shows nothing, the page still says why.
      expect(find.byKey(const Key('updates_usb_failed_notice')), findsNothing);
      expect(
        find.text('The package could not be installed. Nothing was changed.'),
        findsOneWidget,
      );
      // The drive goes, or the like, before the page is gone: kept.
      usb.emit(
        const UsbUpdateState(
          phase: UsbUpdatePhase.failed,
          error: UsbUpdateError.removed,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('updates_usb_failed_notice')),
        findsOneWidget,
      );
      await tester.tap(back);
      await tester.pumpAndSettle();
    });

    testWidgets('a USB update that fails with Updates open is not said again '
        'when it closes (SEG-253)', (tester) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      final context = tester.element(find.byType(TracksView));
      unawaited(openUpdateSettings());
      await tester.pumpAndSettle();
      context.read<UsbUpdateCubit>().emit(
        const UsbUpdateState(
          phase: UsbUpdatePhase.failed,
          error: UsbUpdateError.failed,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('updates_usb_failed_notice')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
      expect(noticeSaid(AppNoticeId.usbUpdateFailed), isFalse);
    });

    testWidgets('Dismiss puts the ready message away', (tester) async {
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      final context = tester.element(find.byType(TracksView));
      unawaited(context.read<UpdateCubit>().startDownload());
      await tester.pump();
      await tester.pump();
      expect(noticeUp(tester, AppNoticeId.updateReady), isTrue);
      await pressNoticeAction(tester, AppNoticeId.updateReady, secondary: true);
      expect(noticeUp(tester, AppNoticeId.updateReady), isFalse);
      expect(find.byType(UpdatesSettingsPage), findsNothing);
      expect(
        context.read<UpdateCubit>().state.dismissed,
        contains(Version.parse('0.2.0')),
      );
    });

    testWidgets('a build that lands staged behind Setup is said once Setup '
        'closes', (tester) async {
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      final updates = tester
          .element(find.byType(TracksView))
          .read<UpdateCubit>();
      unawaited(openSegnoSettings());
      await tester.pumpAndSettle();
      unawaited(updates.startDownload());
      await tester.pump(const Duration(seconds: 20));
      expect(noticeSaid(AppNoticeId.updateReady), isFalse);
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
      expect(noticeSaid(AppNoticeId.updateReady), isTrue);
    });

    testWidgets('a build that lands staged under the Power screen is said '
        'once it goes', (tester) async {
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      final context = tester.element(find.byType(TracksView));
      final power = context.read<PowerCubit>()..open(_named);
      await tester.pumpAndSettle();
      unawaited(context.read<UpdateCubit>().startDownload());
      await tester.pumpAndSettle();
      expect(noticeSaid(AppNoticeId.updateReady), isFalse);
      power.dismiss();
      await tester.pumpAndSettle();
      expect(noticeSaid(AppNoticeId.updateReady), isTrue);
    });

    testWidgets('a ready message another one replaces is said again after '
        'it', (tester) async {
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      final updates = tester
          .element(find.byType(TracksView))
          .read<UpdateCubit>();
      unawaited(updates.startDownload());
      await tester.pump();
      await tester.pump();
      expect(noticeUp(tester, AppNoticeId.updateReady), isTrue);
      noticesOf(tester).show(Notice(id: 'other', title: (_) => 'Other'));
      expect(noticeUp(tester, AppNoticeId.updateReady), isFalse);
      await tester.pump(const Duration(seconds: 5));
      expect(noticeUp(tester, AppNoticeId.updateReady), isTrue);
      await tester.pumpAndSettle();
    });

    testWidgets('a build that lands staged under another explanation waits '
        'for it, and opening Updates settles it', (tester) async {
      _console(tester);
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      final updates = tester
          .element(find.byType(TracksView))
          .read<UpdateCubit>();
      noticesOf(tester)
          .show(Notice(id: 'other', explains: true, title: (_) => 'Other'));
      unawaited(updates.startDownload());
      await tester.pump();
      await tester.pump();
      expect(noticeUp(tester, AppNoticeId.updateReady), isFalse);
      await tester.pump(const Duration(seconds: 11));
      await tester.pump();
      expect(noticeUp(tester, AppNoticeId.updateReady), isTrue);
      unawaited(openUpdateSettings());
      await tester.pump();
      expect(noticeUp(tester, AppNoticeId.updateReady), isFalse);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
    });

    testWidgets('a build that lands staged behind a sheet is said once the '
        'sheet closes', (tester) async {
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      final updates = tester
          .element(find.byType(TracksView))
          .read<UpdateCubit>();
      final navigator = segnoNavigatorKey.currentState!
        ..push(
          PageRouteBuilder<void>(
            opaque: false,
            pageBuilder: (_, _, _) => const SizedBox(),
          ),
        );
      await tester.pumpAndSettle();
      unawaited(updates.startDownload());
      await tester.pump(const Duration(seconds: 20));
      expect(noticeSaid(AppNoticeId.updateReady), isFalse);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(noticeSaid(AppNoticeId.updateReady), isTrue);
    });

    testWidgets('a put-off version installed from USB still says it is ready', (
      tester,
    ) async {
      await settings.saveDismissedUpdateVersions({Version.parse('0.2.0')});
      final backend = _StagedUpdateBackend()..staged = Version.none;
      final updates = UpdateRepository(backend: backend);
      await pumpAppWithUpdates(tester, updates);
      updates.reportUsbInstall(UsbInstallReport.started);
      await tester.pump();
      backend.staged = Version.parse('0.2.0');
      updates
        ..reportUsbInstall(UsbInstallReport.staged)
        ..reportUsbInstall(UsbInstallReport.ended);
      await tester.pumpAndSettle();
      expect(noticeSaid(AppNoticeId.updateReady), isTrue);
    });

    testWidgets('a version put off is not said at the next start, but is when '
        'the player downloads it anyway', (tester) async {
      await settings.saveDismissedUpdateVersions({Version.parse('0.2.0')});
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _StagedUpdateBackend()),
      );
      expect(noticeSaid(AppNoticeId.updateReady), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());

      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      final updates = tester
          .element(find.byType(TracksView))
          .read<UpdateCubit>();
      unawaited(updates.startDownload());
      await tester.pumpAndSettle();
      expect(noticeSaid(AppNoticeId.updateReady), isTrue);
    });

    testWidgets('a build an earlier run staged says it is ready, not that '
        'it is available', (tester) async {
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _StagedUpdateBackend()),
      );
      expect(noticeSaid(AppNoticeId.updateReady), isTrue);
      expect(noticeSaid(AppNoticeId.update), isFalse);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('no ready message while Updates is open, which counts down '
        'to the restart', (tester) async {
      _console(tester);
      await pumpAppWithUpdates(
        tester,
        UpdateRepository(backend: _FakeUpdateBackend()),
      );
      final context = tester.element(find.byType(TracksView));
      final updates = context.read<UpdateCubit>();
      unawaited(openUpdateSettings());
      await tester.pumpAndSettle();
      unawaited(updates.startDownload());
      await tester.pump();
      await tester.pump();
      expect(find.text('Restarting in 10 s'), findsOneWidget);
      expect(noticeSaid(AppNoticeId.updateReady), isFalse);
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
      expect(noticeSaid(AppNoticeId.updateReady), isFalse);
    });

    testWidgets('no update toast on an unsupported platform', (tester) async {
      await pumpApp(tester, NoopMainScreenLink());
      expect(noticeSaid(AppNoticeId.update), isFalse);
    });

    testWidgets('closing the app closes the power button reader', (
      tester,
    ) async {
      final key = _PowerKey();
      await pumpApp(tester, NoopMainScreenLink(), powerKeySource: key);
      expect(key.closed, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      expect(key.closed, isTrue);
    });

    testWidgets('renders the looper as the home page in tracks', (
      tester,
    ) async {
      await pumpApp(tester, NoopMainScreenLink());
      expect(find.byType(LooperPage), findsOneWidget);
      expect(find.byType(TracksView), findsOneWidget);
    });

    testWidgets('keeps the fallback pedal repository stable across rebuilds', (
      tester,
    ) async {
      final firstClients = _passedClients(
        performanceRepository,
        own: addTearDown,
      );
      final secondClients = _passedClients(
        performanceRepository,
        own: addTearDown,
      );
      addTearDown(() => unawaited(secondClients.pedal.dispose()));
      var selected = firstClients;
      App buildApp() => App(
        console: testConsoleServices(),
        fxCatalogue: TestFxCatalogue(),
        guards: selected.guards,
        storage: selected.storage,
        pedalRepository: selected.pedal,
        updates: selected.updates,
        wifi: _unsupportedWifi,
        brightness: _unsupportedBrightness,
        displayOutputs: _unknownDisplays,
        touchCalibration: _unsupportedTouch,
        consoleFacts: selected.consoleFacts,
        mixSettings: testMixSettings(repository, settings: settings),
        repository: repository,
        controllerRepository: controllerRepository,
        midiDeviceRepository: midiDeviceRepository,
        settings: settings,
        readout: ReadoutRepository(link: NoopMainScreenLink()),
        sessionRepository: sessionRepository,
        performanceRepository: performanceRepository,
        backingRepository: testBackingRepository(),
      );
      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();
      final first = tester
          .element(find.byType(MaterialApp))
          .read<PedalRepository>();

      selected = secondClients;
      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();
      final second = tester
          .element(find.byType(MaterialApp))
          .read<PedalRepository>();

      expect(identical(first, second), isTrue);
      expect(identical(first, firstClients.pedal), isTrue);
    });

    testWidgets(
      'the stage Library mark opens the Library, and a footswitch returns',
      (tester) async {
        final sessionsRoot = Directory.systemTemp.createTempSync(
          'segno-app-sessions-',
        );
        addTearDown(() => sessionsRoot.delete(recursive: true));
        sessionRepository = SessionRepository(
          guards: GuardRegistry(),
          engine: FakeAudioEngine(),
          sessionsRoot: () async => sessionsRoot.path,
          syncDirectory: (_) {},
        );
        final link = FakePedalLink();
        final pedal = PedalRepository(link);
        link.hello();
        final clients = _passedClients(
          performanceRepository,
          pedal: pedal,
          own: addTearDown,
        );
        await tester.pumpWidget(
          App(
            console: testConsoleServices(),
            fxCatalogue: TestFxCatalogue(),
            guards: clients.guards,
            storage: clients.storage,
            pedalRepository: clients.pedal,
            updates: clients.updates,
            wifi: _unsupportedWifi,
            brightness: _unsupportedBrightness,
            displayOutputs: _unknownDisplays,
            touchCalibration: _unsupportedTouch,
            consoleFacts: clients.consoleFacts,
            mixSettings: testMixSettings(repository, settings: settings),
            repository: repository,
            controllerRepository: controllerRepository,
            midiDeviceRepository: midiDeviceRepository,
            settings: settings,
            readout: ReadoutRepository(link: NoopMainScreenLink()),
            sessionRepository: sessionRepository,
            performanceRepository: performanceRepository,
            backingRepository: testBackingRepository(),
          ),
        );
        watchNotices(tester);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        await tester.tap(find.byKey(const Key('stage_menu_button')));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.byKey(const Key('stage_menu_sessions')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const Key('library_page')), findsOneWidget);

        link.press(PedalButton.clear, down: true);
        await tester.pump();
        link.press(PedalButton.clear, down: false);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('library_page')), findsNothing);
        expect(find.byType(LooperPage), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(pedal.helloTimeout);
      },
    );

    testWidgets('always lands on the looper — no first-run gate', (
      tester,
    ) async {
      // The wizard and the needsSetup gate are gone; the app renders the looper
      // directly even with no saved audio config.
      final clients = _passedClients(performanceRepository, own: addTearDown);
      await tester.pumpWidget(
        App(
          console: testConsoleServices(),
          fxCatalogue: TestFxCatalogue(),
          guards: clients.guards,
          storage: clients.storage,
          pedalRepository: clients.pedal,
          updates: clients.updates,
          wifi: _unsupportedWifi,
          brightness: _unsupportedBrightness,
          displayOutputs: _unknownDisplays,
          touchCalibration: _unsupportedTouch,
          consoleFacts: clients.consoleFacts,
          mixSettings: testMixSettings(repository, settings: settings),
          repository: repository,
          controllerRepository: controllerRepository,
          midiDeviceRepository: midiDeviceRepository,
          settings: settings,
          readout: ReadoutRepository(link: NoopMainScreenLink()),
          sessionRepository: sessionRepository,
          performanceRepository: performanceRepository,
          backingRepository: testBackingRepository(),
        ),
      );
      watchNotices(tester);
      await tester.pumpAndSettle();

      expect(find.byType(LooperPage), findsOneWidget);
    });

    testWidgets('opens the waveform window on launch in tracks', (
      tester,
    ) async {
      final windowService = _RecordingWindowService();
      await pumpApp(tester, windowService);

      expect(windowService.openCalls, greaterThanOrEqualTo(1));
      expect(windowService.isOpen, isTrue);
      // A successful open shows no failure banner.
      expect(
        find.byKey(const Key('app_waveformWindowFailed_banner')),
        findsNothing,
      );
    });

    testWidgets('does not open the waveform window when it is disabled', (
      tester,
    ) async {
      await settings.saveShowWaveformWindow(value: false);
      final windowService = _RecordingWindowService();
      await pumpApp(tester, windowService);

      expect(windowService.openCalls, 0);
      expect(windowService.isOpen, isFalse);
    });

    testWidgets('right-click opens Settings; disabling the waveform window '
        'on Displays closes it', (tester) async {
      // The console's screen: shorter windows scroll Setup's pages.
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final windowService = _RecordingWindowService();
      await pumpApp(tester, windowService);
      expect(windowService.isOpen, isTrue);

      await tester.tap(
        find.byKey(const Key('tracks_settings_secondaryTap')),
        buttons: kSecondaryButton,
      );
      await tester.pumpAndSettle();
      expect(find.byType(SetupHomePage), findsOneWidget);

      // Disable the secondary waveform window from Displays; it closes
      // (Tracks is the only mode now, so the window follows this toggle).
      await tester.tap(find.byKey(const Key('setup_tile_displays')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('displays_waveform_switch')));
      await tester.pumpAndSettle();

      expect(windowService.isOpen, isFalse);

      // Back to the Setup home, then closed to the stage, so the open-route
      // guard resets for the next test. Setup opens as a sheet by default,
      // and the home's sheet stays drawn under the page's.
      await tester.tap(find.byKey(const Key('setup_leading')).last);
      await tester.pumpAndSettle();
      expect(find.byType(SetupHomePage), findsOneWidget);
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();

      // The layout never swaps — Tracks is the only mode.
      expect(find.byType(TracksView), findsOneWidget);
    });

    testWidgets('a performance request from a pedal reaches the recorder, '
        'which records on the drive chosen in Save to (SEG-147)', (
      tester,
    ) async {
      final mount = Directory.systemTemp.createTempSync('segno-app-usb-');
      addTearDown(() => mount.deleteSync(recursive: true));
      final usb = FakeUsbStorageClient(
        initial: [
          RemovableVolumeRecord(
            generation: 1,
            kname: 'sda1',
            fingerprint: 'SanDisk_Ultra_4C530001-1A2B-3C4D',
            label: 'SEGNO USB',
            fsType: 'exfat',
            mountPoint: mount.path,
            sizeBytes: 32000000000,
            status: RemovableVolumeRecordStatus.mounted,
            readOnly: false,
            writeBytesPerSecond: 16777216,
          ),
        ],
      );
      final storage = StorageRepository(
        guards: GuardRegistry(),
        client: usb,
        exportsRoot: () async => '/segno-app-test/exports',
        volumeSpace: (_) => null,
        storageIo: const le.NativeStorageIo(),
      );
      addTearDown(() => unawaited(storage.dispose()));
      await pumpApp(tester, NoopMainScreenLink(), storage: storage);
      final context = tester.element(find.byType(TracksView));
      final destination = context.read<RecordingDestinationCubit>();
      final control = context.read<ControlCubit>();
      await tester.runAsync(
        () => destination.choose(const StorageDestination.removable(1)),
      );
      await tester.pump();

      control.togglePerformanceRecord();
      // The arm does real file work between turns of the test's own clock.
      for (
        var i = 0;
        i < 100 && performanceRepository.armedDirectory == null;
        i++
      ) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      expect(
        performanceRepository.armedDirectory,
        startsWith(
          '${mount.path}/'
          '${PerformanceRecorderCubit.usbPerformancesDirectory}/',
        ),
      );
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('the drive chosen in Save to going says Save to is Internal '
        'now (#1177)', (tester) async {
      final usb = FakeUsbStorageClient(
        initial: [
          const RemovableVolumeRecord(
            generation: 1,
            kname: 'sda1',
            fingerprint: 'SanDisk_Ultra_4C530001-1A2B-3C4D',
            label: 'SEGNO USB',
            fsType: 'exfat',
            mountPoint: '/run/media/segno/1-SEGNO_USB',
            sizeBytes: 32000000000,
            status: RemovableVolumeRecordStatus.mounted,
            readOnly: false,
            writeBytesPerSecond: 16777216,
          ),
        ],
      );
      final storage = StorageRepository(
        guards: GuardRegistry(),
        client: usb,
        exportsRoot: () async => '/segno-app-test/exports',
        volumeSpace: (_) => null,
        storageIo: const le.NativeStorageIo(),
      );
      addTearDown(() => unawaited(storage.dispose()));
      await pumpApp(tester, NoopMainScreenLink(), storage: storage);
      final destination = tester
          .element(find.byType(TracksView))
          .read<RecordingDestinationCubit>();
      await tester.runAsync(
        () => destination.choose(const StorageDestination.removable(1)),
      );
      await tester.pump();
      expect(noticeUp(tester, AppNoticeId.saveToFellBack), isFalse);

      usb.detach(1);
      await tester.pumpAndSettle();

      expect(noticeSaid(AppNoticeId.saveToFellBack), isTrue);
      expect(
        destination.state.destination,
        const StorageDestination.internal(),
      );
      noticesOf(tester).clear(AppNoticeId.saveToFellBack);
      await tester.pumpAndSettle();
    });

    testWidgets('the Library opened from the stage reads the drives the '
        "app's storage repository reports (#1790)", (tester) async {
      final sessionsRoot = Directory.systemTemp.createTempSync(
        'segno-app-sessions-',
      );
      addTearDown(() => sessionsRoot.delete(recursive: true));
      sessionRepository = SessionRepository(
        guards: GuardRegistry(),
        engine: FakeAudioEngine(),
        sessionsRoot: () async => sessionsRoot.path,
        syncDirectory: (_) {},
      );
      final usb = FakeUsbStorageClient(
        initial: [
          const RemovableVolumeRecord(
            generation: 3,
            kname: 'sda1',
            fingerprint: 'SanDisk_Cruzer_Glide-B2B4-BBAC',
            label: 'SANDISK',
            fsType: 'vfat',
            mountPoint: '/run/media/segno/3-SANDISK',
            sizeBytes: 15667822592,
            status: RemovableVolumeRecordStatus.mounted,
            readOnly: false,
          ),
        ],
      );
      final storage = StorageRepository(
        guards: GuardRegistry(),
        client: usb,
        exportsRoot: () async => '/segno-app-test/exports',
        volumeSpace: (_) => null,
        storageIo: const le.NativeStorageIo(),
      );
      // Not awaited: a cancel awaited inside testWidgets never completes.
      addTearDown(() {
        unawaited(storage.dispose());
        unawaited(usb.dispose());
      });
      await pumpApp(tester, NoopMainScreenLink(), storage: storage);

      await tester.tap(find.byKey(const Key('stage_menu_button')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const Key('stage_menu_sessions')));
      await tester.pumpAndSettle();
      final library = tester.element(find.byKey(const Key('library_page')));

      expect(
        library.read<LibraryCubit>().state.volumes.map((v) => v.generation),
        [3],
      );

      segnoNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
    });

    testWidgets('an install that started in Mute starts in Record and is '
        'told once', (tester) async {
      final store = FakeKeyValueStore();
      await store.setString('looper.default_mode', 'mute');
      settings = SettingsRepository(store: store);
      await pumpApp(tester, NoopMainScreenLink());
      final control = tester
          .element(find.byType(TracksView))
          .read<ControlCubit>();
      expect(control.state.mode, InteractionMode.record);
      expect(noticeSaid(AppNoticeId.bootModeRetired), isTrue);

      // The next start has nothing to say.
      noticesOf(tester).clear(AppNoticeId.bootModeRetired);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await pumpApp(tester, NoopMainScreenLink());
      expect(noticeUp(tester, AppNoticeId.bootModeRetired), isFalse);
    });

    testWidgets('a fresh install starts with the default Custom map, the '
        'Tuner on a Hold of pedal 1, and stores that setup (#1908)', (
      tester,
    ) async {
      final store = FakeKeyValueStore();
      settings = SettingsRepository(store: store);
      await pumpApp(tester, NoopMainScreenLink());
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      final control = tester
          .element(find.byType(TracksView))
          .read<ControlCubit>();
      expect(control.state.pedalSetup, PedalSetup.fresh);
      expect(
        control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).hold,
        const ModeAction(InteractionMode.tuner),
      );
      expect(store.values['pedal.setup'], PedalSetup.fresh.encode());
    });

    testWidgets('an install that started in Record is not told anything', (
      tester,
    ) async {
      final store = FakeKeyValueStore();
      await store.setString('looper.default_mode', 'record');
      settings = SettingsRepository(store: store);
      await pumpApp(tester, NoopMainScreenLink());
      expect(noticeUp(tester, AppNoticeId.bootModeRetired), isFalse);
    });

    testWidgets('an install with paired Bluetooth devices is told once', (
      tester,
    ) async {
      final facts = FakeConsoleFactsClient(
        latency: Duration.zero,
        bluetoothPairings: 2,
      );
      await pumpApp(tester, NoopMainScreenLink(), consoleFacts: facts);
      expect(noticeSaid(AppNoticeId.bluetoothRetired), isTrue);
      expect(await settings.loadBluetoothRetiredNoticeShown(), isTrue);

      // The next start has nothing to say, though the pairings are still
      // there for a fallback to the previous system.
      noticesOf(tester).clear(AppNoticeId.bluetoothRetired);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await pumpApp(tester, NoopMainScreenLink(), consoleFacts: facts);
      expect(noticeUp(tester, AppNoticeId.bluetoothRetired), isFalse);
    });

    testWidgets('an install with no Bluetooth pairings is told nothing', (
      tester,
    ) async {
      await pumpApp(
        tester,
        NoopMainScreenLink(),
        consoleFacts: FakeConsoleFactsClient(latency: Duration.zero),
      );
      expect(noticeUp(tester, AppNoticeId.bluetoothRetired), isFalse);
      expect(await settings.loadBluetoothRetiredNoticeShown(), isFalse);
    });

    testWidgets('the S key opens Settings', (tester) async {
      await pumpApp(tester, NoopMainScreenLink());

      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.pumpAndSettle();
      expect(find.byType(SetupHomePage), findsOneWidget);

      // Close it so the open-route guard resets for the next test.
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
      expect(find.byType(SetupHomePage), findsNothing);
    });

    // The successor to the device-lost BANNER tests the toast rewrite
    // deleted (the closeout's D1 deferral): loss is a standing surface again
    // — `ConnectivityBanners` on the stage (#453) — so the coverage is
    // finally written against the real thing, end to end through the engine's
    // own `devicePresent` diff rather than against any stopgap.
    testWidgets(
      'a lost pinned device is a must-act message on the top bar, and '
      'leaves with a confirmation (#453, #1562)',
      (tester) async {
        const deviceBanner = Key('notice_bar_${AppNoticeId.deviceLost}');
        le.EngineSnapshot snapshot({required bool devicePresent}) =>
            le.EngineSnapshot(
              isRunning: true,
              sampleRate: 48000,
              bufferFrames: 128,
              framesProcessed: 0,
              xrunCount: 0,
              inputRms: 0,
              inputPeak: 0,
              outputRms: 0,
              latencyState: le.LatencyState.idle,
              measuredLatencyMs: -1,
              devicePresent: devicePresent,
            );

        // A repository whose refresh the test drives by hand, started with a
        // PINNED device before the app builds — `AudioSetupCubit` hydrates
        // the pinned id from `lastEngineConfig`, and only a pinned device is
        // supervised at all.
        final ticker = StreamController<void>.broadcast();
        addTearDown(() => unawaited(ticker.close()));
        final pinned = LooperRepository(engine: engine, ticker: ticker.stream);
        addTearDown(pinned.dispose);
        engine.nextSnapshot = snapshot(devicePresent: true);
        // At the warm-up buffer, so the reconnect opens no warm-up (#1533).
        pinned.startEngine(
          const EngineConfig(
            playbackDeviceId: 'out-1',
            bufferFrames: kWarmUpBufferFrames,
          ),
        );

        final windowService = _RecordingWindowService();
        final clients = _passedClients(performanceRepository, own: addTearDown);
        await tester.pumpWidget(
          App(
            console: testConsoleServices(),
            fxCatalogue: TestFxCatalogue(),
            guards: clients.guards,
            storage: clients.storage,
            pedalRepository: clients.pedal,
            updates: clients.updates,
            wifi: _unsupportedWifi,
            brightness: _unsupportedBrightness,
            displayOutputs: _unknownDisplays,
            touchCalibration: _unsupportedTouch,
            consoleFacts: clients.consoleFacts,
            mixSettings: testMixSettings(pinned),
            repository: pinned,
            controllerRepository: controllerRepository,
            midiDeviceRepository: midiDeviceRepository,
            settings: settings,
            readout: ReadoutRepository(link: windowService),
            sessionRepository: sessionRepository,
            performanceRepository: performanceRepository,
            backingRepository: testBackingRepository(),
          ),
        );
        watchNotices(tester);
        await tester.pumpAndSettle();

        // Present on the first tick: no condition, no banner.
        ticker.add(null);
        await tester.pump();
        expect(find.byKey(deviceBanner), findsNothing);

        // Unplug. The standing red banner appears...
        engine.nextSnapshot = snapshot(devicePresent: false);
        ticker.add(null);
        await tester.pump();
        await tester.pump();
        expect(find.byKey(deviceBanner), findsOneWidget);

        // ...and outlives every passing message's time.
        await tester.pump(const Duration(seconds: 30));
        expect(find.byKey(deviceBanner), findsOneWidget);
        expect(
          noticesOf(tester).state.banner?.notice.tone,
          NoticeTone.critical,
        );

        // Replug: the banner leaves on its own; restored stays a snack toast
        // (an event, not a condition).
        engine.nextSnapshot = snapshot(devicePresent: true);
        ticker.add(null);
        await tester.pump();
        await tester.pump();
        // Past the centre's cross-fade.
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(deviceBanner), findsNothing);
        expect(noticeSaid(AppNoticeId.deviceRestored), isTrue);

        // Let the snack's auto-close and removal animations run out so no
        // timer outlives the test.
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));
      },
    );

    testWidgets(
      'a reconnect that dropped a track is one warning toast naming it — '
      'not the restored snack, and never a bar (#1140)',
      (tester) async {
        const deviceBanner = Key('notice_bar_${AppNoticeId.deviceLost}');
        const materialBanner = Key(
          'notice_bar_${AppNoticeId.deviceMaterialCleared}',
        );
        le.EngineSnapshot snapshot({required bool devicePresent}) =>
            le.EngineSnapshot(
              isRunning: true,
              sampleRate: 48000,
              bufferFrames: 128,
              framesProcessed: 0,
              xrunCount: 0,
              inputRms: 0,
              inputPeak: 0,
              outputRms: 0,
              latencyState: le.LatencyState.idle,
              measuredLatencyMs: -1,
              devicePresent: devicePresent,
              // Every track present, so the startup replays (one-shot, length
              // presets) can confirm against the fake and the supervisor's
              // admission predicate holds the engine open for a reopen.
              tracks: List.generate(8, (_) => const le.TrackSnapshot.empty()),
            );
        final ticker = StreamController<void>.broadcast();
        addTearDown(() => unawaited(ticker.close()));
        final reconnectTicker = StreamController<void>.broadcast();
        addTearDown(() => unawaited(reconnectTicker.close()));
        final pinned = LooperRepository(
          engine: engine,
          ticker: ticker.stream,
          reconnectTicker: reconnectTicker.stream,
        );
        addTearDown(pinned.dispose);
        engine.nextSnapshot = snapshot(devicePresent: true);
        // At the warm-up buffer, so the reconnect opens no warm-up (#1533).
        pinned.startEngine(
          const EngineConfig(
            playbackDeviceId: 'out-1',
            bufferFrames: kWarmUpBufferFrames,
          ),
        );

        final clients = _passedClients(performanceRepository, own: addTearDown);
        await tester.pumpWidget(
          App(
            console: testConsoleServices(),
            fxCatalogue: TestFxCatalogue(),
            guards: clients.guards,
            storage: clients.storage,
            pedalRepository: clients.pedal,
            updates: clients.updates,
            wifi: _unsupportedWifi,
            brightness: _unsupportedBrightness,
            displayOutputs: _unknownDisplays,
            touchCalibration: _unsupportedTouch,
            consoleFacts: clients.consoleFacts,
            mixSettings: testMixSettings(pinned),
            repository: pinned,
            controllerRepository: controllerRepository,
            midiDeviceRepository: midiDeviceRepository,
            settings: settings,
            readout: ReadoutRepository(link: NoopMainScreenLink()),
            sessionRepository: sessionRepository,
            performanceRepository: performanceRepository,
            backingRepository: testBackingRepository(),
          ),
        );
        watchNotices(tester);
        await tester.pumpAndSettle();
        ticker.add(null);
        await tester.pump();

        // Unplug: the standing banner.
        engine.nextSnapshot = snapshot(devicePresent: false);
        ticker.add(null);
        await tester.pump();
        await tester.pump();
        expect(find.byKey(deviceBanner), findsOneWidget);

        // The device reappears and the engine reopens, keeping every loop but
        // track 3's (an edit on it was still pending at the loss).
        engine
          ..devices = const [
            le.AudioDevice(
              id: 'out-1',
              name: 'Scarlett 2i2',
              isDefault: false,
              isInput: false,
            ),
          ]
          ..reopenResult = (
            result: le.EngineResult.ok,
            outcome: le.ReopenOutcome.retainedPartial,
            droppedTracks: 1 << 2,
            openedRate: 0,
          );
        reconnectTicker.add(null);
        await tester.pump();
        expect(engine.reopenCalls, 1);
        expect(pinned.state.status.reopen?.droppedChannels, [2]);
        engine.nextSnapshot = snapshot(devicePresent: true);
        ticker.add(null);
        await tester.pump();
        await tester.pump();

        final audioSetup = tester
            .element(find.byType(TracksView))
            .read<AudioSetupCubit>();
        expect(
          audioSetup.state.deviceConnectivity,
          DeviceConnectivity.restoredPartial,
        );
        expect(find.byKey(deviceBanner), findsNothing);
        expect(find.byKey(materialBanner), findsNothing);
        expect(noticeSaid(AppNoticeId.deviceRestoredPartial), isTrue);
        expect(noticeUp(tester, AppNoticeId.deviceRestored), isFalse);
        // Retire the warning toast before the next episode (its auto-close
        // runs on the overlay the harness does not render), so a re-raise
        // below would register anew.
        noticesOf(tester).clear(AppNoticeId.deviceRestoredPartial);
        await tester.pump(const Duration(seconds: 12));
        expect(noticeUp(tester, AppNoticeId.deviceRestoredPartial), isFalse);

        // A later return the backend produces on its own (present 0 then 1,
        // no reconnect tick, nothing reopened) is a plain restore: the stale
        // "tracks dropped" toast must not come back, and no bar appears
        // (#1167).
        engine.nextSnapshot = snapshot(devicePresent: false);
        ticker.add(null);
        await tester.pump();
        await tester.pump();
        // The band's last message fades out before this one fades in.
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(deviceBanner), findsOneWidget);
        engine.nextSnapshot = snapshot(devicePresent: true);
        ticker.add(null);
        await tester.pump();
        await tester.pump();
        expect(engine.reopenCalls, 1);
        expect(find.byKey(deviceBanner), findsNothing);
        expect(find.byKey(materialBanner), findsNothing);
        expect(noticeUp(tester, AppNoticeId.deviceRestoredPartial), isFalse);
        expect(noticeSaid(AppNoticeId.deviceRestored), isTrue);

        await tester.pump(const Duration(seconds: 12));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));
      },
    );

    testWidgets('damaged MIDI clock settings are said, and Setup > MIDI leads '
        'to Clock & sync', (tester) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final damaged = SettingsRepository(
        store: FakeKeyValueStore()..values['midi.sync'] = '{bad',
      );
      final midi = MidiDeviceRepository(
        captures: FakeMidiCapture.new,
        loadSavedDevice: damaged.loadMidiDevice,
        saveSavedDevice: damaged.saveMidiDevice,
        pollInterval: Duration.zero,
      );
      final clients = _passedClients(performanceRepository, own: addTearDown);
      await tester.pumpWidget(
        App(
          console: testConsoleServices(),
          fxCatalogue: TestFxCatalogue(),
          guards: clients.guards,
          storage: clients.storage,
          pedalRepository: clients.pedal,
          updates: clients.updates,
          wifi: _unsupportedWifi,
          brightness: _unsupportedBrightness,
          displayOutputs: _unknownDisplays,
          touchCalibration: _unsupportedTouch,
          consoleFacts: clients.consoleFacts,
          mixSettings: testMixSettings(repository, settings: damaged),
          repository: repository,
          controllerRepository: controllerRepository,
          midiDeviceRepository: midi,
          settings: damaged,
          readout: ReadoutRepository(link: _RecordingWindowService()),
          sessionRepository: sessionRepository,
          performanceRepository: performanceRepository,
          backingRepository: testBackingRepository(),
        ),
      );
      watchNotices(tester);
      await tester.pumpAndSettle();
      expect(noticeSaid(AppNoticeId.midiSyncSettings), isTrue);

      unawaited(openMidiControls());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('midi_open_sync')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('midi_sync_page')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('midi_sync_page')), findsNothing);
      expect(find.byKey(const Key('midi_controls_page')), findsOneWidget);
    });

    testWidgets(
      'the loss warning stays up until every lost device in use is back',
      (tester) async {
        const pedal = MidiDevice(id: 'fcb1010', name: 'FCB1010');
        const keys = MidiDevice(id: 'keys', name: 'Keyboard');
        var enumerated = const <MidiDevice>[pedal, keys];
        // The keyboard is in use through a mapping, the pedal by selection.
        await tester.runAsync(
          () => settings.saveMidiConfiguration(
            jsonEncode({
              'version': 1,
              'enabled': true,
              'mappings': [
                MidiMapping(
                  id: 'k1',
                  source: MidiSource(
                    device: 'keys',
                    kind: ControllerSourceKind.midiCc,
                    number: 64,
                  ),
                  behavior: MidiBehavior.momentary,
                  controls: [
                    MidiParameterControl(
                      key: const TrackVolumeTarget(0).canonicalString(),
                      low: 0,
                      high: 1,
                    ),
                  ],
                ).toJson(),
              ],
            }),
          ),
        );
        final midi = MidiDeviceRepository(
          captures: () => FakeMidiCapture(devices: () => enumerated),
          loadSavedDevice: settings.loadMidiDevice,
          saveSavedDevice: settings.saveMidiDevice,
          pollInterval: Duration.zero,
        );
        await midi.select('fcb1010');

        final clients = _passedClients(performanceRepository, own: addTearDown);
        await tester.pumpWidget(
          App(
            console: testConsoleServices(),
            fxCatalogue: TestFxCatalogue(),
            guards: clients.guards,
            storage: clients.storage,
            pedalRepository: clients.pedal,
            updates: clients.updates,
            wifi: _unsupportedWifi,
            brightness: _unsupportedBrightness,
            displayOutputs: _unknownDisplays,
            touchCalibration: _unsupportedTouch,
            consoleFacts: clients.consoleFacts,
            mixSettings: testMixSettings(repository, settings: settings),
            repository: repository,
            controllerRepository: controllerRepository,
            midiDeviceRepository: midi,
            settings: settings,
            readout: ReadoutRepository(link: _RecordingWindowService()),
            sessionRepository: sessionRepository,
            performanceRepository: performanceRepository,
            backingRepository: testBackingRepository(),
          ),
        );
        watchNotices(tester);
        await tester.pumpAndSettle();

        Future<void> plug(List<MidiDevice> devices) async {
          enumerated = devices;
          midi.refresh();
          await tester.pump();
          await tester.pump();
        }

        await plug(const [keys]);
        await plug(const []);
        expect(noticeUp(tester, AppNoticeId.midiLost), isTrue);
        await plug(const [keys]);
        expect(noticeUp(tester, AppNoticeId.midiLost), isTrue);
        await plug(const [pedal, keys]);
        expect(noticeUp(tester, AppNoticeId.midiLost), isFalse);

        await tester.pump(const Duration(seconds: 10));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await midi.dispose();
      },
    );

    testWidgets(
      'a device not in use comes and goes unsaid, and leaves the loss '
      'warning of the device in use up',
      (tester) async {
        const pedal = MidiDevice(id: 'fcb1010', name: 'FCB1010');
        const keys = MidiDevice(id: 'keys', name: 'Keyboard');
        var enumerated = const <MidiDevice>[pedal, keys];
        final midi = MidiDeviceRepository(
          captures: () => FakeMidiCapture(devices: () => enumerated),
          loadSavedDevice: settings.loadMidiDevice,
          saveSavedDevice: settings.saveMidiDevice,
          pollInterval: Duration.zero,
        );
        await midi.select('fcb1010');

        final clients = _passedClients(performanceRepository, own: addTearDown);
        await tester.pumpWidget(
          App(
            console: testConsoleServices(),
            fxCatalogue: TestFxCatalogue(),
            guards: clients.guards,
            storage: clients.storage,
            pedalRepository: clients.pedal,
            updates: clients.updates,
            wifi: _unsupportedWifi,
            brightness: _unsupportedBrightness,
            displayOutputs: _unknownDisplays,
            touchCalibration: _unsupportedTouch,
            consoleFacts: clients.consoleFacts,
            mixSettings: testMixSettings(repository, settings: settings),
            repository: repository,
            controllerRepository: controllerRepository,
            midiDeviceRepository: midi,
            settings: settings,
            readout: ReadoutRepository(link: _RecordingWindowService()),
            sessionRepository: sessionRepository,
            performanceRepository: performanceRepository,
            backingRepository: testBackingRepository(),
          ),
        );
        watchNotices(tester);
        await tester.pumpAndSettle();

        // The keyboard has no mapping and is not shown: nothing is said.
        enumerated = const [pedal];
        midi.refresh();
        await tester.pump();
        await tester.pump();
        expect(noticeSaid(AppNoticeId.midiLost), isFalse);

        // The pedal goes; the keyboard's return does not take its warning.
        enumerated = const [];
        midi.refresh();
        await tester.pump();
        await tester.pump();
        expect(noticeUp(tester, AppNoticeId.midiLost), isTrue);
        enumerated = const [keys];
        midi.refresh();
        await tester.pump();
        await tester.pump();
        expect(noticeUp(tester, AppNoticeId.midiLost), isTrue);
        expect(noticeSaid(AppNoticeId.midiRestored), isFalse);

        await tester.pump(const Duration(seconds: 10));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await midi.dispose();
      },
    );

    testWidgets(
      'a lost MIDI controller flashes a transient toast and raises no '
      'standing bar; its return is a snack',
      (tester) async {
        // A lost MIDI controller is low-stakes — the loops keep playing — so
        // it is a transient toast, NOT the persistent banner a lost audio
        // interface gets (#453). Driven end to end through the repository's
        // own hotplug diff.
        const dev = MidiDevice(id: 'fcb1010', name: 'FCB1010');
        var enumerated = const <MidiDevice>[dev];

        final midi = MidiDeviceRepository(
          captures: () => FakeMidiCapture(devices: () => enumerated),
          loadSavedDevice: settings.loadMidiDevice,
          saveSavedDevice: settings.saveMidiDevice,
          pollInterval: Duration.zero,
        );
        // Pin the controller present before the app builds, so the shell's
        // MidiSetupCubit subscribes to a healthy connection.
        await midi.select('fcb1010');

        final windowService = _RecordingWindowService();
        final clients = _passedClients(performanceRepository, own: addTearDown);
        await tester.pumpWidget(
          App(
            console: testConsoleServices(),
            fxCatalogue: TestFxCatalogue(),
            guards: clients.guards,
            storage: clients.storage,
            pedalRepository: clients.pedal,
            updates: clients.updates,
            wifi: _unsupportedWifi,
            brightness: _unsupportedBrightness,
            displayOutputs: _unknownDisplays,
            touchCalibration: _unsupportedTouch,
            consoleFacts: clients.consoleFacts,
            mixSettings: testMixSettings(repository, settings: settings),
            repository: repository,
            controllerRepository: controllerRepository,
            midiDeviceRepository: midi,
            settings: settings,
            readout: ReadoutRepository(link: windowService),
            sessionRepository: sessionRepository,
            performanceRepository: performanceRepository,
            backingRepository: testBackingRepository(),
          ),
        );
        watchNotices(tester);
        await tester.pumpAndSettle();

        // Unplug: the transient lost toast registers...
        enumerated = const [];
        midi.refresh();
        await tester.pump();
        await tester.pump();
        expect(noticeSaid(AppNoticeId.midiLost), isTrue);

        // ...and never a standing bar. MIDI has no persistent surface, on
        // either the stage or the readout.
        expect(find.byKey(const Key('connectivity_banner_midi')), findsNothing);
        expect(
          find.byKey(const Key('connectivity_banner_device')),
          findsNothing,
        );

        // Replug: the lost toast is gone and the return is a snack.
        enumerated = const [dev];
        midi.refresh();
        await tester.pump();
        await tester.pump();
        expect(noticeUp(tester, AppNoticeId.midiLost), isFalse);
        expect(noticeSaid(AppNoticeId.midiRestored), isTrue);

        // Drain the toast timers so none outlives the test.
        await tester.pump(const Duration(seconds: 10));
        // Let the page cancel its subscriptions before the borrowed device
        // repository's teardown waits for its connection stream to close.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await midi.dispose();
      },
    );

    testWidgets(
      "the interface's own MIDI ports go and come back with it, said once "
      '(#860)',
      (tester) async {
        le.EngineSnapshot snapshot({required bool devicePresent}) =>
            le.EngineSnapshot(
              isRunning: true,
              sampleRate: 48000,
              bufferFrames: 128,
              framesProcessed: 0,
              xrunCount: 0,
              inputRms: 0,
              inputPeak: 0,
              outputRms: 0,
              latencyState: le.LatencyState.idle,
              measuredLatencyMs: -1,
              devicePresent: devicePresent,
            );
        final ticker = StreamController<void>.broadcast();
        addTearDown(() => unawaited(ticker.close()));
        // The host lists the interface by its card name; the engine calls it
        // by ALSA's generic one.
        engine.devices = const [
          le.AudioDevice(
            id: 'out-1',
            name: 'Scarlett 4i4 USB',
            isDefault: false,
            isInput: false,
          ),
        ];
        final pinned = LooperRepository(engine: engine, ticker: ticker.stream);
        addTearDown(pinned.dispose);
        engine.nextSnapshot = snapshot(devicePresent: true);
        pinned.startEngine(
          const EngineConfig(
            playbackDeviceId: 'out-1',
            bufferFrames: kWarmUpBufferFrames,
          ),
        );

        const port = MidiDevice(
          id: 'Scarlett 4i4 USB',
          name: 'Scarlett 4i4 USB MIDI 1',
        );
        var enumerated = const <MidiDevice>[port];
        final midi = MidiDeviceRepository(
          captures: () => FakeMidiCapture(devices: () => enumerated),
          loadSavedDevice: settings.loadMidiDevice,
          saveSavedDevice: settings.saveMidiDevice,
          pollInterval: Duration.zero,
        );
        await midi.select('Scarlett 4i4 USB');

        final clients = _passedClients(performanceRepository, own: addTearDown);
        await tester.pumpWidget(
          App(
            console: testConsoleServices(),
            fxCatalogue: TestFxCatalogue(),
            guards: clients.guards,
            storage: clients.storage,
            pedalRepository: clients.pedal,
            updates: clients.updates,
            wifi: _unsupportedWifi,
            brightness: _unsupportedBrightness,
            displayOutputs: _unknownDisplays,
            touchCalibration: _unsupportedTouch,
            consoleFacts: clients.consoleFacts,
            mixSettings: testMixSettings(pinned),
            repository: pinned,
            controllerRepository: controllerRepository,
            midiDeviceRepository: midi,
            settings: settings,
            readout: ReadoutRepository(link: _RecordingWindowService()),
            sessionRepository: sessionRepository,
            performanceRepository: performanceRepository,
            backingRepository: testBackingRepository(),
          ),
        );
        watchNotices(tester);
        await tester.pumpAndSettle();
        ticker.add(null);
        await tester.pump();

        // Unplugged: the MIDI port goes first, then the interface. The
        // interface's must-act message is the one thing said.
        enumerated = const [];
        midi.refresh();
        await tester.pump();
        await tester.pump();
        engine.nextSnapshot = snapshot(devicePresent: false);
        ticker.add(null);
        await tester.pump();
        await tester.pump();
        expect(
          noticesOf(tester).state.banner?.notice.id,
          AppNoticeId.deviceLost,
        );
        expect(noticeUp(tester, AppNoticeId.midiLost), isFalse);

        // Plugged back in: the interface first, then its port. One
        // confirmation.
        engine.nextSnapshot = snapshot(devicePresent: true);
        ticker.add(null);
        await tester.pump();
        await tester.pump();
        enumerated = const [port];
        midi.refresh();
        await tester.pump();
        await tester.pump();
        expect(noticeSaid(AppNoticeId.deviceRestored), isTrue);
        expect(noticeSaid(AppNoticeId.midiRestored), isFalse);
        expect(noticeUp(tester, AppNoticeId.midiLost), isFalse);

        await tester.pump(const Duration(seconds: 10));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await midi.dispose();
      },
    );

    /// Takes the failure toast back down before this test's tree goes away.
    ///
    /// `_showWaveformWindowFailedBanner` raises it with no `autoCloseDuration`,
    /// so it is manual-dismiss — nothing retires it on its own. And
    /// `toastification`'s manager is a GLOBAL that outlives the tree, while
    /// `resetAppToastsForTest` in setUp only clears THIS module's registry, not
    /// the item still live in that manager. A toast left standing here is
    /// therefore not this test's problem but the next one's: the following
    /// test's `showAppToast` renders into the dead overlay and its banner is
    /// never found. Ordering hid it — the toast test happens to be declared
    /// first — until a randomised seed put it last.
    Future<void> dismissFailureToast(WidgetTester tester) async {
      noticesOf(tester).clear(AppNoticeId.waveformFailed);
      // Past the removal animation and the overlay teardown it schedules.
      await tester.pump(const Duration(seconds: 10));
    }

    testWidgets(
      'a window that never readies is attempted ONCE, and the failure is on '
      'the cubit the Display face reads',
      (tester) async {
        final windowService = _RecordingWindowService(openResult: false);
        await pumpApp(tester, windowService);

        // The shell both writes the failure and listens for changes, so a
        // listener that fired on the flag going UP would re-enter the sync
        // that raised it — two attempts and two toasts for one failure.
        expect(windowService.openCalls, 1);
        // No frames streamed to a window that never readied.
        await tester.pump(const Duration(milliseconds: 40));
        expect(windowService.pushCalls, 0);

        final waveform = tester
            .element(find.byType(MaterialApp).first)
            .read<WaveformWindowCubit>();
        expect(waveform.state.openFailed, isTrue);
        expect(waveform.state.enabled, isTrue);

        await dismissFailureToast(tester);
      },
    );

    testWidgets(
      'clearing the failure IS the retry — one more attempt, not two',
      (tester) async {
        final windowService = _RecordingWindowService(openResult: false);
        await pumpApp(tester, windowService);
        expect(windowService.openCalls, 1);

        tester
            .element(find.byType(MaterialApp).first)
            .read<WaveformWindowCubit>()
            .retryOpen();
        await tester.pumpAndSettle();

        expect(windowService.openCalls, 2);

        // Two failed opens, but ONE toast: they share an id, so the second
        // `showAppToast` dismissed the first. Taking it down is not tidiness —
        // see [dismissFailureToast].
        await dismissFailureToast(tester);
      },
    );

    testWidgets(
      'shows a banner when the waveform window fails to open',
      (tester) async {
        final windowService = _RecordingWindowService(openResult: false);
        await pumpApp(tester, windowService);

        expect(
          find.byKey(const Key('app_waveformWindowFailed_banner')),
          findsOneWidget,
        );
        // No frames are streamed to a window that never readied.
        await tester.pump(const Duration(milliseconds: 40));
        expect(windowService.pushCalls, 0);
      },
      // Toast, not a widget. These notifications moved to toastification,
      // which renders into an overlay this harness does not provide, so the
      // old widget-key assertions can never match. Coverage is rebuilt with
      // the persistent-surface work — see #453.
      skip: true,
    );

    testWidgets('pushes a fresh readout snapshot when control state changes', (
      tester,
    ) async {
      _console(tester);
      final windowService = _RecordingWindowService();
      await pumpApp(tester, windowService);

      // The first tick composes the boot snapshot from the live cubits.
      await tester.pump(const Duration(milliseconds: 40));
      expect(windowService.readouts, isNotEmpty);
      expect(windowService.readouts.last.mode, 'record');

      // A mode change must reach the second screen on the next tick: the
      // snapshot is recomposed from cubit state every tick, and the real
      // service's `==` diff then forwards exactly the changed ones.
      tester
          .element(find.byType(LooperPage))
          .read<ControlCubit>()
          .setMode(InteractionMode.fx);
      await tester.pump(const Duration(milliseconds: 40));
      expect(windowService.readouts.last.mode, 'fx');

      // The bank rides the wire too (re-added for the readout's v2 bank
      // pair): a BANK switch must reach the second screen the same way.
      expect(windowService.readouts.last.activeBank, 0);
      tester
          .element(find.byType(LooperPage))
          .read<ControlCubit>()
          .browseBank(1);
      await tester.pump(const Duration(milliseconds: 40));
      expect(windowService.readouts.last.activeBank, 1);
    });

    testWidgets("on FX mode's Inputs the readout follows an instrument's name "
        '(SEG-298)', (tester) async {
      _console(tester);
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        isRunning: true,
        devicePresent: true,
        inputChannels: 0,
      );
      void instrument(String name) => repository.setInstrumentSources([
        LiveSource.instrument(slot: 0, instrument: 'piano', name: name),
      ]);
      final ticks = StreamController<void>.broadcast();
      addTearDown(ticks.close);
      repository = LooperRepository(engine: engine, ticker: ticks.stream)
        ..startEngine(const EngineConfig());
      addTearDown(repository.dispose);
      final windowService = _RecordingWindowService();
      await pumpApp(tester, windowService);
      instrument('Keys');
      repository.setMonitorEffects(
        input: kInstrumentSourceBase,
        effects: [BuiltInEffect(type: TrackEffectType.drive, slotId: 'd')],
      );
      Future<void> tick() async {
        ticks.add(null);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
      }

      await tick();
      final control =
          tester.element(find.byType(LooperPage)).read<ControlCubit>()
            ..setMode(InteractionMode.fx)
            ..switchFootFxDomain();
      await tick();
      String job() => windowService.readouts.last.pedals!.pedals
          .firstWhere((pedal) => pedal.name == 'Track 1')
          .job;
      expect(job(), 'Turn Keys chain off');

      final before = control.state;
      instrument('Organ');
      await tick();
      expect(control.state, before, reason: 'the controls did not change');
      expect(job(), 'Turn Organ chain off');
    });

    testWidgets("in Custom the readout's Undo drops the track's name when only "
        'the clear history changes (SEG-167)', (tester) async {
      _console(tester);
      const take = le.TrackSnapshot(
        state: le.TrackState.playing,
        volume: 1,
        muted: false,
        lengthFrames: 48000,
        undoDepth: 0,
        rms: 0,
        peak: 0,
      );
      engine
        ..nextSnapshot = engine.nextSnapshot.copyWith(
          tracks: [
            take,
            take,
            for (var c = 2; c < 8; c++) const le.TrackSnapshot.empty(),
          ],
        )
        ..undoRestoresClearResult = true;
      final ticks = StreamController<void>.broadcast();
      addTearDown(ticks.close);
      repository = LooperRepository(engine: engine, ticker: ticks.stream);
      addTearDown(repository.dispose);
      final windowService = _RecordingWindowService();
      await pumpApp(tester, windowService);
      final control = tester
          .element(find.byType(LooperPage))
          .read<ControlCubit>();
      control
        ..emit(
          control.state.copyWith(
            pedalSetup: control.state.pedalSetup.withCustom(
              PedalButton.undo,
              bank: 0,
              pair: const ControlGesturePair(
                press: CommandAction(ControlCommand.undo),
              ),
            ),
          ),
        )
        ..setMode(InteractionMode.custom);
      await tester.pump(const Duration(milliseconds: 40));
      String undoJob() => windowService.readouts.last.pedals!.pedals
          .firstWhere((pedal) => pedal.name == 'Undo')
          .job;
      expect(undoJob(), 'Undo TRACK 1');

      // Undo would now restore track 2, though track 1 is selected.
      final before = control.state;
      repository.clear(channel: 1);
      ticks.add(null);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(control.state, before, reason: 'the controls did not change');
      expect(undoJob(), 'Undo');
    });

    testWidgets("in Custom the readout's Undo drops the track's name once a "
        'Bounce cleared its sources (SEG-64)', (tester) async {
      _console(tester);
      final ticks = StreamController<void>.broadcast();
      addTearDown(ticks.close);
      repository = LooperRepository(engine: engine, ticker: ticks.stream);
      addTearDown(repository.dispose);
      final windowService = _RecordingWindowService();
      await pumpApp(tester, windowService);
      final control = tester
          .element(find.byType(LooperPage))
          .read<ControlCubit>();
      control
        ..emit(
          control.state.copyWith(
            pedalSetup: control.state.pedalSetup.withCustom(
              PedalButton.undo,
              bank: 0,
              pair: const ControlGesturePair(
                press: CommandAction(ControlCommand.undo),
              ),
            ),
          ),
        )
        ..setMode(InteractionMode.custom);
      await tester.pump(const Duration(milliseconds: 40));
      String undoJob() => windowService.readouts.last.pedals!.pedals
          .firstWhere((pedal) => pedal.name == 'Undo')
          .job;
      expect(undoJob(), 'Undo TRACK 1');

      engine.bounceGroups[(0, redo: false)] = const le.BounceGroup(
        destination: 2,
        sources: {0, 1},
        whole: true,
      );
      ticks.add(null);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(undoJob(), 'Undo');
    });

    testWidgets('the readout knows when the console is dimmed (#1654)', (
      tester,
    ) async {
      final windowService = _RecordingWindowService();
      await pumpApp(tester, windowService);
      await tester.pump(const Duration(milliseconds: 40));
      expect(windowService.readouts.last.dimmed, isFalse);

      final idle = tester.element(find.byType(LooperPage)).read<IdleDimCubit>();
      await idle.setSeconds(120);
      await tester.pump(const Duration(seconds: 121));
      await tester.pump(const Duration(milliseconds: 40));
      expect(windowService.readouts.last.dimmed, isTrue);

      windowService.activity.add(null);
      await tester.pump(const Duration(milliseconds: 40));
      expect(windowService.readouts.last.dimmed, isFalse);
    });

    testWidgets('the readout knows when High contrast is on (SEG-250)', (
      tester,
    ) async {
      final windowService = _RecordingWindowService();
      await pumpApp(tester, windowService);
      await tester.pump(const Duration(milliseconds: 40));
      expect(windowService.highContrast, isFalse);

      final contrast = tester
          .element(find.byType(LooperPage))
          .read<HighContrastCubit>();
      await contrast.setEnabled(value: true);
      await tester.pump(const Duration(milliseconds: 40));
      expect(windowService.highContrast, isTrue);
    });

    testWidgets('a shutdown phase change reaches an otherwise idle readout', (
      tester,
    ) async {
      // Construct the writer under the widget clock so startup completes here.
      settings = SettingsRepository(store: FakeKeyValueStore());
      final windowService = _RecordingWindowService();
      var haltCalls = 0;
      await pumpApp(tester, windowService, powerOff: () async => haltCalls++);
      await tester.pump(const Duration(milliseconds: 40));
      expect(windowService.readouts.last.goodbye, ReadoutGoodbye.none);

      final power = tester.element(find.byType(LooperPage)).read<PowerCubit>()
        ..open(_named);
      await tester.pump(const Duration(milliseconds: 40));
      // Power options keep the track display (#1553).
      expect(power.state.phase, PowerPhase.options);
      expect(windowService.readouts.last.goodbye, ReadoutGoodbye.none);

      await tester.pump(PowerCubit.turnedHold);
      final written = Completer<void>();
      power.shutDown(_named, save: () => written.future);
      await tester.pump(const Duration(milliseconds: 40));
      expect(power.state.step, PowerStep.writeSession);
      // A save that is not slow yet keeps it too.
      expect(windowService.readouts.last.goodbye, ReadoutGoodbye.none);

      await tester.pump(PowerCubit.slowSave);
      expect(power.state.slow, isTrue);
      expect(windowService.readouts.last.goodbye, ReadoutGoodbye.saving);
      expect(
        windowService.readouts.last.savingStep,
        ReadoutSavingStep.writeSession,
      );
      expect(windowService.readouts.last.savingProgress, 0.5);

      written.complete();
      await tester.pump(const Duration(milliseconds: 40));
      expect(power.state.phase, PowerPhase.goodbye);
      expect(
        windowService.readouts.last.goodbye,
        ReadoutGoodbye.safeToSwitchOff,
      );
      await tester.pump(const Duration(seconds: 2));
      expect(haltCalls, 1);
    });

    testWidgets('a failed readout is retried while the rig remains idle', (
      tester,
    ) async {
      final window = _RecordingWindowService()..failNextReadoutPushes = 1;
      await pumpApp(tester, window);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.pump(const Duration(milliseconds: 40));
      expect(window.readouts.length, greaterThanOrEqualTo(2));
      expect(window.deliveredReadouts, isNotEmpty);
      expect(window.deliveredReadouts.last, window.readouts.first);
    });

    testWidgets('a late failed readout cannot invalidate a newer delivery', (
      tester,
    ) async {
      _console(tester);
      final window = _RecordingWindowService();
      await pumpApp(tester, window);
      await tester.pump(const Duration(milliseconds: 40));
      final control = tester
          .element(find.byType(LooperPage))
          .read<ControlCubit>();
      window
        ..failNextReadoutPushes = 1
        ..readoutFailDelay = const Duration(milliseconds: 200);
      control.setMode(InteractionMode.fx);
      await tester.pump(const Duration(milliseconds: 40));
      control.setMode(InteractionMode.record);
      await tester.pump(const Duration(milliseconds: 40));
      final composed = window.readouts.length;
      expect(window.deliveredReadouts.last.mode, 'record');
      await tester.pump(const Duration(milliseconds: 300));
      expect(window.readouts, hasLength(composed));
      expect(window.deliveredReadouts.last.mode, 'record');
    });

    testWidgets('does not rebuild the readout while nothing has changed', (
      tester,
    ) async {
      final windowService = _RecordingWindowService();
      await pumpApp(tester, windowService);

      // One frame to compose and push the boot snapshot.
      await tester.pump(const Duration(milliseconds: 40));
      expect(windowService.readouts, isNotEmpty);
      final composed = windowService.readouts.length;

      // Ten more frames with no state moving under it. The real service's
      // `==` diff would drop these anyway — the point here is that they are
      // never BUILT: composing a readout allocates eight track records, one
      // record per monitored input and every localized name on both, thirty
      // times a second, to throw all of it away (#898).
      await tester.pump(const Duration(milliseconds: 400));

      expect(
        windowService.readouts.length,
        composed,
        reason: 'the readout was recomposed for frames nothing had changed in',
      );
    });

    group('the gate under a PLAYING rig', () {
      // The case that matters, and the one an idle rig cannot show. A loop
      // that is merely playing publishes a NEW `LooperState` on every single
      // poll: the master playhead advances on the transport and every track's
      // `peak` moves, and both are part of `LooperState ==`, so the poll's
      // `next == _last` dedupe never suppresses anything. A gate written as
      // `identical(state, previous)` therefore falls through on every tick
      // and rebuilds the readout 30x/s — in exactly the performing case it
      // was written to spare.
      //
      // The repair is NOT to drop `peak` from `Track`'s equality: the meters
      // are fed through it, and they would all go flat with no error. The
      // gate narrows to what the readout draws instead — which is neither the
      // playhead nor the levels.
      le.EngineSnapshot playing({
        required int position,
        required double peak,
        bool muted = false,
        le.TrackState state = le.TrackState.playing,
        int inputChannel = 0,
        int lengthFrames = 96000,
        int sampleRate = 48000,
        int masterLengthFrames = 96000,
        int loopBars = 0,
        double tempoBpm = 0,
        le.TempoSource tempoSource = le.TempoSource.none,
        int tsNum = 4,
        List<le.TrackSnapshot>? tracks,
      }) => le.EngineSnapshot(
        isRunning: true,
        sampleRate: sampleRate,
        bufferFrames: 128,
        inputChannels: 2,
        outputChannels: 2,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        devicePresent: true,
        masterLengthFrames: masterLengthFrames,
        masterPositionFrames: position,
        loopBars: loopBars,
        tempoBpm: tempoBpm,
        tempoSource: tempoSource,
        tsNum: tsNum,
        tracks:
            tracks ??
            [
              le.TrackSnapshot(
                state: state,
                volume: 0.8,
                muted: muted,
                lengthFrames: lengthFrames,
                // The selected track's own playhead is what the second screen
                // follows; a plain track's equals the master's.
                positionFrames: position,
                undoDepth: 0,
                rms: peak / 2,
                peak: peak,
                lanes: [
                  le.LaneSnapshot(
                    inputChannel: inputChannel,
                    outputMask: 3,
                    volume: 1,
                    muted: false,
                    lengthFrames: 96000,
                    rms: 0,
                    peak: 0,
                  ),
                ],
              ),
            ],
      );

      /// Boots the app on a repository whose poll the test drives by hand.
      Future<({_RecordingWindowService window, StreamController<void> ticker})>
      pumpPlaying(WidgetTester tester, {le.EngineSnapshot? snapshot}) async {
        final ticker = StreamController<void>.broadcast();
        addTearDown(() => unawaited(ticker.close()));
        final driven = LooperRepository(engine: engine, ticker: ticker.stream);
        addTearDown(driven.dispose);
        engine.nextSnapshot = snapshot ?? playing(position: 0, peak: 0.1);

        final window = _RecordingWindowService();
        final clients = _passedClients(performanceRepository, own: addTearDown);
        await tester.pumpWidget(
          App(
            console: testConsoleServices(),
            fxCatalogue: TestFxCatalogue(),
            guards: clients.guards,
            storage: clients.storage,
            pedalRepository: clients.pedal,
            updates: clients.updates,
            wifi: _unsupportedWifi,
            brightness: _unsupportedBrightness,
            displayOutputs: _unknownDisplays,
            touchCalibration: _unsupportedTouch,
            consoleFacts: clients.consoleFacts,
            mixSettings: testMixSettings(driven),
            repository: driven,
            controllerRepository: controllerRepository,
            midiDeviceRepository: midiDeviceRepository,
            settings: settings,
            readout: ReadoutRepository(link: window),
            sessionRepository: sessionRepository,
            performanceRepository: performanceRepository,
            backingRepository: testBackingRepository(),
          ),
        );
        watchNotices(tester);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 40));
        return (window: window, ticker: ticker);
      }

      testWidgets('a moving playhead and moving levels compose nothing', (
        tester,
      ) async {
        final rig = await pumpPlaying(tester);
        expect(rig.window.readouts, isNotEmpty);
        final composed = rig.window.readouts.length;

        // Twenty polls of a loop going round: a fresh projection every time,
        // and not one fact the readout draws among the differences.
        for (var i = 1; i <= 20; i++) {
          engine.nextSnapshot = playing(
            position: i * 4000,
            peak: 0.1 + i / 100,
          );
          rig.ticker.add(null);
          await tester.pump(const Duration(milliseconds: 40));
        }

        expect(
          rig.window.readouts.length,
          composed,
          reason:
              'the readout was recomposed for a moving playhead and moving '
              'levels — the gate is comparing whole LooperStates again',
        );
      });

      testWidgets('a growing take composes nothing either', (tester) async {
        // While a take records, `lengthFrames` is the write head and grows
        // every poll. The readout draws the state, not the length, so the
        // gate must not reopen on it.
        final rig = await pumpPlaying(tester);
        engine.nextSnapshot = playing(
          position: 0,
          peak: 0.1,
          state: le.TrackState.recording,
          lengthFrames: 4000,
        );
        rig.ticker.add(null);
        await tester.pump(const Duration(milliseconds: 40));
        final composed = rig.window.readouts.length;
        expect(rig.window.readouts.last.selected!.state, 'recording');

        for (var i = 2; i <= 20; i++) {
          engine.nextSnapshot = playing(
            position: i * 4000,
            peak: 0.2,
            state: le.TrackState.recording,
            lengthFrames: i * 4000,
          );
          rig.ticker.add(null);
          await tester.pump(const Duration(milliseconds: 40));
        }
        expect(
          rig.window.readouts.length,
          composed,
          reason: 'the readout was recomposed for a growing take',
        );
      });

      testWidgets("the selected track's waveform is copied once per lap, "
          'not once per poll', (tester) async {
        // The repository owns the copy (see `readTrackWaveform`): a merely
        // playing track is re-read at each wrap, not at each frame the
        // second display is sent.
        final rig = await pumpPlaying(tester);
        // Sweep one full lap after the take was first seen at position 0.
        for (var i = 1; i <= 11; i++) {
          engine.nextSnapshot = playing(position: i * 8000, peak: 0.2);
          rig.ticker.add(null);
          await tester.pump(const Duration(milliseconds: 40));
        }
        engine.nextSnapshot = playing(position: 4000, peak: 0.2);
        rig.ticker.add(null);
        await tester.pump(const Duration(milliseconds: 40));

        final frames = rig.window.pushCalls;
        final reads = engine.trackVisualReads;
        for (var i = 1; i <= 10; i++) {
          engine.nextSnapshot = playing(position: 4000 + i * 8000, peak: 0.2);
          rig.ticker.add(null);
          await tester.pump(const Duration(milliseconds: 40));
        }
        expect(rig.window.pushCalls, greaterThan(frames));
        expect(
          engine.trackVisualReads,
          reads,
          reason:
              'a swept, merely playing track was copied out of the engine '
              'again mid-lap',
        );

        // The wrap re-reads: the engine has rewritten the buffer once more.
        engine.nextSnapshot = playing(position: 2000, peak: 0.2);
        rig.ticker.add(null);
        await tester.pump(const Duration(milliseconds: 40));
        expect(engine.trackVisualReads, reads + 1);
      });

      testWidgets('equal-name selection sends each track waveform and its '
          'own phase; an empty selection sends silence', (tester) async {
        final waveformEngine = _WaveformAudioEngine();
        waveformEngine.trackSamples.addAll({
          0: Float32List.fromList([0.125, 0.5, 0.25]),
          1: Float32List.fromList([0.75, 0.25, 0.625, 0.125]),
        });
        engine = waveformEngine;
        final rig = await pumpPlaying(
          tester,
          snapshot: playing(
            position: 12000, // Master phase 1/8 differs from both tracks.
            peak: 0.1,
            tracks: const [
              le.TrackSnapshot(
                state: le.TrackState.playing,
                volume: 0.8,
                muted: false,
                lengthFrames: 96000,
                positionFrames: 24000,
                undoDepth: 0,
                rms: 0.1,
                peak: 0.2,
              ),
              le.TrackSnapshot(
                state: le.TrackState.playing,
                volume: 0.8,
                muted: false,
                lengthFrames: 192000,
                positionFrames: 144000,
                undoDepth: 0,
                rms: 0.1,
                peak: 0.2,
              ),
              le.TrackSnapshot.empty(),
            ],
          ),
        );
        expect(rig.window.waveforms.last.samples, [0.125, 0.5, 0.25]);
        expect(rig.window.waveforms.last.progress, closeTo(0.25, 1e-9));
        final tracks = tester
            .element(find.byType(LooperPage))
            .read<TracksCubit>();
        await tracks.rename(1, tracks.state.nameOf(0));
        await tester.pump(const Duration(milliseconds: 100));
        final frames = rig.window.pushCalls;

        tester
            .element(find.byType(LooperPage))
            .read<ControlCubit>()
            .selectTrack(1);
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          rig.window.pushCalls,
          greaterThan(frames),
          reason:
              'the label matched, so the cursor move never reached the '
              'second screen',
        );
        expect(rig.window.waveforms.last.selectedTrack, tracks.state.nameOf(0));
        expect(rig.window.waveforms.last.samples, [0.75, 0.25, 0.625, 0.125]);
        expect(rig.window.waveforms.last.progress, closeTo(0.75, 1e-9));

        tester
            .element(find.byType(LooperPage))
            .read<ControlCubit>()
            .selectTrack(2);
        await tester.pump(const Duration(milliseconds: 100));
        expect(rig.window.waveforms.last.selectedTrack, tracks.state.nameOf(2));
        expect(rig.window.waveforms.last.samples, isEmpty);
        expect(rig.window.waveforms.last.progress, 0);
      });

      testWidgets('a fact the readout DOES draw still gets through', (
        tester,
      ) async {
        final rig = await pumpPlaying(tester);
        expect(rig.window.readouts.last.selected!.muted, isFalse);

        // Muted rides the readout, so this must survive the narrowing that
        // drops the playhead and the levels.
        engine.nextSnapshot = playing(position: 8000, peak: 0.9, muted: true);
        rig.ticker.add(null);
        await tester.pump(const Duration(milliseconds: 40));

        expect(
          rig.window.readouts.last.selected!.muted,
          isTrue,
          reason: 'the gate swallowed a fact the second screen draws',
        );
      });

      testWidgets('completed duration and established grid changes refresh '
          'the selected bar count', (tester) async {
        final rig = await pumpPlaying(
          tester,
          snapshot: playing(position: 0, peak: 0.1, loopBars: 1),
        );
        expect(rig.window.readouts.last.selected!.bars, 1);

        // Same state and multiple: only the completed duration changes.
        engine.nextSnapshot = playing(
          position: 0,
          peak: 0.1,
          loopBars: 1,
          lengthFrames: 192000,
        );
        rig.ticker.add(null);
        await tester.pump(const Duration(milliseconds: 40));
        expect(rig.window.readouts.last.selected!.bars, 2);

        engine.nextSnapshot = playing(
          position: 0,
          peak: 0.1,
          loopBars: 1,
          masterLengthFrames: 192000,
          lengthFrames: 192000,
        );
        rig.ticker.add(null);
        await tester.pump(const Duration(milliseconds: 40));
        expect(rig.window.readouts.last.selected!.bars, 1);

        engine.nextSnapshot = playing(
          position: 0,
          peak: 0.1,
          loopBars: 3,
          masterLengthFrames: 192000,
          lengthFrames: 192000,
        );
        rig.ticker.add(null);
        await tester.pump(const Duration(milliseconds: 40));
        expect(rig.window.readouts.last.selected!.bars, 3);
      });

      testWidgets('without a master loop the selected bars follow tempo, '
          'signature and sample rate availability', (tester) async {
        le.EngineSnapshot snapshot({
          double bpm = 120,
          int numerator = 4,
          int sampleRate = 48000,
          le.TempoSource source = le.TempoSource.manual,
        }) => playing(
          position: 0,
          peak: 0.1,
          masterLengthFrames: 0,
          tempoBpm: bpm,
          tempoSource: source,
          tsNum: numerator,
          sampleRate: sampleRate,
        );
        final rig = await pumpPlaying(tester, snapshot: snapshot());
        expect(rig.window.readouts.last.selected!.bars, 1);

        Future<void> publish(le.EngineSnapshot next, int bars) async {
          engine.nextSnapshot = next;
          rig.ticker.add(null);
          await tester.pump(const Duration(milliseconds: 40));
          expect(rig.window.readouts.last.selected!.bars, bars);
        }

        await publish(snapshot(bpm: 240), 2);
        await publish(snapshot(bpm: 240, numerator: 2), 4);
        await publish(snapshot(bpm: 240, numerator: 2, sampleRate: 96000), 2);
        await publish(
          snapshot(
            bpm: 240,
            numerator: 2,
            sampleRate: 96000,
            source: le.TempoSource.none,
          ),
          0,
        );
        await publish(snapshot(bpm: 240, numerator: 2, sampleRate: 96000), 2);
        await publish(snapshot(bpm: 240, numerator: 2, sampleRate: 0), 0);
        await publish(snapshot(bpm: 240, numerator: 2, sampleRate: 96000), 2);
      });

      testWidgets('the recording state reaches the readout', (tester) async {
        final rig = await pumpPlaying(tester);
        final before = rig.window.readouts.last;
        engine.nextSnapshot = playing(
          position: 0,
          peak: 0.1,
          state: le.TrackState.recording,
        );
        rig.ticker.add(null);
        await tester.pump(const Duration(milliseconds: 40));
        expect(rig.window.readouts.last.selected!.state, 'recording');
        expect(rig.window.readouts.last.mode, before.mode);
      });

      testWidgets('a burst of polls is rate-limited but never DROPPED', (
        tester,
      ) async {
        // The rate limit is not a decimator, and the difference is the whole
        // point: `looperState` is deduped, so an emit is a CHANGE, not a
        // tick. A rig that stops, clears or undoes emits once and then goes
        // quiet — drop that one and the second screen keeps the pre-stop
        // playhead until something else happens to move.
        final rig = await pumpPlaying(tester);
        final frames = rig.window.pushCalls;

        // Two changes inside one frame period: the first opens the frame, the
        // second arrives with the gate shut.
        engine.nextSnapshot = playing(position: 24000, peak: 0.3);
        rig.ticker.add(null);
        await tester.pump();
        engine.nextSnapshot = playing(position: 48000, peak: 0.4);
        rig.ticker.add(null);
        await tester.pump();

        expect(
          rig.window.pushCalls - frames,
          1,
          reason: 'the rate limit let a burst through unthrottled',
        );

        // ...and the held one lands on the trailing edge, carrying the LAST
        // state rather than the one that happened to arrive on an even tick.
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          rig.window.waveforms.last.progress,
          closeTo(0.5, 1e-9),
          reason: 'a change was swallowed instead of held — 48000/96000',
        );
      });

      testWidgets('a cursor move reaches the window on a SILENT rig', (
        tester,
      ) async {
        // Nothing is added to the ticker here on purpose: the poll is deduped
        // and this rig is not moving, so it emits nothing at all. The label
        // is not looper state, so if the timer does not carry it the second
        // screen keeps naming the wrong track indefinitely.
        final rig = await pumpPlaying(tester);
        final before = rig.window.waveforms.last.selectedTrack;

        tester
            .element(find.byType(LooperPage))
            .read<ControlCubit>()
            .selectTrack(1);
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          rig.window.waveforms.last.selectedTrack,
          isNot(before),
          reason: 'the cursor moved and the second screen never heard about it',
        );
      });

      testWidgets('a frame lost in flight is re-sent on a still rig', (
        tester,
      ) async {
        // Frames are produced by events now, not by a timer, so a lost one
        // has nothing behind it: the poll is deduped and this rig stops
        // moving after the single change below. The old unconditional 33 ms
        // push healed this implicitly; the re-queue is what replaces it.
        final rig = await pumpPlaying(tester);
        final frames = rig.window.pushCalls;
        rig.window.failNextWaveformPushes = 1;

        engine.nextSnapshot = playing(position: 24000, peak: 0.3);
        rig.ticker.add(null);
        await tester.pump();
        expect(rig.window.pushCalls - frames, 1);

        await tester.pump(const Duration(milliseconds: 100));
        expect(
          rig.window.pushCalls - frames,
          greaterThan(1),
          reason: 'a dropped frame was never re-sent, and nothing else would',
        );
        expect(
          rig.window.waveforms.last.progress,
          closeTo(0.25, 1e-9),
          reason: 'the re-sent frame carried the wrong state — 24000/96000',
        );
      });

      testWidgets('a late failure never re-sends a superseded frame', (
        tester,
      ) async {
        final rig = await pumpPlaying(tester);
        rig.window
          ..failNextWaveformPushes = 1
          ..failDelay = const Duration(milliseconds: 200);

        // Frame A goes out and will reject long after the fact.
        engine.nextSnapshot = playing(position: 24000, peak: 0.3);
        rig.ticker.add(null);
        await tester.pump();

        // Frame B lands cleanly in the meantime.
        engine.nextSnapshot = playing(position: 72000, peak: 0.5);
        rig.ticker.add(null);
        await tester.pump(const Duration(milliseconds: 60));
        expect(rig.window.waveforms.last.progress, closeTo(0.75, 1e-9));

        // A's rejection arrives. Re-sending it now would put an older
        // playhead on screen as the last word — and this rig has gone quiet,
        // so nothing would ever correct it.
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          rig.window.waveforms.last.progress,
          closeTo(0.75, 1e-9),
          reason: 'a stale frame was re-sent over a newer one that had landed',
        );
      });

      testWidgets('a re-announced window is re-seeded with a frame', (
        tester,
      ) async {
        // The service clears its own send diffs on the ready ping, but a
        // waveform frame is only produced by an EVENT and this rig is not
        // moving — so without an explicit request the reclaimed window shows
        // an empty waveform beside a live readout, indefinitely.
        final rig = await pumpPlaying(tester);
        final frames = rig.window.pushCalls;
        final readouts = rig.window.readouts.length;

        rig.window.ready.add(null);
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          rig.window.pushCalls,
          greaterThan(frames),
          reason: 'a reclaimed window was never sent a waveform frame',
        );
        expect(
          rig.window.readouts.length,
          greaterThan(readouts),
          reason: 'a reclaimed window was never re-sent the readout',
        );
      });

      testWidgets('the waveform keeps following the poll', (tester) async {
        final rig = await pumpPlaying(tester);
        final frames = rig.window.pushCalls;

        for (var i = 1; i <= 10; i++) {
          engine.nextSnapshot = playing(position: i * 4000, peak: 0.2);
          rig.ticker.add(null);
          await tester.pump(const Duration(milliseconds: 40));
        }

        expect(
          rig.window.pushCalls,
          greaterThan(frames),
          reason:
              "the waveform must keep ticking — the gate is the readout's "
              'alone, and a frozen waveform means the playhead died',
        );
      });
    });

    testWidgets(
      'booted with the pinned device absent, the stage holds one strip that '
      'opens the Device page (#1270 Part 5)',
      (tester) async {
        // The fake engine reports stopped with no devices, so the pinned
        // config is absent and the recovery cubit waits (and would auto-start
        // on arrival). pump (not pumpAndSettle) — the cubit holds a periodic
        // poll.
        final clients = _passedClients(performanceRepository, own: addTearDown);
        await tester.pumpWidget(
          App(
            console: testConsoleServices(),
            fxCatalogue: TestFxCatalogue(),
            guards: clients.guards,
            storage: clients.storage,
            pedalRepository: clients.pedal,
            updates: clients.updates,
            wifi: _unsupportedWifi,
            brightness: _unsupportedBrightness,
            displayOutputs: _unknownDisplays,
            touchCalibration: _unsupportedTouch,
            consoleFacts: clients.consoleFacts,
            mixSettings: testMixSettings(repository, settings: settings),
            repository: repository,
            controllerRepository: controllerRepository,
            midiDeviceRepository: midiDeviceRepository,
            settings: settings,
            readout: ReadoutRepository(link: NoopMainScreenLink()),
            sessionRepository: sessionRepository,
            performanceRepository: performanceRepository,
            backingRepository: testBackingRepository(),
            audioRecoveryConfig: const EngineConfig(playbackDeviceId: 'absent'),
          ),
        );
        watchNotices(tester);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump();
        // The band's last message fades out before this one fades in.
        await tester.pump(const Duration(milliseconds: 200));

        // One message for one cause: the must-act line, with no
        // engine-stopped message beside it.
        expect(find.text('Waiting for the audio interface'), findsOneWidget);
        expect(
          noticesOf(tester).state.banners.map((shown) => shown.notice.id),
          [AppNoticeId.deviceLost],
        );

        await pressNoticeAction(tester, AppNoticeId.deviceLost);
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(DevicePage), findsOneWidget);

        // Unmount so the recovery poll stops with the test.
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('"Use it" on an interface with no input drafts it without the '
        'absent input (SEG-315)', (tester) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      le.AudioDevice output(String id, String name) =>
          le.AudioDevice(id: id, name: name, isDefault: false, isInput: false);
      engine.devices = [output(':0,0', 'Built-in')];
      final clients = _passedClients(performanceRepository, own: addTearDown);
      await tester.pumpWidget(
        App(
          console: testConsoleServices(),
          fxCatalogue: TestFxCatalogue(),
          guards: clients.guards,
          storage: clients.storage,
          pedalRepository: clients.pedal,
          updates: clients.updates,
          wifi: _unsupportedWifi,
          brightness: _unsupportedBrightness,
          displayOutputs: _unknownDisplays,
          touchCalibration: _unsupportedTouch,
          consoleFacts: clients.consoleFacts,
          mixSettings: testMixSettings(repository, settings: settings),
          repository: repository,
          controllerRepository: controllerRepository,
          midiDeviceRepository: midiDeviceRepository,
          settings: settings,
          readout: ReadoutRepository(link: NoopMainScreenLink()),
          sessionRepository: sessionRepository,
          performanceRepository: performanceRepository,
          backingRepository: testBackingRepository(),
          savedAudioConfig: const StoredAudioConfig(
            sampleRate: 48000,
            bufferFrames: 128,
            playbackDeviceId: ':2,0',
            captureDeviceId: ':2,1',
          ),
        ),
      );
      watchNotices(tester);
      await tester.pump();
      final audio = tester
          .element(find.byType(Navigator).first)
          .read<AudioSetupCubit>();
      expect(audio.state.captureDeviceId, ':2,1');

      engine.devices = [
        output(':0,0', 'Built-in'),
        output(':3,0', 'Output box'),
      ];
      audio.refreshDevices();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await pressNoticeAction(tester, AppNoticeId.audioPlugged);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(find.byType(DevicePage), findsOneWidget);
      expect(audio.state.draft?.playbackDeviceId, ':3,0');
      expect(audio.state.draft?.captureDeviceId, '');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('macOS PlatformMenuBar survives MaterialApp theme rebuild and '
        'DevTools select-widget override without remounting', (tester) async {
      // Regression for #614: PlatformMenuBar inside MaterialApp.builder
      // remounted when the inspector override flipped, tripping the
      // single-delegate lock assertion.
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('flutter/menu'),
            (_) async => null,
          );

      try {
        await pumpApp(tester, NoopMainScreenLink());

        expect(find.byKey(const Key('segno_platform_menu')), findsOneWidget);

        // Theme change rebuilds MaterialApp (context.watch on
        // HighContrastCubit).
        await tester
            .element(find.byType(MaterialApp))
            .read<HighContrastCubit>()
            .toggle();
        await tester.pump();

        // DevTools "Select Widget Mode" flips this notifier on WidgetsApp.
        WidgetsBinding.instance.debugShowWidgetInspectorOverrideNotifier.value =
            true;
        await tester.pump();
        WidgetsBinding.instance.debugShowWidgetInspectorOverrideNotifier.value =
            false;
        await tester.pump();

        expect(find.byKey(const Key('segno_platform_menu')), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        // Must clear before the test binding's invariant check (addTearDown
        // runs too late).
        debugDefaultTargetPlatformOverride = null;
        WidgetsBinding.instance.debugShowWidgetInspectorOverrideNotifier.value =
            false;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('flutter/menu'),
              null,
            );
      }
    });
  });
}

/// The app's notice centre.
NoticesCubit noticesOf(WidgetTester tester) => tester
    .element(find.byType(LooperPage, skipOffstage: false))
    .read<NoticesCubit>();

/// Whether a notice with [id] is up right now: the top bar's message, a
/// must-act message (on screen or waiting behind another), or a track's.
bool noticeUp(WidgetTester tester, String id) {
  final state = noticesOf(tester).state;
  if (state.held) return false;
  return state.message?.notice.id == id ||
      state.banners.any((shown) => shown.notice.id == id) ||
      state.tracks.values.any((shown) => shown.notice.id == id);
}

/// Every notice up right now, as its English title: the top bar's message,
/// the must-act messages (shown or waiting) and the tracks'. Empty while the
/// Power screen holds them.
List<String> noticeTitles(WidgetTester tester) {
  final state = noticesOf(tester).state;
  if (state.held) return const [];
  final l10n = lookupAppLocalizations(const Locale('en'));
  return [
    for (final shown in [
      ?state.message,
      ...state.banners,
      ...state.tracks.values,
    ])
      shown.notice.title(l10n),
  ];
}

/// The must-act recoveries up right now that offer Retry, most pressing
/// first.
List<Notice> _retries(WidgetTester tester) {
  final state = noticesOf(tester).state;
  if (state.held) return const [];
  final ranked = [...state.banners]
    ..sort(
      (a, b) => (b.notice.tone.index * 1000000 + b.serial).compareTo(
        a.notice.tone.index * 1000000 + a.serial,
      ),
    );
  return [
    for (final shown in ranked)
      if (shown.notice.action?.id case final id?
          when id.endsWith('_${AppNoticeId.retry}'))
        shown.notice,
  ];
}

/// Whether a recovery offers Retry right now.
bool retryUp(WidgetTester tester) => _retries(tester).isNotEmpty;

/// Presses Retry on the recovery [id], or on the most pressing one. The
/// console shows one must-act message at a time, and the test rig's engine
/// never starts, so its engine-stopped message would stand in front of a
/// recovery on screen; the press goes to the message's own action.
Future<void> tapRetry(WidgetTester tester, [String? id]) async {
  final retries = _retries(tester);
  final notice = id == null
      ? retries.first
      : retries.firstWhere((notice) => notice.id == id);
  notice.action!.onPressed();
  await tester.pump();
}

/// Every notice the app under test showed since it was pumped, so a test
/// that settles after the press still sees a message that has gone by.
NoticeLog? _noticeLog;

/// Starts recording the app's notices; call right after pumping an [App].
void watchNotices(WidgetTester tester) {
  final previous = _noticeLog;
  if (previous != null) unawaited(previous.close());
  final log = NoticeLog(noticesOf(tester));
  _noticeLog = log;
  addTearDown(() {
    if (identical(_noticeLog, log)) _noticeLog = null;
    unawaited(log.close());
  });
}

/// The English titles of every notice shown since [watchNotices].
List<String> get saidTitles => _noticeLog!.titles;

/// Whether a notice with [id] was shown since [watchNotices].
bool noticeSaid(String id) => _noticeLog!.said(id);

/// The tracks a notice with [id] was shown on since [watchNotices].
List<int> noticeTracks(String id) => _noticeLog!.tracksOf(id);

/// Presses the action of the notice [id] that is up: the one fix, or with
/// [secondary] the way to put it off. The console shows one message at a
/// time and the test rig's engine never starts, so its engine-stopped
/// message can stand in front of the one under test; the press goes to the
/// message's own action.
///
/// A passing message may have gone by the time a test settles; its action
/// is the one it showed.
Future<void> pressNoticeAction(
  WidgetTester tester,
  String id, {
  bool secondary = false,
}) async {
  final notice = _noticeLog!.shown.lastWhere((notice) => notice.id == id);
  (secondary ? notice.secondary : notice.action)!.onPressed();
  await tester.pump();
}

/// Sizes the test view as the console's 1920 x 1080 screen.
void _console(WidgetTester tester) {
  tester.view
    ..physicalSize = const Size(1920, 1080)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
