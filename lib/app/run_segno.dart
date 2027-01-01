import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:backing_repository/backing_repository.dart';
import 'package:backing_repository/system.dart';
import 'package:brightness_repository/brightness_repository.dart';
import 'package:brightness_repository/system.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:companion_repository/system.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:console_facts_repository/system.dart';
import 'package:console_services_repository/console_services_repository.dart';
import 'package:console_services_repository/system.dart';
import 'package:controller_repository/controller_repository.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:instrument_repository/system.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:looper_repository/system.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:midi_device_repository/system.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_art/pedal_art.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/system.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:readout_repository/system.dart';
import 'package:segno/app/ableton_preset_drives.dart';
import 'package:segno/app/audio_bootstrap.dart';
import 'package:segno/app/font_licenses.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/monitor_migration.dart';
import 'package:segno/app/settings_mix_persistence.dart';
import 'package:segno/app/vendored_licenses.dart';
import 'package:segno/app/view/app.dart';
import 'package:segno/appliance/boot_readiness.dart';
import 'package:segno/appliance/screen_capture.dart';
import 'package:segno/bootstrap.dart';
import 'package:segno/companion/application/companion_console_name.dart';
import 'package:segno/companion/application/companion_device_store.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/session_directory.dart';
import 'package:segno/visualizer/visualizer.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:settings_repository/system.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/system.dart';
import 'package:touch_calibration_repository/system.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';
import 'package:update_repository/system.dart';
import 'package:update_repository/update_repository.dart';
import 'package:wifi_repository/system.dart';
import 'package:wifi_repository/wifi_repository.dart';

