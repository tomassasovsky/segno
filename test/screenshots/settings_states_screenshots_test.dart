@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:brightness_client/brightness_client.dart';
import 'package:brightness_repository/brightness_repository.dart';
import 'package:console_facts_client/console_facts_client.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/appliance/cubit/display_brightness_cubit.dart';
import 'package:segno/appliance/cubit/idle_dim_cubit.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/midi_setup_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/audio_setup/view/device_page.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/fx/fx_pedal_assignments_page.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/performance/cubit/recording_destination_cubit.dart';
import 'package:segno/session/cubit/session_cubit.dart';
import 'package:segno/settings/settings.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno/tuner/cubit/tuner_cubit.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:segno/update/usb/cubit/usb_update_cubit.dart';
import 'package:segno/update/usb/usb_update_package.dart';
import 'package:segno/visualizer/cubit/waveform_window_cubit.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';
import 'package:update_repository/update_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';
import 'package:wifi_client/wifi_client.dart';
import 'package:wifi_repository/wifi_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/standard_palettes.dart';
import '../helpers/test_log.dart';
import '../helpers/text_fit.dart';
import '../settings/touch_calibration/fake_touch_calibration_client.dart';
import 'screenshot_settings.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockMidiDevices extends Mock implements MidiDeviceRepository;

class _MockUsbUpdateCubit extends MockCubit<UsbUpdateState>
    implements UsbUpdateCubit;

class _MockStorage extends Mock implements StorageRepository;

class _MockBackingCubit extends MockCubit<BackingCubitState>
    implements BackingCubit;

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockRecorder extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

class _MockUpdateCubit extends MockCubit<UpdateState> implements UpdateCubit;

/// What the appliance reports about its own build. A real [UpdateCubit] over
/// the unsupported backend knows neither its version nor its channel, and the
/// About face correctly drops the row that would have said so — which makes
/// for a golden of the empty case rather than of the face.
final _consoleBuild = UpdateState(
  supported: true,
  channel: 'experimental',
  currentVersion: Version.parse('0.1.0'),
);

/// What the host reports for `AUDIO / settings-device`: an 18-in interface
/// listed in both directions, and the built-in pair. Both sides carry their
/// real channel counts, which is the fact the engine was never asking
/// miniaudio for.
const _previewDevices = <AudioDevice>[
  AudioDevice(
    id: 'scarlett-out',
    name: 'Scarlett 18i20',
    isDefault: false,
    isInput: false,
    outputChannels: 20,
  ),
  AudioDevice(
    id: 'scarlett-in',
    name: 'Scarlett 18i20',
    isDefault: false,
    isInput: true,
    inputChannels: 18,
  ),
  AudioDevice(
    id: 'builtin-out',
    name: 'Built-in audio',
    isDefault: true,
    isInput: false,
    outputChannels: 2,
  ),
  AudioDevice(
    id: 'builtin-in',
    name: 'Built-in audio',
    isDefault: true,
    isInput: true,
    inputChannels: 2,
  ),
];

/// What the engine reports while the Scarlett is open — the figures the Status
/// tab reads, and the device name the Device row falls back to.
const _previewStatus = EngineStatus(
  isConnected: true,
  deviceName: 'Scarlett 18i20',
  sampleRate: 48000,
  bufferFrames: 128,
  inputChannels: 18,
  outputChannels: 20,
  devicePresent: true,
  latencyState: LatencyState.done,
  measuredLatencyMs: 7.42,
  recordOffsetFrames: 64,
  // Its own loopback, on the inputs past its jacks.
  excludedInputMask: 3 << 18,
);

/// A rig with a Master insert carrying two effects — enough for the assign
/// list to have chains, slots and a bound target to draw.
const _master = FxAddress(stage: FxStage.output);

final _masterChain = <TrackEffect>[
  BuiltInEffect(type: TrackEffectType.drive, slotId: 'slot-drive'),
  BuiltInEffect(type: TrackEffectType.reverb, slotId: 'slot-reverb'),
];

/// The preview's theme — the app's own surface tokens over the app's own
/// display face.
///
/// The face was `Roboto` until #533: the harness loads Flutter's cached Roboto
/// for `MaterialIcons`' sake, and naming it here meant every console preview
/// was drawn in a typeface the product does not ship. That cost more than
/// letterforms — Roboto's cache subset has no `→`, so the Signal cards' routing
/// lines came out as tofu boxes in a golden whose entire job is to be
/// eyeballed against the mockups.
ThemeData _theme() => ThemeData(
  fontFamily: SurfaceTheme.displayFont,
  brightness: Brightness.dark,
  extensions: [
    ...standardPalettes,
    SurfaceTheme.dark,
    routingGraphThemeFromSurface(SurfaceTheme.dark),
    SpacingTheme.standard,
    NoticeTheme.standard,
  ],
);

/// The pen 29 study's radio: The Studio up, a saved network out of range, and
/// four others. Each switch reaches one of the eight accepted screens.
class _PreviewWifiClient implements WifiClient {
  new({
    this.enabled = true,
    this.connected = true,
    this.internet = true,
    this.holdJoins = false,
    this.refuse,
    this.joining = false,
    this.wired,
    this.wiredInternet = true,
  });

  /// The Ethernet port, null with no cable in it.
  final WiredStatus? wired;
  final bool wiredInternet;

  final bool enabled;
  final bool connected;
  final bool internet;

  /// A join never ends, so the Connecting dialog stays up.
  final bool holdJoins;

  /// Why every join fails, or null when joins succeed.
  final WifiJoinError? refuse;

  /// NetworkManager is bringing The Studio back by itself.
  final bool joining;

  @override
  bool get isSupported => true;

  /// Holds [status] open until completed, when set.
  Completer<void>? statusGate;

  @override
  Future<WifiStatus> status() async {
    await statusGate?.future;
    final up = enabled && connected;
    return WifiStatus(
      supported: true,
      enabled: enabled,
      connected: up,
      connecting: enabled && !up && joining,
      ssid: up || joining ? 'The Studio' : '',
      ip: up ? '192.168.1.42' : '',
      signal: -42,
      autoConnect: const {'The Studio': true, 'Venue backstage': false},
      lastSsid: 'The Studio',
      wired: wired,
    );
  }

