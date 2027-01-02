import 'dart:async';

import 'package:backing_repository/backing_repository.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:controller_repository/controller_repository.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/application/performance_names.dart';
import 'package:segno/app/cubit/settings_recovery_cubit.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/settings_mix_persistence.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/backing/application/backing_player.dart';
import 'package:segno/backing/application/session_backing.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/companion/application/companion_bridge.dart';
import 'package:segno/control/control.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/looper/application/backing_settings.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/settings_owners.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/application/track_transport_settings.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/looper_notices_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/application/session_track_names.dart';
import 'package:segno/session/session.dart';
import 'package:segno/session/session_mapping.dart';
import 'package:segno/setlists/setlists.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:update_repository/update_repository.dart';

/// Owns the running rig's transaction actors and their disposal order.
///
/// Widgets borrow these actors. Startup is explicit so presentation can attach
/// failure listeners before independent settings loads begin.
class AppRuntime {
  /// Builds one set of owners over the application's injected repositories.
  new({
    required LooperRepository repository,
    required SettingsRepository settings,
    required this.mix,
    required ControllerRepository controllers,
    required MidiDeviceRepository midiDevices,
    required PedalRepository pedal,
    required PerformanceRepository performance,
    required SessionRepository sessions,
    required StorageRepository storage,
    required BackingRepository backing,
    required UpdateRepository updates,
    required GuardRegistry guards,
    InstrumentRepository? instruments,
    ({CompanionRepository repository, FxCatalogueRepository fxCatalogue})?
    companion,
  }) : _looper = repository {
    _settings = settings;
    fxPersistence = FxChainPersistence(looper: repository);
    fxEdits = FxEdits(
      looper: repository,
      settings: settings,
      persistence: fxPersistence,
    );
    mixPersistence = SettingsMixPersistence(settings);
    tempo = TempoSettings(
      log: AppLog.sink,
      repository: repository,
      settings: settings,
    );
    playback = PlaybackSettings(
      log: AppLog.sink,
      repository: repository,
      settings: settings,
    );
    record = RecordSettings(
      log: AppLog.sink,
      repository: repository,
      settings: settings,
    );
    fade = FadeSettings(
      log: AppLog.sink,
      repository: repository,
      settings: settings,
      blocked: () => takeLocked,
      sessionBlocked: () => fxPersistence.sessionTransitionActive,
    );
    timing = RecordTimingSettings(
      log: AppLog.sink,
      repository: repository,
      settings: settings,
    );
    tuner = TunerSettings(settings: settings);
    transport = TrackTransportSettings(settings: settings);
    backingSettings = BackingSettings(
      log: AppLog.sink,
      repository: repository,
      settings: settings,
      backing: backing,
    );
    backingPlayer = BackingPlayer(
      repository: backing,
      settings: backingSettings,
    );
    this.instruments = instruments == null
        ? null
        : InstrumentSettings(
            log: AppLog.sink,
            looper: repository,
            instruments: instruments,
            settings: settings,
            mix: mix,
            fxPersistence: fxPersistence,
          );
    owners = SettingsOwners([
      ...tempo.owners,
      ...playback.owners,
      ...record.owners,
      ...timing.owners,
      ...fade.owners,
      ...backingSettings.owners,
      ...?this.instruments?.owners,
    ]);
    // App-wide: shutdown asks it about transfers outside the Storage page.
    this.storage = StorageCubit(
      repository: storage,
      sampleRate: () => repository.state.status.sampleRate,
    );
    power = PowerCubit(
      log: AppLog.sink,
      stopTransport: () {
        // A song that waits for the loops to stop does not open now.
        setlists.stopWaiting();
        for (final track in repository.state.tracks) {
          repository.stopTrack(channel: track.channel);
        }
        // The click ends with the tracks. These play on their own, and the
        // stems of a recording can take minutes from here.
        backingPlayer.stop();
        sessions.stopAudition();
      },
      flush: prepareShutdown,
      storage: storage,
      guards: guards,
      pedalGoodbye: pedal.goodbye,
      pedalResume: pedal.resume,
      powerOff: updates.powerOff,
      reboot: updates.reboot,
      // RAUC's own state, asked again before the goodbye face (#1498).
      updateInstalling: updates.installInProgress,
    );
    looperNotices = LooperNoticesCubit(repository: repository);
    settingsRecovery = SettingsRecoveryCubit(
      log: AppLog.sink,
      owners: owners,
      mix: mix,
    );
    looper = LooperBloc(
      repository: repository,
      settings: settings,
      transport: transport,
      mixSettings: mix,
      fxPersistence: fxPersistence,
      takeLocked: () => takeLocked,
    );
    control = ControlCubit(
      log: AppLog.sink,
      looper: repository,
      settings: settings,
      mixSettings: mix,
      fxPersistence: fxPersistence,
      ownedValues: OwnedValuePort(
        looper: repository,
        clickVolume: tempo.clickVolumeControl,
        clickMode: tempo.clickModeControl,
        recordStart: tempo.recordStartControl,
        decay: playback.decayControl,
        oneShot: playback.oneShotControl,
        recordLength: record,
        recordTiming: timing,
        fade: fade,
        backing: backingSettings,
        instruments: this.instruments,
      ),
      fadeSettings: fade,
      loopQuantize: playback.loopQuantizeOwner,
      tunerSettings: tuner,
      transport: transport,
      pedal: pedal,
      performance: performance,
      controller: controllers,
      midiDevices: midiDevices,
      instruments: instruments,
      backing: backingPlayer,
      backingSettings: backingSettings,
      tempo: tempo,
      takeLocked: () => takeLocked,
      inputLocked: () => _closing || fxPersistence.sessionTransitionActive,
      // The session commands a control can be assigned, the Sessions face,
      // each session load and the release of held momentaries.
      sessions: sessions.controls,
    );
    // Loaded on its own. The session baseline in [start] waits for the names;
    // ones that cannot be read leave it without one.
    tracks = TracksCubit(settings: settings);
    unawaited(tracks.load());
    fxPresets = FxPresetsCubit(settings: settings);
    unawaited(fxPresets.load());
    // Created with the runtime, so it listens before the engine reports the
    // boot device (the names key off the open device).
    inputs = InputsCubit(settings: settings, repository: repository);
    outputs = OutputsCubit(settings: settings, repository: repository);
    sessionSettings = SessionSettingsCoordinator(
      looper: repository,
      mix: mix,
      fx: fxPersistence,
      owners: owners,
      tempo: tempo,
      playback: playback,
      record: record,
      timing: timing,
      fade: fade,
      backing: SessionBackingPort(
        player: backingPlayer,
        settings: backingSettings,
      ),
      instruments: this.instruments,
      trackNames: SessionTrackNamesPort(
        settle: tracks.settle,
        holdRenames: tracks.holdRenames,
        current: () => tracks.state.given,
        loadConsole: () =>
            settings.loadConsoleTrackNames(tracks.state.names.length),
        install: tracks.install,
        save: tracks.save,
      ),
    );
    session = SessionCubit(
      log: AppLog.sink,
      repository: sessions,
      looper: repository,
      performance: performance,
      settings: settings,
      mixSettings: mix,
      mixPersistence: mixPersistence,
      fxPersistence: fxPersistence,
      captureSettings: sessionSettings,
      controls: sessions.controls,
      guards: guards,
    );
    setlists = SetlistsCubit(
      sessions: sessions,
      looper: repository,
      log: AppLog.sink,
    );
    backingView = BackingCubit(
      player: backingPlayer,
      sessionBlocked: () => fxPersistence.sessionTransitionActive,
    );
    backingMixView = BackingMixCubit(settings: backingSettings);
    _companion = companion == null
        ? null
        : (
            repository: companion.repository,
            bridge: CompanionBridge(
              looper: repository,
              mix: mix,
              settings: settings,
              fxPersistence: fxPersistence,
              fxEdits: fxEdits,
              fxPresets: fxPresets,
              fxCatalogue: companion.fxCatalogue,
              tempo: tempo,
              backing: backingSettings,
              fade: fade,
              timing: timing,
              record: record,
              playback: playback,
              transport: transport,
              control: control,
              pedal: pedal,
              tracks: tracks,
              inputs: inputs,
              outputs: outputs,
              instruments: this.instruments,
              session: session,
              setlists: setlists,
              sessionControls: sessions.controls,
              performance: performance,
              takeLocked: () => takeLocked,
              shutsDown: () => shutsDown,
              log: AppLog.sink,
            ),
          );
  }