/// Shared entrypoint for every flavor: routes the secondary waveform window,
/// otherwise wires the repositories, auto-starts the engine (from the saved
/// config or a first-run default), and runs the [App] straight on the looper.
///
/// Native flavors call this with no overrides and get the native audio engine
/// and decoder. The mock flavor passes its [engine] and [decoder], which every
/// audio repository is wired over in their place, and the [startConfig] to
/// open straight into the looper.
Future<void> runSegno(
  List<String> args, {
  AudioEngine? engine,
  AudioDecoder? decoder,
  EngineConfig? startConfig,
}) async {
  assert(
    (engine == null) == (decoder == null),
    'inject the engine and its decoder together, or neither',
  );
  WidgetsFlutterBinding.ensureInitialized();
  // The engine's vendored native code (Signalsmith Stretch, miniaudio, VST3,
  // CLAP) for System > About's open-source notices.
  registerVendoredLicenses();
  // And the typefaces bundled with the app.
  registerFontLicenses();

  // Whether this is the console: Linux, with the appliance image's update
  // helper installed. Decided once, here: every appliance-only source (the
  // FX workers' cores, the pedal link, the power key, screen captures) is
  // gated on it.
  final appliance = Platform.isLinux && File(kApplianceHelperPath).existsSync();

  // On the appliance ivi-homescreen runs one engine per screen and names each
  // one's role in its Dart arguments (homescreen.toml). With no screen named
  // (the macOS dev host) this is the main screen, with no Track display.
  final screen = segnoScreenFrom(args);
  if (screen == SegnoScreen.readout) {
    // The readout's end of the screen link, announced to the main screen.
    final readout = ReadoutScreenRepository(
      link: ReadoutScreenLink(directory: const IsolateNameServerDirectory()),
    )..start();
    runReadoutScreen(
      readout: readout,
      console: consoleServicesFor(SegnoScreen.readout, appliance: appliance),
    );
    // Pings are answered from the first raster on: an answer then says the
    // 7" draws, which is what the boot health gate needs to know (#976).
    unawaited(
      WidgetsBinding.instance.waitUntilFirstFrameRasterized.then(
        (_) => readout.markRastered(),
      ),
    );
    return;
  }

  // Durable logfile under $HOME/log (→ /data/log on the appliance). Before
  // audio auto-start so open failures leave a breadcrumb, and AFTER the
  // readout branch above: the readout is a second Flutter engine in this
  // process, so it is a second ISOLATE with its own `AppLog` statics — two
  // held handles and two byte counters on one file would each rotate the
  // other's out from under it. It keeps the stderr/journald mirror, which is
  // where its lines were read from anyway.
  await initAppLogging();

  // The pedals' finish tiles, decoded in the background: a pedal drawn
  // before they are ready draws plain and repaints when they are. After the
  // logfile, so a tile that fails to load leaves a line in it; the readout
  // screen draws no pedal, so it returned above.
  unawaited(
    FxStompTextures.instance.load(
      onError: (asset, error) =>
          AppLog.error('stomp pedal tile $asset did not load: $error'),
    ),
  );

  // One engine instance, shared by the looper (which owns its lifecycle) and
  // the other audio repositories. This composition root builds the native
  // engine unless the mock flavor passed its own; feature code reaches it
  // only through the repositories.
  final audio = engine ?? NativeAudioEngine();
  // Effects on more than one core (#1515): on the console two workers run
  // the live inputs' chains on cores 1 and 2 beside the audio callback on
  // core 3, and core 0 keeps the interrupts and the UI. Elsewhere, and on
  // the mock flavor's engine, the callback runs every chain.
  if (runsFxWorkers(appliance: appliance, nativeEngine: engine == null)) {
    audio.setFxWorkers(count: 2, cores: const [3, 1, 2]);
  }
  // One guard table for the whole app (accepted behaviour 6.12): the
  // repositories and the runtime's owners all check it at their commits.
  final registry = GuardRegistry();
  // Instruments read the engine through the looper's poll (#1197).
  final engineSnapshots = StreamController<EngineSnapshot>.broadcast(
    sync: true,
  );
  // Each open MIDI output lists itself here, and the engine sends on it.
  final openMidiOutputs = OpenMidiOutputs();
  final audioDecoder = decoder ?? NativeAudioDecoder();
  final looper = LooperRepository(
    engine: audio,
    decoder: audioDecoder,
    engineSnapshots: engineSnapshots,
    midiOutputs: openMidiOutputs,
  );
  final session = SessionRepository(
    engine: audio,
    sessionsRoot: defaultSessionsRoot,
    guards: registry,
    syncDirectory: syncSessionDirectory,
  );
  final performance = PerformanceRepository(
    engine: audio,
    exportsRoot: defaultExportDirectory,
    guards: registry,
    reserveBytes: StorageRepository.internalReserveBytes,
    log: AppLog.warn,
    storageIo: NativeStorageIo.new,
    bootId: readKernelBootId,
    cacheRoot: defaultCacheRoot,
  );
  // The engine's volume reading, for the Storage page and the console facts.
  final volumes = performance.volumeSpace;
  final backing = BackingRepository.forEngine(
    audio,
    decoder: audioDecoder,
    store: backingStoreFor(audioDecoder),
  );
  // Each device's capture lists itself here while open, so instruments play
  // from the capture the controls read, never a second one (#1197 D8).
  final openMidiCaptures = OpenMidiCaptures();
  final keptWavetables = internalWavetablesFolder(defaultPresetsRoot);
  final keptSamples = internalSamplesFolder(defaultPresetsRoot);
  final instruments = InstrumentRepository(
    engine: audio,
    snapshots: engineSnapshots.stream,
    midiCaptures: openMidiCaptures,
    wavetables: internalWavetables(keptWavetables),
    samples: internalSamples(keptSamples),
  );

  void reportMidiFailure(Object error, StackTrace stackTrace) =>
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'segno',
          context: ErrorDescription('creating the native MIDI source'),
        ),
      );
  // One native MIDI capture per plugged-in device; null when no MIDI backend
  // is available (e.g. the mock flavor), in which case the looper runs
  // without MIDI. The readout screen already returned above, so it never
  // opens MIDI.
  final midiCaptures = nativeMidiCaptures(
    client: () => openNativeMidiClient(
      captures: openMidiCaptures,
      // UART0, behind the console's DIN sockets.
      serialPort: appliance ? '/dev/ttyAMA0' : null,
    ),
    onFailure: reportMidiFailure,
  );
  // The outputs name no serial port: it is the process's, and the captures
  // above have named it.
  final midiOutputs = nativeMidiOutputs(
    client: () => openNativeMidiOutputClient(openMidiOutputs),
    onFailure: reportMidiFailure,
  );
  // The console board's pedal link: the Pi's uart3 to the board's Pico 2 on
  // the appliance (the link owns the device node, retries until the overlay
  // lands, and reports every state change to the log), or a board-less link
  // everywhere else — a Linux desktop included, which has no board to find.
  final pedalLink = appliance
      ? UartPedalLink(
          port: UartPort(io: const NativeUartPedalIo()),
          log: AppLog.info,
        )
      : NoopPedalLink();
  final pedalRepository = PedalRepository(pedalLink, log: AppLog.info);
  // The repository owns the console source and forwards exact console
  // samples. Musical assignments read MIDI from the device repository.
  final controllerRepository = ControllerRepository(
    sources: [ConsoleCtrlSource(pedalRepository)],
  );
  final settings = SettingsRepository(
    store: _settingsStore(),
    // The ALSA period count is part of the latency-calibration key: #809 made
    // it move the playback start threshold, so a record offset measured under
    // one period count is stale under another. Only the Linux engine reads
    // SEGNO_ALSA_PERIODS, so elsewhere (and with it unset) this is null and
    // the key keeps its historical shape — desktop calibrations stay valid.
    alsaPeriods: Platform.isLinux
        ? SettingsRepository.alsaPeriodsFromEnvironment(
            Platform.environment['SEGNO_ALSA_PERIODS'],
          )
        : null,
  );
  final mixSettings = MixSettingsCoordinator(
    log: AppLog.sink,
    repository: looper,
    persistence: SettingsMixPersistence(settings),
    device: () => looper.state.status.deviceName,
  );
  // In-app updates. The backend is inert until the appliance/desktop backends
  // are wired, so the update UI stays hidden on unsupported builds.
  const applianceEnv = SystemApplianceEnv(run: runProcess, start: startHelper);
  final updates = UpdateRepository(
    backend: createPlatformUpdateBackend(env: applianceEnv),
  );
  final wifi = WifiRepository(
    client: createWifiClient(run: runProcess, start: startHelper),
  );
  final brightness = createBrightnessClient(run: runProcess);
  // The same directory resolvers the session and performance repositories are
  // wired with, so the real client's disk accounting measures the app's own
  // data volume (`/data` on the appliance) by construction (#656).
  // Capacity comes from the engine's statvfs, never from a `df` subprocess
  // (#806); the client's type is the same record, so the reading passes
  // straight through (#1177).
  final consoleFacts = createConsoleFactsClient(
    sessionsRoot: defaultSessionsRoot,
    capturesRoot: defaultExportDirectory,
    diskSpace: (path) async => volumes(path),
  );
  final facts = ConsoleFactsRepository(client: consoleFacts, log: AppLog.info);
  // Phones and tablets over the network, off until the player turns them on.
  // It opens no port here: the app starts it after its first frame.
  final companion = CompanionRepository(
    server: const HttpCompanionServerClient(log: AppLog.warn),
    store: SettingsCompanionDeviceStore(settings),
    consoleName: await companionConsoleName(facts: facts, settings: settings),
    log: AppLog.warn,
  );
  // Where a write may go (#1177): Internal and the USB volumes the image's
  // helper mounts and describes. Capacity is the same engine statvfs; the
  // volumes arrive through an inotify watch, never a subprocess (#806).
  // Registers itself with the table, so the table sees its leases and
  // eject whichever registry the entrypoint passed (#1177).
  final storage = StorageRepository(
    client: createUsbStorageClient(),
    exportsRoot: defaultExportDirectory,
    volumeSpace: volumes,
    guards: registry,
    storageIo: const NativeStorageIo(),
  );
  // The Live device presets on Internal and on every readable USB drive,
  // read again when a drive is mounted or removed (SEG-109). An instrument
  // keeps a preset's values, so it plays on after its drive is removed.
  final presetDrives = abletonPresetDrives(storage);
  final abletonLibrary = AbletonLibraryRepository(
    scan: PresetLibrary.scan,
    internalRoot: defaultPresetsRoot,
    drives: presetDrives.drives,
    beginDriveRead: presetDrives.beginDriveRead,
    log: AppLog.warn,
    wavetables: keptWavetables,
    samples: keptSamples,
    // A build that does not know its version reads the presets each time.
    saved: () async {
      final version = await updates.currentVersion();
      return version == Version.none
          ? null
          : LibraryIndex(path: await defaultPresetIndex(), version: '$version');
    },
    runElsewhere: Isolate.run,
  );
  // A scan may copy in samples an instrument asked for before it ran.
  abletonLibrary.libraries.listen(
    (_) => unawaited(instruments.retryMissingSamples()),
  );
  // Captures every plugged-in MIDI input (hotplug, persistence of the page's
  // controller). Held independent of the engine so MIDI changes never
  // restart audio.
  final midiDeviceRepository = MidiDeviceRepository(
    captures: midiCaptures,
    outputs: midiOutputs,
    loadSavedDevice: settings.loadMidiDevice,
    saveSavedDevice: settings.saveMidiDevice,
  );

  // One-time courtesy migration from the removed global passthrough monitor to
  // the per-input routing graph. Runs before the engine-start branch (and so on
  // the mock path and a first launch too), independent of whether a saved audio
  // config exists.
  // One whose settings cannot be read now runs again at the next start.
  try {
    await runMonitorMigration(settings);
  } on KeyValueStoreException catch (error, stack) {
    AppLog.error('monitor migration stopped', error: error, stack: stack);
  }

  // Auto-start the engine and lands directly on the looper (no first-run gate).
  // The mock flavor opens a deterministic default config; the native flavor
  // auto-starts from the saved config or a first-run default.
  // The pinned config a boot auto-start couldn't open (interface unplugged at
  // boot); the audio-recovery cubit auto-starts when it reappears.
  EngineConfig? audioRecoveryConfig;
  if (startConfig != null) {
    looper.startEngine(startConfig);
  } else {
    try {
      final result = await tryAutoStartEngine(
        repository: looper,
        settings: settings,
        mixSettings: mixSettings,
      );
      audioRecoveryConfig = result.recoveryConfig;
    } on KeyValueStoreException catch (error, stack) {
      // The settings cannot be read now. The app opens without audio, which
      // Setup can start.
      AppLog.error('audio auto-start stopped', error: error, stack: stack);
    }
  }

  // For Setup, after the start, which may have saved another one.
  StoredAudioConfig? savedAudioConfig;
  try {
    savedAudioConfig = await settings.loadAudioConfig();
  } on KeyValueStoreException catch (error, stack) {
    AppLog.error('saved audio not read', error: error, stack: stack);
  }

  // The 7" readout's end of the screen link, on the appliance; the macOS dev
  // host has no readout.
  final readout = ReadoutRepository(
    link: screen == null
        ? NoopMainScreenLink()
        : ScreenLinkMain(directory: const IsolateNameServerDirectory()),
  );
  final displayOutputs = DisplayOutputsRepository(
    client: createDisplayOutputs(),
  );
  // The console's services on the main screen: the rear power button, read
  // here only, and systemd's notifications (segno.service is Type=notify)
  // besides the captures.
  final console = consoleServicesFor(SegnoScreen.main, appliance: appliance);
  await bootstrap(
    () => ScreenCapture(
      screen: SegnoScreen.main,
      repository: console,
      child: App(
        repository: looper,
        controllerRepository: controllerRepository,
        midiDeviceRepository: midiDeviceRepository,
        pedalRepository: pedalRepository,
        audioRecoveryConfig: audioRecoveryConfig,
        savedAudioConfig: savedAudioConfig,
        settings: settings,
        mixSettings: mixSettings,
        readout: readout,
        sessionRepository: session,
        performanceRepository: performance,
        backingRepository: backing,
        instrumentRepository: instruments,
        abletonLibrary: abletonLibrary,
        companionRepository: companion,
        updates: updates,
        wifi: wifi,
        brightness: BrightnessRepository(client: brightness),
        displayOutputs: displayOutputs,
        touchCalibration: TouchCalibrationRepository(
          client: createTouchCalibrationClient(run: runProcess),
        ),
        consoleFacts: facts,
        guards: registry,
        storage: storage,
        appliance: appliance,
        cardSharesTouchController: appliance
            ? soundCardSharesTouchController
            : null,
        console: console,
        // The factory effects catalogue, through the app's asset bundle.
        fxCatalogue: FxCatalogueRepository(
          source: AssetBundleFxCatalogueSource(rootBundle),
        ),
      ),
    ),
  );

  // Under systemd: READY=1 once the main screen draws, then the heartbeat
  // segno-mark-good judges an update by (#976). Nothing is sent anywhere
  // else.
  if (console.underSystemd) {
    final readoutConnector = screen == null
        ? null
        : (await displayOutputs.screenConnectors())[SegnoScreen.readout.name];
    unawaited(
      BootReadiness(
        console: console,
        firstFrame: WidgetsBinding.instance.waitUntilFirstFrameRasterized,
        audio: () {
          final status = looper.state.status;
          return bootAudioOf(
            running: status.isConnected,
            devicePresent: status.devicePresent,
            config: looper.lastEngineConfig ?? audioRecoveryConfig,
            devices: looper.devices,
          );
        },
        audioFrames: looper.readFramesProcessed,
        readoutConnected: () async =>
            readoutConnector != null &&
            (await displayOutputs.isConnected(readoutConnector) ?? false),
        pingReadout: readout.ping,
      ).start(),
    );
  }
}