  @override
  Future<List<WifiNetwork>> scan() async => const [
    WifiNetwork(ssid: 'The Studio', signal: -42, secured: true, saved: true),
    WifiNetwork(ssid: 'Rehearsal Room', signal: -50, secured: true),
    WifiNetwork(ssid: 'Guest Wi-Fi', signal: -64, secured: false),
    WifiNetwork(
      ssid: 'Venue backstage',
      signal: 0,
      secured: true,
      saved: true,
      inRange: false,
    ),
    WifiNetwork(ssid: 'Phone hotspot', signal: -78, secured: true),
  ];

  @override
  Stream<void> changes() => const Stream.empty();

  @override
  Future<void> connect(String ssid, {String? psk}) async {
    if (holdJoins) await Completer<void>().future;
    final reason = refuse;
    if (reason != null) {
      throw WifiHelperException(
        'segno-wifi-ctl: join failed',
        join: reason,
        restored: 'The Studio',
      );
    }
  }

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> forget(String ssid) async {}

  @override
  Future<void> setEnabled({required bool enabled}) async {}

  @override
  Future<void> setAutoConnect(String ssid, {required bool enabled}) async {}

  @override
  Future<void> changePassword(String ssid, String psk) async {}

  @override
  Future<bool> checkConnectivity() async => internet;

  @override
  Future<bool> checkWiredConnectivity() async => wiredInternet;

  @override
  Future<void> holdReconnects({required bool hold}) async {}
}