  /// Shared durable mix owner supplied by bootstrap.
  final MixSettingsCoordinator mix;

  /// Settings store adapter shared by session capture and mix transactions.
  late final MixSettingsPersistence mixPersistence;

  /// Application-owned FX save queue.
  late final FxChainPersistence fxPersistence;

  /// The one owner of effect edits, borrowed by every page that makes them.
  late final FxEdits fxEdits;

  /// Application transaction owners, borrowed by presentation adapters.
  late final TempoSettings tempo;
  late final PlaybackSettings playback;
  late final RecordSettings record;
  late final RecordTimingSettings timing;
  late final FadeSettings fade;

  /// The tuner's appliance preferences, read by the reading and the foot
  /// Tuner.
  late final TunerSettings tuner;

  /// How tracks start and stop, read by every control that does either.
  late final TrackTransportSettings transport;

  /// The backing mix and click pan owners, and the player's one owner
  /// (#1200), with the cubit that presents it.
  late final BackingSettings backingSettings;
  late final BackingPlayer backingPlayer;
  late final BackingCubit backingView;
  late final BackingMixCubit backingMixView;

  /// The instruments' edits and their owner (#1197); null without an
  /// instrument repository.
  late final InstrumentSettings? instruments;

  /// The owned settings that run on the shared owner, in their fixed order.
  late final SettingsOwners owners;