/// Whether the engine runs its effects on worker cores (#1515): only the
/// native engine, and only on the [appliance].
bool runsFxWorkers({required bool appliance, required bool nativeEngine}) =>
    appliance && nativeEngine;

/// The console's services [screen] gets: both screens' captures, which
/// segno-capture's SIGUSR1 requests on the [appliance] and nothing does
/// elsewhere (#1555), and for the main screen alone the rear power button and
/// systemd's notifier. The readout is a second engine in this process; the
/// power button and the service's readiness are the main screen's.
///
/// [openPowerKey] and [notify] replace the real power key and notifier in
/// tests.
ConsoleServicesRepository consoleServicesFor(
  SegnoScreen screen, {
  required bool appliance,
  @visibleForTesting PowerKeySource? Function()? openPowerKey,
  @visibleForTesting SystemdNotify? Function()? notify,
}) {
  final openKey =
      openPowerKey ??
      () => openPowerKeySource(
        appliance: appliance,
        warn: AppLog.warn,
        error: AppLog.error,
      );
  final openNotify =
      notify ?? () => systemdNotifyFromEnvironment(Platform.environment);
  final main = screen == SegnoScreen.main;
  return ConsoleServicesRepository(
    captureRequests: screenCaptureRequests(appliance: appliance),
    saveCapture: saveScreenCapture,
    powerKey: main ? openKey() : null,
    notify: main ? openNotify() : null,
  );
}