/// The Settings pages and the FX pedal assignments in the states worth
/// checking by eye (a list open, a refusal, an update in each phase).
/// Renders only with `--update-goldens`, like the other suites here;
/// each page's resting state is in `settings_destinations_screenshots_test`.
void main() {
  late TempoSettings tempoOwner;
  setUpAll(() {
    registerFallbackValue(const EngineConfig());
    registerFallbackValue(MonitorMode.off);
  });

  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  Future<void> size(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  /// The providers the app gives every page from `App`, which a preview has
  /// to stand up itself.
  ({
    ControlCubit control,
    PedalCubit pedal,
    MidiSetupCubit midi,
    LooperRepository looper,
    LooperBloc bloc,
    TracksCubit tracks,
    RecordTimingCubit quantize,
    InputsCubit inputs,
    AudioSetupCubit audio,
    TempoCubit tempo,
    RecordSettings options,
    MonitorCubit monitor,
  })
  controlProviders(
    WidgetTester tester, {
    MidiConnection connection = const MidiConnection(),
    LooperState looperState = const LooperState(),
    EngineStatus status = _previewStatus,
  }) {
    final looper = _MockLooperRepository();
    registerFallbackValue(<FxControlReach>[]);
    when(() => looper.fxReachFits(any())).thenReturn(true);
    when(() => looper.sessionRevision).thenReturn(0);
    when(() => looper.bounceRevision).thenReturn(0);
    stubScreenshotSettings(looper);
    when(() => looper.recordStartSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => looper.clickModeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => looper.clickVolumeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => looper.recordTimingFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => looper.lengthSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => looper.inputSetup).thenReturn(const InputSetup.empty());
    when(() => looper.laneCount(any())).thenAnswer((call) {
      final channel = call.positionalArguments.first as int;
      return looper.state.tracks
              .where((track) => track.channel == channel)
              .firstOrNull
              ?.lanes
              .length ??
          0;
    });
    when(() => looper.fxReplayConfirmed).thenAnswer(
      (_) => const Stream<({int mixGeneration, int sessionRevision})>.empty(),
    );
    final looperStates = StreamController<LooperState>.broadcast();
    addTearDown(looperStates.close);
    when(() => looper.monitorChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => looper.monitorParamChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => looper.looperState).thenAnswer((_) => looperStates.stream);
    when(() => looper.rigReplaced).thenAnswer((_) => const Stream.empty());
    when(() => looper.mixSettingsSnapshot).thenReturn(MixSettingsSnapshot());
    when(() => looper.masterGain).thenReturn(1);
    when(() => looper.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.mixGeneration).thenReturn(0);
    var looperNow = LooperState(
      tracks: [for (var i = 0; i < 8; i++) Track(channel: i)],
      outputBusCount: 1,
      status: status,
    );
    when(() => looper.state).thenAnswer((_) => looperNow);
    // A status that owes its record offset is settled at once: the loopback
    // measurement does not return (#1541), and setting the offset settles it.
    when(() => looper.setRecordOffset(any())).thenAnswer((_) {
      looperNow = LooperState(
        tracks: looperNow.tracks,
        outputBusCount: looperNow.outputBusCount,
        status: EngineStatus(
          isConnected: status.isConnected,
          deviceName: status.deviceName,
          sampleRate: status.sampleRate,
          bufferFrames: status.bufferFrames,
          inputChannels: status.inputChannels,
          outputChannels: status.outputChannels,
          devicePresent: status.devicePresent,
          excludedInputMask: status.excludedInputMask,
          latencyState: status.latencyState,
          measuredLatencyMs: status.measuredLatencyMs,
          recordOffsetFrames: status.recordOffsetFrames,
        ),
      );
      return EngineResult.ok;
    });
    when(looper.measureLoopbackLatency)
        .thenAnswer((_) async => const LatencyResult(LatencyOutcome.timedOut));
    when(looper.allMonitors).thenReturn(const {});
    when(
      () => looper.setMonitorInputMode(
        input: any(named: 'input'),
        mode: any(named: 'mode'),
      ),
    ).thenReturn(EngineResult.ok);
    when(looper.allLaneChains).thenReturn(const {});
    when(looper.allTrackChains).thenReturn(const {});
    when(() => looper.trackEffects(any())).thenReturn(const []);
    when(() => looper.outputEffects(0)).thenAnswer((_) => _masterChain);
    when(() => looper.allTracksEffects).thenReturn(const []);
    when(() => looper.outputChainEnabled(any())).thenReturn(true);
    when(() => looper.allTracksChainEnabled).thenReturn(true);
    when(looper.allOutputChains).thenReturn(const {});
    // What `AUDIO / settings-device` draws: an interface the host reports in
    // both directions with its real channel counts, and the built-in pair.
    when(looper.devices).thenReturn(_previewDevices);
    when(() => looper.fxRoomAt(any(), any())).thenReturn(1 << 30);
    // The device opens what it is asked for at the rate it already runs:
    // the negotiation the refused banner reports.
    when(() => looper.applyAudioConfig(any())).thenReturn(
      const AudioApplyResult(
        status: AudioApplyStatus.applied,
        result: EngineResult.ok,
      ),
    );
    when(looper.detectLoopback).thenReturn(
      const LoopbackInfo(
        available: true,
        kind: LoopbackKind.virtualDevice,
        deviceName: 'Scarlett 18i20',
      ),
    );
    // The saved config the cubit hydrates from — this is how the Scarlett is
    // the PINNED device without the preview having to open one.
    when(looper.stopEngine).thenReturn(EngineResult.ok);
    when(() => looper.startEngine(any())).thenReturn(EngineResult.ok);
    when(() => looper.lastEngineConfig).thenReturn(
      const EngineConfig(
        sampleRate: 48000,
        bufferFrames: 128,
        playbackDeviceId: 'scarlett-out',
        captureDeviceId: 'scarlett-in',
      ),
    );

    final devices = _MockMidiDevices();
    final connections = StreamController<MidiConnection>.broadcast();
    final activity = StreamController<void>.broadcast();
    addTearDown(connections.close);
    addTearDown(activity.close);
    when(() => devices.connections).thenAnswer((_) => connections.stream);
    when(() => devices.activity).thenAnswer((_) => activity.stream);
    when(() => devices.connection).thenReturn(connection);

    final settings = SettingsRepository(store: FakeKeyValueStore());
    final performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: FakeAudioEngine(),
      exportsRoot: () async => '.',
    );
    addTearDown(performance.dispose);
    final pedalRepository = PedalRepository(NoopPedalLink());
    final pedal = PedalCubit(pedal: pedalRepository);
    addTearDown(pedal.close);
    final fxPersistence = FxChainPersistence(looper: looper);
    final mixSettings = testMixSettings(looper, settings: settings);
    addTearDown(() => unawaited(mixSettings.close()));
    final ownedFade = testFadeSettings();
    final control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      fxPersistence: fxPersistence,
      looper: looper,
      mixSettings: mixSettings,
      pedal: pedalRepository,
      settings: settings,
      performance: performance,
      fadeSettings: ownedFade,
      ownedValues: OwnedValuePort(
        looper: looper,
        clickVolume: FakeClickVolumeControl(),
        clickMode: FakeClickModeControl(),
        recordStart: FakeRecordStartControl(),
        decay: FakeDecayControl(),
        oneShot: FakeOneShotControl(),
        recordLength: FakeRecordLengthControl(),
        recordTiming: FakeRecordTimingControl(),
        fade: ownedFade,
      ),
      tunerSettings: TunerSettings(settings: settings),
    );
    final midi = MidiSetupCubit(repository: devices);
    // The Loop settings providers. A mock bloc rather than a real one over
    // the mock repository: these previews exist to pin a specific transport,
    // and a real bloc would only ever show the repository's defaults.
    final bloc = _MockLooperBloc();
    whenListen(
      bloc,
      const Stream<LooperState>.empty(),
      initialState: looperState,
    );
    when(() => bloc.state).thenReturn(looperState);
    tempoOwner = TempoSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    final closeTempoOwner = tempoOwner.close;
    addTearDown(() => unawaited(closeTempoOwner()));
    unawaited(tempoOwner.recordStartOwner.load());
    final tempo = TempoCubit(settings: tempoOwner);
    final options = RecordSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    final tracks = TracksCubit(settings: settings);
    final inputs = InputsCubit(settings: settings, repository: looper);
    final quantizeOwner = RecordTimingSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    addTearDown(() => unawaited(quantizeOwner.close()));
    unawaited(quantizeOwner.load());
    final quantize = RecordTimingCubit(settings: quantizeOwner);
    final monitor = MonitorCubit(
      fxPersistence: fxPersistence,
      mixSettings: mixSettings,
      repository: looper,
      settings: settings,
    );
    final audio = AudioSetupCubit(
      log: silentLog,
      repository: looper,
      settings: settings,
      guards: GuardRegistry(),
      backing: testBackingRepository(),
      // No re-enumeration: the preview's device list never changes, and a
      // periodic timer live for the length of the test body fails the
      // binding's own invariant check before any tearDown can cancel it.
      deviceRefreshInterval: Duration.zero,
    );
    addTearDown(() => unawaited(tracks.close()));
    addTearDown(() => unawaited(inputs.close()));
    addTearDown(() => unawaited(quantize.close()));
    addTearDown(() => unawaited(monitor.close()));
    addTearDown(() => unawaited(audio.close()));
    addTearDown(() => unawaited(control.close()));
    addTearDown(() => unawaited(midi.close()));
    addTearDown(() => unawaited(tempo.close()));
    addTearDown(() => unawaited(options.close()));
    return (
      control: control,
      pedal: pedal,
      midi: midi,
      looper: looper,
      bloc: bloc,
      tempo: tempo,
      options: options,
      tracks: tracks,
      quantize: quantize,
      inputs: inputs,
      audio: audio,
      monitor: monitor,
    );
  }

  /// The System pages' own providers. The app provides these from `App`; a
  /// preview has to stand them up too.
  ///
  /// The facts client is the FAKE at zero latency — that is the whole point of
  /// the seam: Storage and About are drivable, and photographable, from a
  /// desktop. Zero rather than the fake's own pretend latency because even a
  /// zero-duration delay schedules a timer a `testWidgets` body would wait on
  /// forever.
  ({
    WaveformWindowCubit waveform,
    HighContrastCubit contrast,
    RefreshRateCubit refresh,
    ConsoleFactsCubit facts,
    StorageCubit storage,
    RecordingDestinationCubit destination,
    PerformanceRecorderCubit recorder,
    PedalCubit pedal,
    UpdateCubit update,
    DisplayBrightnessCubit brightness,
    IdleDimCubit idle,
  })
  systemProviders(
    WidgetTester tester, {
    required LooperRepository looper,
    required SettingsRepository settings,
    ConsoleFactsClient? client,
    UpdateState? updateState,
    Stream<UpdateState> updateStates = const Stream.empty(),
  }) {
    final waveform = WaveformWindowCubit(settings: settings);
    final contrast = HighContrastCubit(settings: settings);
    final refresh = RefreshRateCubit(repository: looper, settings: settings);
    final facts = ConsoleFactsCubit(
      facts: ConsoleFactsRepository(
        client: client ?? FakeConsoleFactsClient(latency: Duration.zero),
      ),
      settings: settings,
    );
    final pedal = PedalCubit(pedal: PedalRepository(NoopPedalLink()));
    // The pen's own numbers (31 `Storage overview`): Internal 128 GB with
    // 64.0 GB free, SEGNO USB 32 GB with 24.2 GB free, at 48 kHz.
    final usb = FakeUsbStorageClient(
      initial: const [
        RemovableVolumeRecord(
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
    final storageRepository = StorageRepository(
      guards: GuardRegistry(),
      client: usb,
      // Absent on purpose: Internal is measured at the nearest parent, `/`.
      exportsRoot: () async => '/segno-preview-absent/exports',
      volumeSpace: (path) => switch (path) {
        '/' => const (totalBytes: 128000000000, freeBytes: 64000000000),
        '/run/media/segno/1-SEGNO_USB' => const (
          totalBytes: 32000000000,
          freeBytes: 24200000000,
        ),
        _ => null,
      },
      storageIo: const NativeStorageIo(),
    );
    final storage = StorageCubit(
      repository: storageRepository,
      sampleRate: () => 48000,
    );
    final update = _MockUpdateCubit();
    whenListen(
      update,
      updateStates,
      initialState: updateState ?? _consoleBuild,
    );
    addTearDown(() => unawaited(waveform.close()));
    addTearDown(() => unawaited(contrast.close()));
    addTearDown(() => unawaited(refresh.close()));
    addTearDown(() => unawaited(facts.close()));
    addTearDown(() => unawaited(storage.close()));
    final destination = RecordingDestinationCubit(
      repository: storageRepository,
      looper: looper,
    );
    addTearDown(() => unawaited(destination.close()));
    final recorder = _MockRecorder();
    whenListen(
      recorder,
      const Stream<PerformanceRecorderState>.empty(),
      initialState: const PerformanceRecorderIdle(),
    );
    addTearDown(() => unawaited(storageRepository.dispose()));
    addTearDown(() => unawaited(pedal.close()));
    final brightness = DisplayBrightnessCubit(
      settings: settings,
      brightness: const BrightnessRepository(),
      outputs: const DisplayOutputsRepository(),
    );
    addTearDown(() => unawaited(brightness.close()));
    final idle = IdleDimCubit(settings: settings);
    addTearDown(() => unawaited(idle.close()));
    return (
      brightness: brightness,
      idle: idle,
      waveform: waveform,
      contrast: contrast,
      refresh: refresh,
      facts: facts,
      storage: storage,
      destination: destination,
      recorder: recorder,
      pedal: pedal,
      update: update,
    );
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    required Widget page,
    Locale? locale,
    bool largeText = false,
    WifiRepository? wifi,
    UsbUpdateState usbUpdate = const UsbUpdateState(),
    ({
      WaveformWindowCubit waveform,
      HighContrastCubit contrast,
      RefreshRateCubit refresh,
      ConsoleFactsCubit facts,
      StorageCubit storage,
      RecordingDestinationCubit destination,
      PerformanceRecorderCubit recorder,
      PedalCubit pedal,
      UpdateCubit update,
      DisplayBrightnessCubit brightness,
      IdleDimCubit idle,
    })?
    system,
    ({
      ControlCubit control,
      PedalCubit pedal,
      MidiSetupCubit midi,
      LooperRepository looper,
      LooperBloc bloc,
      TracksCubit tracks,
      RecordTimingCubit quantize,
      InputsCubit inputs,
      AudioSetupCubit audio,
      TempoCubit tempo,
      RecordSettings options,
      MonitorCubit monitor,
    })?
    control,
  }) {
    final rig = control ?? controlProviders(tester);
    final tuner = TunerCubit(
      repository: rig.looper,
      settings: TunerSettings(
        settings: SettingsRepository(store: FakeKeyValueStore()),
      ),
    );
    addTearDown(() => unawaited(tuner.close()));
    final usb = _MockUsbUpdateCubit();
    whenListen(
      usb,
      const Stream<UsbUpdateState>.empty(),
      initialState: usbUpdate,
    );
    final storage = _MockStorage();
    when(() => storage.current).thenReturn(const [
      RemovableVolume(
        generation: 1,
        fingerprint: 'fp1',
        label: 'SEGNO USB',
        fsType: 'vfat',
        sizeBytes: 1 << 30,
        status: RemovableVolumeStatus.mounted,
        mountPoint: '/media/1',
      ),
    ]);
    return tester.pumpWidget(
      textSized(
        large: largeText,
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: _theme(),
          locale: locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MultiRepositoryProvider(
            providers: [
              RepositoryProvider.value(
                value:
                    wifi ??
                    const WifiRepository(client: UnsupportedWifiClient()),
              ),
              RepositoryProvider(create: (_) => GuardRegistry()),
              RepositoryProvider<StorageRepository>.value(value: storage),
              RepositoryProvider<LooperRepository>.value(value: rig.looper),
              RepositoryProvider.value(
                value: const DisplayOutputsRepository(
                  client: UnknownDisplayOutputs(),
                ),
              ),
              // The console's panels take a calibration, so the Displays cards
              // offer Calibrate touch as they do on the console.
              RepositoryProvider.value(
                value: TouchCalibrationRepository(
                  client: FakeTouchCalibrationClient(),
                ),
              ),
            ],
            child: MultiBlocProvider(
              providers: [
                BlocProvider.value(value: tuner),
                BlocProvider.value(value: rig.control),
                if (system == null) BlocProvider.value(value: rig.pedal),
                BlocProvider.value(value: rig.midi),
                BlocProvider<LooperBloc>.value(value: rig.bloc),
                BlocProvider.value(value: rig.tempo),
                BlocProvider(
                  create: (_) => RecordOptionsCubit(settings: rig.options),
                ),
                BlocProvider.value(value: rig.tracks),
                BlocProvider.value(value: rig.quantize),
                BlocProvider.value(value: rig.inputs),
                BlocProvider.value(value: rig.audio),
                BlocProvider(create: (_) => testFxCatalogueCubit()),
                BlocProvider.value(value: rig.monitor),
                if (system case final s?) ...[
                  BlocProvider.value(value: s.waveform),
                  BlocProvider.value(value: s.contrast),
                  BlocProvider.value(value: s.refresh),
                  BlocProvider.value(value: s.facts),
                  BlocProvider.value(value: s.storage),
                  BlocProvider.value(value: s.destination),
                  BlocProvider<PerformanceRecorderCubit>.value(
                    value: s.recorder,
                  ),
                  BlocProvider.value(value: s.pedal),
                  BlocProvider.value(value: s.update),
                  BlocProvider<UsbUpdateCubit>.value(value: usb),
                  BlocProvider.value(value: s.brightness),
                  BlocProvider.value(value: s.idle),
                ],
              ],
              child: page,
            ),
          ),
        ),
      ),
    );
  }

  /// Mounts the Network page over [client] (pen 29), with the console's
  /// facts read for its This console block.
  Future<void> mountNetwork(
    WidgetTester tester,
    _PreviewWifiClient client, {
    Locale? locale,
    bool largeText = false,
  }) async {
    await size(tester);
    final rig = controlProviders(tester);
    final system = systemProviders(
      tester,
      looper: rig.looper,
      settings: SettingsRepository(store: FakeKeyValueStore()),
    );
    await system.facts.load();
    await pumpPage(
      tester,
      page: const NetworkSettingsPage(),
      locale: locale,
      largeText: largeText,
      wifi: WifiRepository(client: client),
      control: rig,
      system: system,
    );
  }

  /// Opens the Network page over [client] (pen 29), settled.
  Future<void> pumpNetwork(
    WidgetTester tester,
    _PreviewWifiClient client,
  ) async {
    await mountNetwork(tester, client);
    await tester.pumpAndSettle();
  }

  /// Types [text] on the password sheet's keyboard.
  Future<void> typePassword(WidgetTester tester, String text) async {
    for (final key in text.split('')) {
      await tester.tap(find.widgetWithText(GestureDetector, key).first);
      await tester.pump();
    }
  }

  testWidgets('Network page, 29/01 connected', (tester) async {
    await pumpNetwork(tester, _PreviewWifiClient());
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_network_wifi.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Network page, before the first read answers', (tester) async {
    await pumpNetwork(
      tester,
      _PreviewWifiClient()..statusGate = Completer<void>(),
    );
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_network_wifi_checking.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Network page, 29/02 join a network', (tester) async {
    await pumpNetwork(tester, _PreviewWifiClient());
    await tester.tap(find.byKey(const Key('network_row_Rehearsal Room')));
    await tester.pumpAndSettle();
    await typePassword(tester, 'rehearse');
    expect(find.byKey(const Key('network_password_sheet')), findsOneWidget);
    // The sheet rides in the route overlay, above the Scaffold.
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_network_wifi_join.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Network page, 29/03 connecting', (tester) async {
    await pumpNetwork(tester, _PreviewWifiClient(holdJoins: true));
    await tester.tap(find.byKey(const Key('network_row_Rehearsal Room')));
    await tester.pumpAndSettle();
    await typePassword(tester, 'rehearse');
    await tester.tap(find.byKey(const Key('keyboard_action')));
    // The progress bar sweeps for as long as the join runs: no settling.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const Key('network_connecting_dialog')), findsOneWidget);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_network_wifi_connecting.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Network page, 29/04 incorrect password', (tester) async {
    await pumpNetwork(
      tester,
      _PreviewWifiClient(refuse: WifiJoinError.wrongPassword),
    );
    await tester.tap(find.byKey(const Key('network_row_Rehearsal Room')));
    await tester.pumpAndSettle();
    await typePassword(tester, 'wrongkey');
    await tester.tap(find.byKey(const Key('keyboard_action')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('network_password_message')), findsOneWidget);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_network_wifi_incorrect.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Network page, a join that could not connect', (tester) async {
    await pumpNetwork(
      tester,
      _PreviewWifiClient(refuse: WifiJoinError.noConnection),
    );
    await tester.tap(find.byKey(const Key('network_row_Rehearsal Room')));
    await tester.pumpAndSettle();
    await typePassword(tester, 'rehearse');
    await tester.tap(find.byKey(const Key('keyboard_action')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('network_retry')), findsOneWidget);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_network_wifi_failed.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Network page, rejoining by itself', (tester) async {
    await mountNetwork(
      tester,
      _PreviewWifiClient(connected: false, joining: true),
    );
    // The progress bar sweeps for as long as the join runs: no settling.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const Key('network_progress')), findsOneWidget);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_network_wifi_rejoining.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Network page, 29/05 saved network controls', (tester) async {
    await pumpNetwork(tester, _PreviewWifiClient());
    await tester.tap(find.byKey(const Key('network_card_action')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('network_details_dialog')), findsOneWidget);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_network_wifi_details.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Network page, 29/06 connection lost', (tester) async {
    await pumpNetwork(tester, _PreviewWifiClient(connected: false));
    expect(find.byKey(const Key('network_card_action')), findsOneWidget);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_network_wifi_lost.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Network page, 29/07 Wi-Fi off', (tester) async {
    await pumpNetwork(tester, _PreviewWifiClient(enabled: false));
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_network_wifi_off.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Network page, 29/08 connected without internet', (tester) async {
    await pumpNetwork(tester, _PreviewWifiClient(internet: false));
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_network_wifi_no_internet.png'),
    );
  }, skip: !rendersScreenshots);

  // The wired connection beside Wi-Fi (SEG-78), in both languages and at
  // Large text size.
  for (final language in const ['en', 'es']) {
    for (final large in const [false, true]) {
      final suffix = '${language == 'en' ? '' : '_es'}${large ? '_large' : ''}';
      testWidgets('Network page, wired$suffix', (tester) async {
        for (final (name, client) in [
          (
            'connected',
            _PreviewWifiClient(
              wired: const WiredStatus(connected: true, ip: '192.168.1.50'),
            ),
          ),
          (
            'no_internet',
            _PreviewWifiClient(
              enabled: false,
              wired: const WiredStatus(connected: true, ip: '192.168.100.150'),
              wiredInternet: false,
            ),
          ),
          (
            'not_connected',
            _PreviewWifiClient(wired: const WiredStatus(connected: false)),
          ),
        ]) {
          await tester.pumpWidget(const SizedBox());
          await mountNetwork(
            tester,
            client,
            locale: Locale(language),
            largeText: large,
          );
          await tester.pumpAndSettle();
          await expectLater(
            find.byType(Scaffold),
            matchesGoldenFile(
              'goldens/settings_network_wired_$name$suffix.png',
            ),
          );
        }
      }, skip: !rendersScreenshots);
    }
  }

  testWidgets('Network page, forget confirm', (tester) async {
    await pumpNetwork(tester, _PreviewWifiClient());
    await tester.tap(find.byKey(const Key('network_card_action')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('network_forget')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('network_forget_dialog')), findsOneWidget);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_network_wifi_forget.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Pedals in FX mode, and choosing an effect', (tester) async {
    await size(tester);
    final rig = controlProviders(tester);
    await rig.control.setGlobalBindings(
      PedalBindingSet([
        PedalBinding(
          key: const PedalBindingKey(button: PedalButton.track1, bank: 0),
          target: const FxSlotTarget(
            address: _master,
            slotId: 'slot-drive',
          ).canonicalString(),
        ),
        PedalBinding(
          key: const PedalBindingKey(button: PedalButton.track2, bank: 0),
          target: const FxChainTarget(_master).canonicalString(),
        ),
        PedalBinding(
          key: const PedalBindingKey(button: PedalButton.clear),
          target: const FxSlotTarget(
            address: _master,
            slotId: 'slot-reverb',
          ).canonicalString(),
        ),
      ]),
    );
    await pumpPage(tester, page: const FxPedalAssignmentsPage(), control: rig);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/fx_pedal_assignments.png'),
    );

    await tester.tap(find.byKey(const Key('pedal_switch_track1')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/fx_pedal_assignments_sheet.png'),
    );
  }, skip: !rendersScreenshots);

  // The sheet's motion at 60 frames a second, for the review video: it
  // fades in and rises (160 ms), an effect is chosen, and it closes (120 ms).
  testWidgets('Pedals in FX mode, frame by frame', (tester) async {
    await size(tester);
    final rig = controlProviders(tester);
    await pumpPage(tester, page: const FxPedalAssignmentsPage(), control: rig);
    await tester.pumpAndSettle();
    var index = 0;
    const tick = Duration(microseconds: 16667);
    Future<void> run(int frames) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(tick);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            'goldens/anim_fx_pedals/frame_'
            '${(index++).toString().padLeft(4, '0')}.png',
          ),
        );
      }
    }

    await run(10);
    await tester.tap(find.byKey(const Key('pedal_switch_track1')));
    await run(30);
    await tester.tap(
      find.byKey(
        Key('pedal_target_${const FxChainTarget(_master).canonicalString()}'),
      ),
    );
    await run(30);
    await tester.tap(find.byKey(const Key('pedal_assign_done')));
    await run(30);
  }, skip: !rendersScreenshots);

  Future<
    ({
      ControlCubit control,
      PedalCubit pedal,
      MidiSetupCubit midi,
      LooperRepository looper,
      LooperBloc bloc,
      TracksCubit tracks,
      RecordTimingCubit quantize,
      InputsCubit inputs,
      AudioSetupCubit audio,
      TempoCubit tempo,
      RecordSettings options,
      MonitorCubit monitor,
    })
  >
  pumpAudio(WidgetTester tester, {EngineStatus status = _previewStatus}) async {
    await size(tester);
    final providers = controlProviders(
      tester,
      looperState: LooperState(tracks: const [Track()], status: status),
      status: status,
    );
    await pumpPage(tester, page: const DevicePage(), control: providers);
    await tester.pumpAndSettle();
    return providers;
  }

  testWidgets('Device page (SetupIO)', (tester) async {
    await pumpAudio(tester);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_device.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Device page, on the shared USB port (SEG-302)', (tester) async {
    final rig = await pumpAudio(tester);
    rig.audio.emit(
      rig.audio.state.copyWith(sharedPortDevice: 'Scarlett 18i20'),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_device_shared_port.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Device page, the loopback measurement failed (#1541)', (
    tester,
  ) async {
    await pumpAudio(
      tester,
      status: const EngineStatus(
        isConnected: true,
        deviceName: 'Scarlett 18i20',
        sampleRate: 48000,
        bufferFrames: 32,
        inputChannels: 18,
        outputChannels: 20,
        devicePresent: true,
        excludedInputMask: 1 << 16,
        recordOffsetOwed: true,
      ),
    );
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_device_loopback_failed.png'),
    );
  }, skip: !rendersScreenshots);

  // The console started with its saved interface unplugged.
  for (final locale in AppLocalizations.supportedLocales) {
    final name = 'settings_device_unplugged_start_${locale.languageCode}';
    testWidgets('Device page, $name (SEG-315)', (tester) async {
      await size(tester);
      final rig = controlProviders(
        tester,
        looperState: const LooperState(tracks: [Track()]),
        status: const EngineStatus(),
      );
      rig.audio.emit(
        rig.audio.state.copyWith(
          devices: const [],
          playbackDeviceId: ':2,0',
          captureDeviceId: ':2,0',
          connectivityDeviceName: 'Scarlett 4i4 USB',
          sampleRate: 44100,
          bufferFrames: 256,
          maxLoopMinutes: 5,
        ),
      );
      await pumpPage(
        tester,
        page: const DevicePage(),
        control: rig,
        locale: locale,
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('goldens/$name.png'),
      );
    }, skip: !rendersScreenshots);
  }

  testWidgets('Device page, a draft waiting on Apply (pen 28/01)', (
    tester,
  ) async {
    await pumpAudio(tester);
    await tester.tap(find.byKey(const Key('device_buffer_256')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_device_draft.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Device page, the interface list', (tester) async {
    await pumpAudio(tester);
    await tester.tap(find.byKey(const Key('device_change_interface')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_device_interfaces.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Device page, the cable test (pen 28/03)', (tester) async {
    await pumpAudio(tester);
    await tester.tap(find.byKey(const Key('audio_measure_cable')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_device_cable.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Device page, Apply while playing (pen 28/04)', (tester) async {
    final providers = await pumpAudio(tester);
    when(() => providers.looper.state).thenReturn(
      const LooperState(
        tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
        status: _previewStatus,
      ),
    );
    await tester.tap(find.byKey(const Key('device_buffer_256')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('device_apply')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_device_apply.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Device page, a config the device refused', (tester) async {
    // The open SUCCEEDS and the device runs 48 anyway: the banner is the only
    // place the request is still named.
    await pumpAudio(tester);
    await tester.tap(find.byKey(const Key('device_rate_96000')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('device_apply')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_device_refused.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Device page, a buffer the interface refused (AudioRefused)', (
    tester,
  ) async {
    await pumpAudio(tester);
    await tester.tap(find.byKey(const Key('device_buffer_64')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('device_apply')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_device_buffer_refused.png'),
    );
  }, skip: !rendersScreenshots);

  /// Mounts [page], one of the pages that show the System bodies.
  Future<ConsoleFactsCubit> pumpSystem(
    WidgetTester tester,
    Widget page, {
    ConsoleFactsClient? client,
    UpdateState? updateState,
    UsbUpdateState usbUpdate = const UsbUpdateState(),
    Stream<UpdateState> updateStates = const Stream.empty(),
  }) async {
    await size(tester);
    final settings = SettingsRepository(store: FakeKeyValueStore());
    final rig = controlProviders(
      tester,
      looperState: const LooperState(tracks: [Track()], status: _previewStatus),
    );
    final system = systemProviders(
      tester,
      looper: rig.looper,
      settings: settings,
      client: client,
      updateState: updateState,
      updateStates: updateStates,
    );
    await pumpPage(
      tester,
      page: page,
      control: rig,
      system: system,
      usbUpdate: usbUpdate,
    );
    await tester.pumpAndSettle();
    return system.facts;
  }

  testWidgets('Storage page, a drive plugged in', (tester) async {
    await pumpSystem(tester, const StorageSettingsPage());
    await expectLater(
      find.byType(Scaffold).first,
      matchesGoldenFile('goldens/settings_storage_drive.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Storage page, ejecting', (tester) async {
    await pumpSystem(tester, const StorageSettingsPage());
    await tester.tap(find.byKey(const Key('storage_drive_action')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(Scaffold).first,
      matchesGoldenFile('goldens/settings_storage_ejecting.png'),
    );
    // Withdrawn, so the eject's timeout does not outlive the test.
    await tester.tap(find.byKey(const Key('storage_drive_action')));
    await tester.pumpAndSettle();
  }, skip: !rendersScreenshots);

  testWidgets('Updates page, software updates', (tester) async {
    await pumpSystem(
      tester,
      const UpdatesSettingsPage(),
      updateState: _consoleBuild.copyWith(phase: UpdatePhase.upToDate),
    );
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_updates_idle.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Updates page, asking before Experimental', (tester) async {
    await pumpSystem(
      tester,
      const UpdatesSettingsPage(),
      updateState: _consoleBuild.copyWith(
        phase: UpdatePhase.upToDate,
        channel: 'production',
      ),
    );
    await tester.tap(find.byKey(const Key('updates_channel_experimental')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_updates_experimental_ask.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Updates page, an install that was cut off', (tester) async {
    await pumpSystem(
      tester,
      const UpdatesSettingsPage(),
      updateState: _consoleBuild.copyWith(
        phase: UpdatePhase.interrupted,
        interrupted: Version.parse('0.1.1'),
        rollback: (
          attempted: Version.parse('0.1.1'),
          restored: Version.parse('0.1.0'),
        ),
      ),
    );
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_updates_paused.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Updates page, RAUC still installing after an app restart', (
    tester,
  ) async {
    await pumpSystem(
      tester,
      const UpdatesSettingsPage(),
      updateState: _consoleBuild.copyWith(
        phase: UpdatePhase.interrupted,
        interrupted: Version.parse('0.1.1'),
        raucInstalling: true,
      ),
    );
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_updates_rauc_installing.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Updates page, an update on offer', (tester) async {
    await pumpSystem(
      tester,
      const UpdatesSettingsPage(),
      updateState: _consoleBuild.copyWith(
        phase: UpdatePhase.available,
        available: UpdateManifest(
          version: Version.parse('0.1.1'),
          bundle: 'b',
          channel: 'experimental',
        ),
      ),
    );
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_updates_available.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Updates page, staging to the standby system', (tester) async {
    await pumpSystem(
      tester,
      const UpdatesSettingsPage(),
      updateState: _consoleBuild.copyWith(
        phase: UpdatePhase.downloading,
        progress: 0.42,
        available: UpdateManifest(
          version: Version.parse('0.1.1'),
          bundle: 'b',
          channel: 'experimental',
        ),
      ),
    );
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_updates_downloading.png'),
    );
  }, skip: !rendersScreenshots);

  for (final (phase, name) in [
    (UsbUpdatePhase.copying, 'copying'),
    (UsbUpdatePhase.waiting, 'waiting'),
    (UsbUpdatePhase.installing, 'installing'),
    (UsbUpdatePhase.failed, 'failed'),
  ]) {
    testWidgets('Updates page, a USB run $name', (tester) async {
      await pumpSystem(
        tester,
        const UpdatesSettingsPage(),
        updateState: _consoleBuild.copyWith(
          phase: UpdatePhase.upToDate,
          usbInstalling: phase != UsbUpdatePhase.failed,
        ),
        usbUpdate: UsbUpdateState(
          phase: phase,
          chosen: UsbUpdatePackage(
            generation: 1,
            path: '/media/1/segno-0.1.1.raucb',
            sizeBytes: 412000000,
            version: Version.parse('0.1.1'),
          ),
          progress: 0.42,
          error: phase == UsbUpdatePhase.failed ? UsbUpdateError.removed : null,
        ),
      );
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('goldens/settings_updates_usb_$name.png'),
      );
    }, skip: !rendersScreenshots);
  }

  testWidgets('Updates page, staged from a USB drive', (tester) async {
    await pumpSystem(
      tester,
      const UpdatesSettingsPage(),
      updateState: _consoleBuild.copyWith(
        phase: UpdatePhase.staged,
        stagedDrive: 1,
        available: UpdateManifest(
          version: Version.parse('0.1.1'),
          bundle: 'b',
          channel: 'experimental',
        ),
      ),
    );
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_updates_staged_usb.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Updates page, staged and waiting for a restart', (tester) async {
    await pumpSystem(
      tester,
      const UpdatesSettingsPage(),
      updateState: _consoleBuild.copyWith(
        phase: UpdatePhase.staged,
        available: UpdateManifest(
          version: Version.parse('0.1.1'),
          bundle: 'b',
          channel: 'experimental',
        ),
      ),
    );
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_updates_staged.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Updates page, a finished download about to restart', (
    tester,
  ) async {
    final states = StreamController<UpdateState>();
    addTearDown(states.close);
    final downloading = _consoleBuild.copyWith(
      phase: UpdatePhase.downloading,
      progress: 0.99,
      available: UpdateManifest(
        version: Version.parse('0.1.1'),
        bundle: 'b',
        channel: 'experimental',
      ),
    );
    final backing = _MockBackingCubit();
    whenListen(
      backing,
      const Stream<BackingCubitState>.empty(),
      initialState: const BackingCubitState(backing: BackingState()),
    );
    final session = _MockSessionCubit();
    whenListen(
      session,
      const Stream<SessionState>.empty(),
      initialState: const SessionState(currentSessionName: 'set'),
    );
    final recorder = _MockRecorder();
    whenListen(
      recorder,
      const Stream<PerformanceRecorderState>.empty(),
      initialState: const PerformanceRecorderIdle(),
    );
    await pumpSystem(
      tester,
      MultiBlocProvider(
        providers: [
          BlocProvider<SessionCubit>.value(value: session),
          BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
          BlocProvider<BackingCubit>.value(value: backing),
        ],
        child: const UpdatesSettingsPage(),
      ),
      updateState: downloading,
      updateStates: states.stream,
    );
    states.add(downloading.copyWith(phase: UpdatePhase.staged, progress: 1));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 3400));
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_updates_restart_countdown.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Updates page, the check failed', (tester) async {
    await pumpSystem(
      tester,
      const UpdatesSettingsPage(),
      updateState: _consoleBuild.copyWith(
        phase: UpdatePhase.error,
        errorMessage: 'could not reach the update server.',
      ),
    );
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_updates_error.png'),
    );
  }, skip: !rendersScreenshots);

  /// Puts the licence registry in the state both LEGAL goldens are drawn
  /// against: exactly these three packages, and nothing an earlier test left.
  ///
  /// Called by BOTH of them rather than once by whichever runs first. The
  /// registry is process-global and accumulates, so a golden that inherits its
  /// predecessor's registration passes in file order and fails the moment it
  /// runs alone, under `--plain-name`, or with a randomised ordering seed —
  /// and the About row draws the COUNT, so an inherited registry is an
  /// inherited pixel.
  void seedLicences() {
    LicenseRegistry.reset();
    LicenseRegistry.addLicense(
      () => Stream.fromIterable([
        const LicenseEntryWithLineBreaks(
          ['segno'],
          'GNU GENERAL PUBLIC LICENSE\n\nVersion 3, 29 June 2007\n\nThis '
          'program is free software: you can redistribute it and/or modify '
          'it under the terms of the GNU General Public License as '
          'published by the Free Software Foundation, either version 3 of '
          'the License, or (at your option) any later version.',
        ),
        const LicenseEntryWithLineBreaks(['miniaudio'], 'Public domain.'),
        const LicenseEntryWithLineBreaks(['vst3sdk'], 'MIT License'),
      ]),
    );
  }

  testWidgets('About page, the open-source notices panel', (tester) async {
    seedLicences();
    await pumpSystem(tester, const AboutSettingsPage());
    await tester.tap(find.byKey(const Key('about_notices')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('console_licence_segno')));
    await tester.pumpAndSettle();

    await expectLater(
      // MaterialApp, not Scaffold: the panel is a route in the navigator's
      // overlay, which sits ABOVE the Scaffold rather than inside it.
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_about_licences.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('About page', (tester) async {
    seedLicences();
    await pumpSystem(tester, const AboutSettingsPage());
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/settings_about.png'),
    );
  }, skip: !rendersScreenshots);
}