  /// Single transport, controller, session and shutdown actors.
  late final LooperBloc looper;

  /// The looper's refusals and warnings, for the shell's notices.
  late final LooperNoticesCubit looperNotices;

  /// The settings owners' and the mix's failures and recoveries, for the
  /// shell's notices.
  late final SettingsRecoveryCubit settingsRecovery;

  late final ControlCubit control;
  late final SessionCubit session;

  /// The setlists and the set being played.
  late final SetlistsCubit setlists;

  /// The player's settings as a session keeps them.
  late final SessionSettingsCoordinator sessionSettings;

  /// The track names. Owned here rather than by the widget tree because a
  /// session saves and brings them (SEG-252).
  late final TracksCubit tracks;

  /// The player's saved sounds. Owned here because the companion app shows
  /// and changes them too.
  late final FxPresetsCubit fxPresets;

  /// What the player calls each hardware input. Owned here, beside [tracks],
  /// because a take's arm records both (#1799).
  late final InputsCubit inputs;

  /// What the player calls each output.
  late final OutputsCubit outputs;

  /// The rig's effect chains, as a take's arm records them (#375).
  PerformanceChains currentChains() => performanceChainsFromLooper(_looper);

  /// What the player calls each track and input, as a take's arm records
  /// them (#1799).
  PerformanceNames currentNames() =>
      performanceNames(tracks: tracks.state.names, inputs: inputs.state.names);
  late final PowerCubit power;

  /// Volumes, capacity, eject, and whether a transfer is in flight.
  late final StorageCubit storage;

  /// The phones and tablets, and what shows them this runtime; null without a
  /// companion repository.
  late final ({CompanionRepository repository, CompanionBridge bridge})?
  _companion;

  final LooperRepository _looper;
  late final SettingsRepository _settings;
  bool _closing = false;
  Future<void>? _startFuture;
  Future<void>? _closeFuture;

  /// Prevents new takes during shutdown, session transitions, disposal and
  /// while audio starts (an audio warm-up, #1533, or an owed record offset,
  /// #1541): the performance master tap sits before the master gain those
  /// silence with, so a take would hold what nobody heard.
  bool get takeLocked =>
      _closing ||
      power.state.isUiUp ||
      fxPersistence.sessionTransitionActive ||
      _looper.state.status.starting;

  /// Whether the last save runs or is done: a change from now on would be
  /// heard and never kept. It ends when the player stays on.
  bool get shutsDown => _closing || power.state.isShuttingDown;

  /// Starts independent restores together; callers can observe load failures.
  Future<void> start() {
    if (_closing) return Future<void>.value();
    return _startFuture ??=
        Future.wait<void>([
          tempo.load(),
          playback.load(),
          record.load(),
          timing.load(),
          fade.load(),
          tuner.load(),
          transport.load(),
          backingSettings.load(),
          backingPlayer.start(),
          ?instruments?.load(),
          control.load(),
          setlists.load(),
        ]).then((_) async {
          await session.recordBaseline();
          // The stage names the next song of a set that was being played.
          if (setlists.state.playing != null) await session.refreshSessions();
        });
  }