/// Where the settings are kept. On Linux a file that a full drive or a power
/// cut leaves whole (SEG-303); elsewhere the platform's own preferences.
KeyValueStore _settingsStore() => Platform.isLinux
    ? JsonFileKeyValueStore(
        syncDirectory: _syncSettingsDirectory,
        log: AppLog.warn,
      )
    : SharedPreferencesKeyValueStore();

/// Off the UI isolate: a dragged fader is saved several times a second.
Future<void> _syncSettingsDirectory(String path) =>
    Isolate.run(() => const NativeStorageIo().syncDirectory(path));

/// Flushes the directory [path]'s own entries to disk, so a rename inside it
/// is durable when this returns, not only once the filesystem next commits.
///
/// Best effort, as a session save wants it: when the sync fails the rename is
/// still atomic, and only its durability waits for the filesystem.
void syncSessionDirectory(String path) {
  try {
    const NativeStorageIo().syncDirectory(path);
  } on FileSystemException {
    // The rename stands; the filesystem commits it on its own.
  }
}

/// The backing player's managed `Backing tracks` store under the exports
/// root (#1200), copied into by the internal copier and validated by
/// [decoder].
BackingAssetStore backingStoreFor(AudioDecoder decoder) => BackingAssetStore(
  root: defaultExportDirectory,
  decoder: decoder,
  copier: internalBackingCopier(defaultExportDirectory),
  digester: _digestBackingFile,
  syncDirectory: const NativeStorageIo().syncDirectory,
);