  /// Lets phones and tablets in, when the player turned them on. Nothing waits
  /// for it, and it comes after [start] and the first frame.
  void startCompanion() {
    if (_closing) return;
    if (_companion case (:final repository, :final bridge)?) {
      bridge.start();
      repository.attach(bridge);
      unawaited(repository.load());
    }
  }

  Future<void> _closeCompanion() async {
    await _companion?.repository.close();
    await _companion?.bridge.close();
  }

  /// Retires controls, recovers on explicit retry, and confirms durable writes.
  Future<void> prepareShutdown({required bool retry}) async {
    if (retry) {
      if (fxPersistence.sessionBootRecoveryRequired) {
        await session.retryLoadedSession();
        if (fxPersistence.sessionBootRecoveryRequired) {
          throw StateError('Session boot settings still need recovery');
        }
      }
    }
    final controllers = control.flushMidiConfiguration(retireControls: true);
    try {
      await controllers;
    } on ControlCleanupPending {
      // Retry repairs the owner before the owed release below.
      // Initial shutdown must remain blocked.
      if (!retry) rethrow;
    }
    if (retry) {
      // Retry repairs what it can. What still blocks is decided by the
      // flushes below, under one rule: an owed value does not block on its
      // own, because storage holds it and the next start replays it.
      await mix.recover();
      await owners.recover();
      await control.flushMidiConfiguration(retireControls: true);
    }
    await fxPersistence.flush();
    final mixResult = await mix.flush();
    if (!mixResult.isOk) throw MixSettingsRecoveryException(mixResult);
    if (await owners.flush() case final failure?) {
      throw StateError('${failure.key.name} was not confirmed');
    }
    await _writeSettings();
  }

  /// How long the end of the app waits for the drive to take the settings. A
  /// write takes a fraction of it; a full or dead drive takes none.
  static const Duration settingsWriteLimit = Duration(seconds: 2);

  /// Puts the last changes on the drive. One that does not take them never
  /// keeps Segno on.
  Future<void> _writeSettings() async {
    try {
      await _settings.flush().timeout(settingsWriteLimit);
    } on Exception catch (error) {
      AppLog.warn('shutdown: the last settings were not saved: $error');
    }
  }

  /// Stops ingress immediately, then disposes owners in dependency order.
  Future<void> close() {
    if (_closeFuture != null) return _closeFuture!;
    _closing = true;
    // Runs none of their commands from here on.
    final companionClosed = _closeCompanion();
    control.retireInput();
    // Cancel delayed halt immediately; Session still needs the live controls.
    final powerClosed = power.close();
    final sessionClosed = session.close();
    return _closeFuture = _close(companionClosed, powerClosed, sessionClosed);
  }

  Future<void> _close(
    Future<void> companionClosed,
    Future<void> powerClosed,
    Future<void> sessionClosed,
  ) async {
    Object? firstError;
    StackTrace? firstStack;
    // Always dispose the remaining owners even if one reports a failure.
    for (final dispose in [
      // First: its commands and its view need every owner below.
      () => companionClosed,
      () => powerClosed,
      () => sessionClosed,
      setlists.close,
      control.close,
      looper.close,
      looperNotices.close,
      settingsRecovery.close,
      tracks.close,
      fxPresets.close,
      inputs.close,
      outputs.close,
      storage.close,
      // UI teardown starts debounced saves; confirm them while their owners
      // and the repository still live. A failure must not skip disposal.
      fxPersistence.flush,
      backingView.close,
      backingMixView.close,
      backingPlayer.close,
      backingSettings.close,
      fade.close,
      tuner.close,
      transport.close,
      ?instruments?.close,
      timing.close,
      record.close,
      playback.close,
      tempo.close,
      mix.close,
      fxEdits.close,
      fxPersistence.close,
      _writeSettings,
    ]) {
      try {
        await dispose();
      } on Object catch (error, stack) {
        firstError ??= error;
        firstStack ??= stack;
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }
}