/// The SHA-256 of a backing file, read off the UI isolate. Null when the
/// file cannot be read.
Future<String?> _digestBackingFile(String path) => Isolate.run(
  () => switch (const NativeStorageIo().digestFile(path)) {
    FileDigested(:final sha256) => sha256,
    _ => null,
  },
);

/// Starts a helper with posix_spawn and hands its pipes, its exit status and
/// its kill to the client that asked: the update and Wi-Fi clients take the
/// same shape.
Future<RunningUpdateHelper> startHelper(
  String executable,
  List<String> arguments,
) async {
  final process = await startProcess(executable, arguments);
  return (
    stdout: process.stdout,
    stderr: process.stderr,
    exitCode: process.exitCode,
    kill: process.kill,
  );
}

/// [PortDirectory] over `dart:ui`'s [IsolateNameServer], which is one registry
/// per Dart VM and therefore shared by every engine in the process.
class IsolateNameServerDirectory implements PortDirectory {
  /// Creates an [IsolateNameServerDirectory].
  const new();

  @override
  SendPort? lookup(String name) => IsolateNameServer.lookupPortByName(name);

  @override
  void publish(String name, SendPort port) {
    // Registering refuses a taken name, and a name outlives the isolate that
    // took it, so a stale mapping has to be removed first.
    IsolateNameServer.removePortNameMapping(name);
    IsolateNameServer.registerPortWithName(port, name);
  }
}
