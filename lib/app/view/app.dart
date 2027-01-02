import 'dart:async';

import 'package:backing_repository/backing_repository.dart';
import 'package:brightness_repository/brightness_repository.dart';
import 'package:clock/clock.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:console_services_repository/console_services_repository.dart';
import 'package:controller_repository/controller_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/application/app_runtime.dart';
import 'package:segno/app/backup_notices.dart';
import 'package:segno/app/cubit/bluetooth_retired_cubit.dart';
import 'package:segno/app/cubit/low_power_cubit.dart';
import 'package:segno/app/cubit/settings_recovery_cubit.dart';
import 'package:segno/app/external_feedback_notices.dart';
import 'package:segno/app/foot_session_catalogue.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/output_fault_notice.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/app/setlists_sessions.dart';
import 'package:segno/app/view/encoder_navigation.dart';
import 'package:segno/app/view/offscreen_pass_warmup.dart';
import 'package:segno/app/view/standing_notices.dart';
import 'package:segno/app/view/use_in_loop_notices.dart';
import 'package:segno/appliance/appliance_host.dart';
import 'package:segno/appliance/cubit/display_brightness_cubit.dart';
import 'package:segno/appliance/cubit/idle_dim_cubit.dart';
import 'package:segno/appliance/cubit/visible_area_cubit.dart';
import 'package:segno/appliance/idle_dim_host.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/cubit/power_inputs_cubit.dart';
import 'package:segno/appliance/power_off/power_goodbye.dart';
import 'package:segno/appliance/power_off/power_host.dart';
import 'package:segno/appliance/software_brightness.dart';
import 'package:segno/appliance/startup/startup_cover.dart';
import 'package:segno/appliance/visible_area_fit.dart';
import 'package:segno/appliance/wifi_reconnect_hold_host.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/common/motion_first.dart';
import 'package:segno/companion/application/companion_console_name.dart';
import 'package:segno/console_leds/cubit/console_leds_cubit.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/control/model/foot_sessions.dart';
import 'package:segno/control/view/external_pedals/plugged_pedal.dart';
import 'package:segno/instruments/view/computer_keys_host.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_backing_cubit.dart';
import 'package:segno/library/cubit/library_loop_cubit.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/looper_notices_cubit.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/cubit/track_transport_cubit.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/model/owned_setting.dart';
import 'package:segno/looper/model/stored_track_name.dart';
import 'package:segno/looper/view/sound/sound_warm_up.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/pedal/cubit/encoder_cubit.dart';
import 'package:segno/pedal/pedal.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/session/session.dart';
import 'package:segno/setlists/setlists.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno/tuner/cubit/tuner_cubit.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:segno/update/usb/cubit/take_running.dart';
import 'package:segno/update/usb/cubit/usb_update_cubit.dart';
import 'package:segno/visualizer/application/readout_pedal_facts.dart';
import 'package:segno/visualizer/application/readout_view_facts.dart';
import 'package:segno/visualizer/application/waveform_display_controller.dart';
import 'package:segno/visualizer/cubit/readout_display_cubit.dart';
import 'package:segno/visualizer/cubit/readout_views_cubit.dart';
import 'package:segno/visualizer/visualizer.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';
import 'package:update_repository/update_repository.dart';
import 'package:wifi_repository/wifi_repository.dart';

/// The root application widget.
class App extends StatefulWidget {
  /// Creates an [App] driven by the injected repositories.
  ///
  /// The repositories are injected so tests can supply fakes instead of the
  /// native device, and [readout] over a no-op window service instead of the
  /// link to the Track display.
  const new({
    required this.repository,
    required this.controllerRepository,
    required this.midiDeviceRepository,
    required this.settings,
    required this.mixSettings,
    required this.readout,
    required this.sessionRepository,
    required this.performanceRepository,
    required this.guards,
    required this.backingRepository,
    required this.updates,
    required this.wifi,
    required this.brightness,
    required this.displayOutputs,
    required this.touchCalibration,
    required this.consoleFacts,
    required this.storage,
    required this.pedalRepository,
    required this.console,
    required this.fxCatalogue,
    this.instrumentRepository,
    this.abletonLibrary,
    this.companionRepository,
    this.audioRecoveryConfig,
    this.savedAudioConfig,
    this.appliance = false,
    this.cardSharesTouchController,
    super.key,
  });

  /// The software-update repository. The app entrypoint injects the
  /// platform-appropriate one.
  final UpdateRepository updates;

  /// Appliance WiFi repository (Control Center).
  final WifiRepository wifi;

  /// Appliance brightness (per-panel DDC/CI).
  final BrightnessRepository brightness;

  /// Which connector each window is shown on and whether a panel is plugged
  /// in.
  final DisplayOutputsRepository displayOutputs;

  /// Reads and sets each panel's touch calibration.
  final TouchCalibrationRepository touchCalibration;

  /// Reads what the appliance knows about itself — the disk, the box, and
  /// where it can export to.
  final ConsoleFactsRepository consoleFacts;

  /// Where a write may go: Internal and the USB volumes. The entrypoint
  /// injects the appliance's. Restart and shutdown refuse while it holds a
  /// lease and wait for leases taken after the save.
  final StorageRepository storage;

  /// The console's services: the rear power button's presses, among
  /// others the composition root wires outside the app.
  final ConsoleServicesRepository console;

  /// The factory effects catalogue, read the first time an Effects surface
  /// asks for it and kept.
  final FxCatalogueRepository fxCatalogue;

  /// Whether this is the console, as the composition root decided it.
  /// Settings shows Power only there.
  final bool appliance;

  /// Whether a sound card is on the USB controller the touch screens use,
  /// which makes its port the wrong one (SEG-302). Null off the console.
  final bool Function(int card)? cardSharesTouchController;

  /// The app's one guard table (accepted behaviour 6.12), shared with the
  /// session and performance repositories it was built with. Required: an
  /// owner checking a private table would refuse nothing.
  final GuardRegistry guards;

  /// The shared looper repository (owns the audio engine).
  final LooperRepository repository;

  /// Owns controller sources and forwards exact console inputs.
  final ControllerRepository controllerRepository;

  /// The MIDI input device repository (owns the foot-controller lifecycle). It
  /// borrows the long-lived native MIDI source from [controllerRepository] and
  /// never disposes it; the [MidiSetupCubit] projects its state.
  final MidiDeviceRepository midiDeviceRepository;

  /// The pedal repository over the console board's link. Owned by the
  /// [PedalCubit], which disposes it.
  final PedalRepository pedalRepository;

  /// The pinned audio config a boot auto-start could not open, handed to the
  /// [AudioRecoveryCubit] so the engine auto-starts when that device reappears.
  /// `null` (the default) when the engine started or there is no pinned device.
  final EngineConfig? audioRecoveryConfig;

  /// The audio config saved at the start, handed to the [AudioSetupCubit],
  /// whose page shows it while nothing has opened. `null` (the default) when
  /// none is saved.
  final StoredAudioConfig? savedAudioConfig;

  /// The shared settings repository (persists latency calibration + config).
  final SettingsRepository settings;

  /// The shared mix transaction owner created before audio bootstrap.
  final MixSettingsCoordinator mixSettings;

  /// The Track display: the secondary output-waveform window.
  final ReadoutRepository readout;

  /// The shared session repository (save/load + export), sharing the engine.
  final SessionRepository sessionRepository;

  /// The shared performance-recording repository, sharing the engine.
  final PerformanceRepository performanceRepository;

  /// The backing player's repository and managed store (#1200), sharing the
  /// engine.
  final BackingRepository backingRepository;

  /// The instruments' engine side (#1197), sharing the engine; null runs
  /// the app without instruments (tests that do not need them).
  final InstrumentRepository? instrumentRepository;

  /// The Live device presets on Internal and the mounted drives (SEG-109);
  /// null runs the app without them (tests that do not need them).
  final AbletonLibraryRepository? abletonLibrary;

  /// The phones and tablets that control the console (SEG-295); null runs the
  /// app without them (tests that do not need them).
  final CompanionRepository? companionRepository;

  @override
  State<App> createState() => _AppState();
}

/// Keeps the injected pedal and storage for the life of this state, so a
/// replacement [App] keeps [ControlCubit], [PedalCubit], and dialog routes
/// on one repository.
class _AppState extends State<App> {
  StreamSubscription<PowerState>? _powerNoticeSubscription;
  late final PedalRepository _pedal;
  late final StorageRepository _storage;
  late final AppRuntime _runtime;
  late final RecordOptionsCubit _recordView;

  /// Whether this is the console, as the composition root decided it.
  late final ApplianceHost _applianceHost;
  StreamSubscription<SettingsRecoveryState>? _settingsRecoverySubscription;

  /// The app's one notice centre (#1562), held while the Power screen is up.
  late final NoticesCubit _notices;
  late final TempoCubit _tempoView;
  StreamSubscription<LooperNotice?>? _looperNoticeSubscription;
  late final ExternalFeedbackNotices _externalFeedback;
  late final BackupNotices _backupNotices;
  late final PlaybackOptionsCubit _playbackView;
  late final TrackTransportCubit _transportView;
  late final RecordTimingCubit _timingView;
  late final FadeDurationsCubit _fadeView;

  /// The edit panel over the stage (SEG-233), for the process.
  late final StageEditCubit _stageEdit;

  @override
  void initState() {
    super.initState();
    _notices = NoticesCubit(stopwatch: Stopwatch.new);
    _applianceHost = ApplianceHost(isConsole: widget.appliance);
    _pedal = widget.pedalRepository;
    _storage = widget.storage;
    _runtime = AppRuntime(
      repository: widget.repository,
      settings: widget.settings,
      mix: widget.mixSettings,
      controllers: widget.controllerRepository,
      midiDevices: widget.midiDeviceRepository,
      pedal: _pedal,
      performance: widget.performanceRepository,
      sessions: widget.sessionRepository,
      storage: _storage,
      backing: widget.backingRepository,
      instruments: widget.instrumentRepository,
      updates: widget.updates,
      guards: widget.guards,
      companion: switch (widget.companionRepository) {
        final repository? => (
          repository: repository,
          fxCatalogue: widget.fxCatalogue,
        ),
        null => null,
      },
    );
    _powerNoticeSubscription = _runtime.power.stream.listen(
      (state) => _notices.setHeld(held: state.isUiUp),
    );
    _settingsRecoverySubscription = _runtime.settingsRecovery.stream.listen(
      (state) => _showSettingsRecovery(state.notice),
    );
    _tempoView = TempoCubit(settings: _runtime.tempo);
    // Refusals and warnings from any surface, so a press that did nothing is
    // never silent: a take that recorded its input's Post effects into
    // itself (#1713) and a length Undo or Redo that did nothing (#1168) are
    // said on their track too.
    _looperNoticeSubscription = _runtime.looperNotices.stream.listen(
      _showLooperNotice,
    );
    // What a CTRL-jack pedal or a MIDI control just did (SEG-116): they have
    // no LEDs and no face, so the top bar confirms it.
    _externalFeedback = ExternalFeedbackNotices(
      feedback: _runtime.control.externalFeedback,
      notices: _notices,
      trackNames: () => _runtime.tracks.state.names,
      rig: () => _runtime.control.state.rig,
      fadeUnit: () => _runtime.fade.live.unit,
    );
    // A backup to USB, in the band for as long as it copies (SEG-230).
    _backupNotices = BackupNotices(
      exports: _storage.exports,
      notices: _notices,
    );
    _playbackView = PlaybackOptionsCubit(settings: _runtime.playback);
    _transportView = TrackTransportCubit(settings: _runtime.transport);
    _recordView = RecordOptionsCubit(settings: _runtime.record);
    _timingView = RecordTimingCubit(settings: _runtime.timing);
    _fadeView = FadeDurationsCubit(settings: _runtime.fade);
    _stageEdit = StageEditCubit();
    final started = _runtime.start().catchError((
      Object error,
      StackTrace stack,
    ) {
      AppLog.error('settings startup failed', error: error, stack: stack);
    });
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(_startCompanion(after: started)),
    );
  }

  /// Lets phones and tablets in [after] the console itself has started. What
  /// breaks here leaves the console without them.
  Future<void> _startCompanion({required Future<void> after}) async {
    await after;
    try {
      _runtime.startCompanion();
    } on Object catch (error, stack) {
      AppLog.error('companion startup failed', error: error, stack: stack);
    }
  }

  /// Loads the MIDI clock settings after the saved tempo: the engine refuses
  /// a tempo once another device sets it.
  Future<void> _loadMidiSync(MidiSyncCubit cubit) async {
    try {
      await _runtime.tempo.load();
    } on Object catch (_) {
      // The runtime's start reports it.
    }
    await cubit.load();
  }

  @override
  void dispose() {
    unawaited(_powerNoticeSubscription?.cancel());
    // Releases the power button's grab and stops its reader.
    unawaited(widget.console.close());
    unawaited(_settingsRecoverySubscription?.cancel());
    unawaited(_looperNoticeSubscription?.cancel());
    unawaited(_externalFeedback.close());
    unawaited(_backupNotices.close());
    unawaited(_notices.close());
    unawaited(
      _closeControlOwners().catchError((Object error, StackTrace stack) {
        AppLog.error('application teardown failed', error: error, stack: stack);
      }),
    );
    super.dispose();
  }

  Future<void> _closeControlOwners() async {
    // Runtime close stops control ingress synchronously, before adapters close.
    final closed = _runtime.close();
    await Future.wait([
      _timingView.close(),
      _fadeView.close(),
      _stageEdit.close(),
      _recordView.close(),
      _playbackView.close(),
      _transportView.close(),
      _tempoView.close(),
      closed,
    ]);
  }

  /// What a settings owner or the mix owner reported (#1562): a value it
  /// owes is a must-act message with Retry until the owner is ready again;
  /// a change it refused passes by, and is dropped while that recovery
  /// stands (one cause, one notice).
  void _showSettingsRecovery(SettingsRecoveryNotice? notice) {
    if (!mounted) return;
    final recovery = _runtime.settingsRecovery;
    switch (notice) {
      case null:
        return;
      case OwnedRecoveryRequired(:final setting):
        final owned = _ownedNotice(setting);
        _notices.raise(
          Notice(
            id: owned.id,
            tone: NoticeTone.warning,
            title: owned.recovery,
            action: retryAction(owned.id, () => recovery.retryOwned(setting)),
          ),
        );
      case OwnedRefused(:final setting, :final ready):
        final owned = _ownedNotice(setting);
        // A recovery resolved without its Retry no longer stands.
        if (ready) _notices.clear(owned.id);
        _notices.show(
          Notice(id: owned.id, tone: NoticeTone.warning, title: owned.refused),
        );
      case OwnedRecovered(:final setting):
        _notices.clear(_ownedNotice(setting).id);
      case MixRecoveryRequired(:final stopped):
        // Critical when audio was stopped to protect the settings.
        _notices.raise(
          Notice(
            id: AppNoticeId.mixSettings,
            tone: stopped ? NoticeTone.critical : NoticeTone.warning,
            title: (l10n) => l10n.mixSettingsRecoveryTitle,
            body: stopped ? (l10n) => l10n.mixSettingsStoppedBody : null,
            action: retryAction(AppNoticeId.mixSettings, recovery.retryMix),
          ),
        );
      case MixRefused(
        :final notSaved,
        :final recoveryRequired,
        :final overBudget,
      ):
        if (!recoveryRequired) _notices.clear(AppNoticeId.mixSettings);
        // Said as an effect that does not fit is.
        if (overBudget) {
          _notices.show(
            Notice(
              id: AppNoticeId.fx,
              tone: NoticeTone.warning,
              title: (l10n) => l10n.fxNoRoomForSetting,
            ),
          );
          return;
        }
        _notices.show(
          Notice(
            id: AppNoticeId.mixSettings,
            tone: NoticeTone.warning,
            title: (l10n) => notSaved
                ? l10n.mixSettingsNotSaved
                : l10n.mixSettingsNotApplied,
          ),
        );
      case MixRecovered():
        _notices.clear(AppNoticeId.mixSettings);
    }
  }

  static ({String id, NoticeText recovery, NoticeText refused}) _ownedNotice(
    OwnedSetting key,
  ) => switch (key) {
    OwnedSetting.clickVolume => (
      id: AppNoticeId.clickSettings,
      recovery: (l10n) => l10n.clickSettingsRecoveryTitle,
      refused: (l10n) => l10n.clickSettingsRefusedTitle,
    ),
    OwnedSetting.hearClick => (
      id: AppNoticeId.clickModeSettings,
      recovery: (l10n) => l10n.clickModeSettingsRecoveryTitle,
      refused: (l10n) => l10n.clickModeSettingsRefusedTitle,
    ),
    OwnedSetting.recordStart => (
      id: AppNoticeId.recordStartSettings,
      recovery: (l10n) => l10n.recordStartSettingsRecoveryTitle,
      refused: (l10n) => l10n.recordStartSettingsRefusedTitle,
    ),
    OwnedSetting.decay => (
      id: AppNoticeId.decaySettings,
      recovery: (l10n) => l10n.decaySettingsRecoveryTitle,
      refused: (l10n) => l10n.decaySettingsRefusedTitle,
    ),
    OwnedSetting.oneShot => (
      id: AppNoticeId.oneShotSettings,
      recovery: (l10n) => l10n.oneShotSettingsRecoveryTitle,
      refused: (l10n) => l10n.oneShotSettingsRefusedTitle,
    ),
    OwnedSetting.recordLength => (
      id: AppNoticeId.recordLengthSettings,
      recovery: (l10n) => l10n.recordLengthSettingsRecoveryTitle,
      refused: (l10n) => l10n.recordLengthSettingsRefusedTitle,
    ),
    OwnedSetting.recordTiming => (
      id: AppNoticeId.recordTimingSettings,
      recovery: (l10n) => l10n.recordTimingSettingsRecoveryTitle,
      refused: (l10n) => l10n.recordTimingSettingsRefusedTitle,
    ),
    OwnedSetting.fade => (
      id: AppNoticeId.fadeSettings,
      recovery: (l10n) => l10n.fadeSettingsRecoveryTitle,
      refused: (l10n) => l10n.fadeSettingsRefusedTitle,
    ),
    OwnedSetting.backingMix => (
      id: AppNoticeId.backingMixSettings,
      recovery: (l10n) => l10n.backingMixSettingsRecoveryTitle,
      refused: (l10n) => l10n.backingMixSettingsRefusedTitle,
    ),
    OwnedSetting.clickPan => (
      id: AppNoticeId.clickPanSettings,
      recovery: (l10n) => l10n.clickPanSettingsRecoveryTitle,
      refused: (l10n) => l10n.clickPanSettingsRefusedTitle,
    ),
    OwnedSetting.followTempo => (
      id: AppNoticeId.followTempoSettings,
      recovery: (l10n) => l10n.followTempoSettingsRecoveryTitle,
      refused: (l10n) => l10n.followTempoSettingsRefusedTitle,
    ),
    OwnedSetting.pitchMode => (
      id: AppNoticeId.pitchModeSettings,
      recovery: (l10n) => l10n.pitchModeSettingsRecoveryTitle,
      refused: (l10n) => l10n.pitchModeSettingsRefusedTitle,
    ),
    OwnedSetting.loopQuantize => (
      id: AppNoticeId.loopQuantizeSettings,
      recovery: (l10n) => l10n.loopQuantizeSettingsRecoveryTitle,
      refused: (l10n) => l10n.loopQuantizeSettingsRefusedTitle,
    ),
    OwnedSetting.instruments => (
      id: AppNoticeId.instrumentsSettings,
      recovery: (l10n) => l10n.instrumentsSettingsRecoveryTitle,
      refused: (l10n) => l10n.instrumentsSettingsRefusedTitle,
    ),
  };

  void _showLooperNotice(LooperNotice? notice) {
    switch (notice) {
      case null:
        return;
      case OutputFaultNotice():
        return; // said below the providers, which hold the outputs' names
      case RecoveryRefusedNotice(:final refusal):
        _showRecoveryRefusal(refusal);
      case TapTempoRefusedNotice(:final result):
        _notices.show(
          Notice(
            id: AppNoticeId.tempoRefused,
            tone: NoticeTone.warning,
            title: tempoRefusalReason(result),
          ),
        );
      case TrackLooperNotice(:final kind, :final channel):
        switch (kind) {
          case TrackNoticeKind.inputRequired:
            _showRecordingInputRequired(channel);
          case TrackNoticeKind.recordRefused:
            _showTrackRefused(channel, _recordRefused);
          case TrackNoticeKind.memoryFull:
            _showTrackRefused(channel, _memoryFull);
          case TrackNoticeKind.overdubRefused:
            _showTrackRefused(channel, _overdubRefused);
          case TrackNoticeKind.speedRecordRefused:
            _showTrackRefused(channel, _speedRecordRefused);
          case TrackNoticeKind.transposeRecordRefused:
            _showTrackRefused(channel, _transposeRecordRefused);
          case TrackNoticeKind.fxTakePrinted:
            _showTrackRefused(channel, _fxTakePrinted);
          case TrackNoticeKind.lengthHistoryRefused:
            _showTrackRefused(channel, _lengthHistoryRefused);
        }
    }
  }

  /// An Undo or Redo the recovery path refused: a warning when it happens,
  /// telling the player what to change first.
  void _showRecoveryRefusal(RecoveryRefusal refusal) {
    if (!mounted) return;
    final (title, body) = switch ((refusal.result, refusal.action)) {
      (EngineResult.notReady, _) => (
        (AppLocalizations l10n) => l10n.recoveryWaitTitle,
        (AppLocalizations l10n) => l10n.recoveryWaitBody,
      ),
      (EngineResult.tracksChanged, RecoveryAction.undo) => (
        (AppLocalizations l10n) => l10n.recoveryBounceTitle,
        (AppLocalizations l10n) => l10n.recoveryBounceUndoBody,
      ),
      (EngineResult.tracksChanged, RecoveryAction.redo) => (
        (AppLocalizations l10n) => l10n.recoveryBounceTitle,
        (AppLocalizations l10n) => l10n.recoveryBounceRedoBody,
      ),
      (EngineResult.modeMismatch, RecoveryAction.undo) => (
        (AppLocalizations l10n) => l10n.recoveryModeTitle,
        (AppLocalizations l10n) => l10n.recoveryModeUndoBody,
      ),
      (EngineResult.modeMismatch, RecoveryAction.redo) => (
        (AppLocalizations l10n) => l10n.recoveryModeTitle,
        (AppLocalizations l10n) => l10n.recoveryModeRedoBody,
      ),
      // Only a Bounce's reports another refusal.
      (_, RecoveryAction.undo) => (
        (AppLocalizations l10n) => l10n.recoveryBounceFailedUndoTitle,
        (AppLocalizations l10n) => l10n.recoveryBounceFailedBody,
      ),
      (_, RecoveryAction.redo) => (
        (AppLocalizations l10n) => l10n.recoveryBounceFailedRedoTitle,
        (AppLocalizations l10n) => l10n.recoveryBounceFailedBody,
      ),
    };
    _notices.show(
      Notice(
        id: AppNoticeId.recoveryRefused,
        tone: NoticeTone.warning,
        title: title,
        body: body,
      ),
    );
  }

  /// A Record press on a track with no recording input: said on its track.
  void _showRecordingInputRequired(int channel) {
    if (!mounted) return;
    _notices.showOnTrack(
      channel,
      Notice(
        id: AppNoticeId.recordingInputRequired,
        tone: NoticeTone.warning,
        overline: (l10n) => l10n.noticeNoInput,
        title: (l10n) => l10n.recordingInputRequiredTitle,
      ),
    );
  }

  /// A press the engine refused on a track: a fresh capture refused twice
  /// (#1146), an overdub on a reversed track, or a length Undo or Redo that
  /// did nothing (#1168). The press is lost, so its track says why.
  void _showTrackRefused(int channel, Notice notice) {
    if (!mounted) return;
    _notices.showOnTrack(channel, notice);
  }

  static final Notice _recordRefused = Notice(
    id: AppNoticeId.recordRefused,
    tone: NoticeTone.warning,
    overline: (l10n) => l10n.noticeRecRefused,
    title: (l10n) => l10n.recordRefusedTitle,
    body: (l10n) => l10n.recordRefusedBody,
  );

  static final Notice _memoryFull = Notice(
    id: AppNoticeId.memoryFull,
    tone: NoticeTone.warning,
    overline: (l10n) => l10n.noticeRecRefused,
    title: (l10n) => l10n.recordRefusedTitle,
    body: (l10n) => l10n.recordMemoryFullBody,
  );

  static final Notice _overdubRefused = Notice(
    id: AppNoticeId.overdubRefused,
    tone: NoticeTone.warning,
    overline: (l10n) => l10n.noticeOverdubRefused,
    title: (l10n) => l10n.footReverseOverdubRefused,
  );

  static final Notice _speedRecordRefused = Notice(
    id: AppNoticeId.speedRecordRefused,
    tone: NoticeTone.warning,
    overline: (l10n) => l10n.noticeRecRefused,
    title: (l10n) => l10n.speedRecordRefused,
  );

  static final Notice _transposeRecordRefused = Notice(
    id: AppNoticeId.transposeRecordRefused,
    tone: NoticeTone.warning,
    overline: (l10n) => l10n.noticeOverdubRefused,
    title: (l10n) => l10n.transposeRecordRefused,
  );

  static final Notice _fxTakePrinted = Notice(
    id: AppNoticeId.fxTakePrinted,
    overline: (l10n) => l10n.noticeEffectsRecorded,
    title: (l10n) => l10n.fxTakePrintedTitle,
    body: (l10n) => l10n.fxTakePrintedBody,
  );

  static final Notice _lengthHistoryRefused = Notice(
    id: AppNoticeId.lengthHistoryRefused,
    tone: NoticeTone.warning,
    overline: (l10n) => l10n.noticeLengthUnchanged,
    title: (l10n) => l10n.lengthHistoryRefused,
    body: (l10n) => l10n.lengthHistoryRefusedBody,
  );

  @override
  Widget build(BuildContext context) {
    return MultiRepositoryProvider(
      providers: [
        RepositoryProvider.value(value: widget.repository),
        RepositoryProvider.value(value: _runtime.timing),
        RepositoryProvider.value(value: _runtime.tuner),
        RepositoryProvider.value(value: _runtime.record),
        RepositoryProvider.value(value: widget.controllerRepository),
        RepositoryProvider.value(value: widget.midiDeviceRepository),
        RepositoryProvider.value(value: widget.settings),
        RepositoryProvider.value(value: _runtime.mix),
        RepositoryProvider.value(value: _runtime.fxPersistence),
        RepositoryProvider.value(value: _runtime.fxEdits),
        RepositoryProvider.value(value: _runtime.sessionSettings),
        RepositoryProvider.value(value: _runtime.tempo),
        RepositoryProvider.value(value: widget.sessionRepository),
        RepositoryProvider.value(value: widget.performanceRepository),
        RepositoryProvider.value(value: widget.backingRepository),
        RepositoryProvider.value(value: _pedal),
        RepositoryProvider.value(value: widget.updates),
        RepositoryProvider.value(value: widget.wifi),
        RepositoryProvider.value(value: widget.brightness),
        RepositoryProvider.value(value: widget.displayOutputs),
        RepositoryProvider.value(value: widget.touchCalibration),
        RepositoryProvider.value(value: widget.readout),
        RepositoryProvider.value(value: widget.console),
        RepositoryProvider.value(value: widget.fxCatalogue),
        RepositoryProvider.value(value: _applianceHost),
        RepositoryProvider.value(value: widget.consoleFacts),
        RepositoryProvider.value(value: _storage),
        // The instruments' settings, for the Instruments page; absent in a
        // build without instruments.
        if (_runtime.instruments case final instruments?)
          RepositoryProvider.value(value: instruments),
        // What plays from MIDI, for the stage menu's Instruments tile.
        if (widget.instrumentRepository case final repository?)
          RepositoryProvider.value(value: repository),
        if (widget.abletonLibrary case final library?)
          RepositoryProvider.value(value: library),
        // The paired phones and tablets, for Setup › Network.
        if (widget.companionRepository case final companion?)
          RepositoryProvider.value(value: companion),
        // The one guard table (#1198), for the owners the views build: the
        // Library's exports and backups enter transfer guards on what
        // they read, and touch calibration holds its own guard.
        RepositoryProvider<GuardRegistry>.value(value: widget.guards),
        // Shared by the stage and the auto-stop notice above it.
        RepositoryProvider(create: (_) => SavedNoticeHold()),
      ],
      child: MultiBlocProvider(
        providers: [
          // Provided app-wide so the startup update banner and the settings
          // Updates section share one cubit. lazy:false so the passive check
          // (when auto-check is on) runs at launch to power the banner.
          BlocProvider(
            lazy: false,
            create: (context) {
              final cubit = UpdateCubit(
                updates: context.read<UpdateRepository>(),
                settings: context.read<SettingsRepository>(),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          // Beside UpdateCubit, so a copy from a USB drive goes on when the
          // player leaves its page, as a download does.
          BlocProvider(
            create: (context) => UsbUpdateCubit(
              storage: context.read<StorageRepository>(),
              updates: context.read<UpdateRepository>(),
              guards: context.read<GuardRegistry>(),
              takeRunning: TakeRunning(context.read<LooperRepository>()).call,
            ),
          ),
          // Each panel's brightness: DDC/CI on a panel that answers it (LG
          // TVs often do not), else a software dim over its window — the
          // main window in [MaterialApp.builder], the Track display window
          // through its readout.
          BlocProvider(
            lazy: false,
            create: (context) {
              final cubit = DisplayBrightnessCubit(
                settings: context.read<SettingsRepository>(),
                brightness: context.read<BrightnessRepository>(),
                outputs: context.read<DisplayOutputsRepository>(),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          // What the console's metal covers of each panel: the main window is
          // drawn inside the rest in [MaterialApp.builder], the Track display
          // window through its readout.
          BlocProvider(
            lazy: false,
            create: (context) {
              final cubit = VisibleAreaCubit(
                settings: context.read<SettingsRepository>(),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          // Dims both panels after the chosen idle period; IdleDimHost in
          // [MaterialApp.builder] feeds it and carries the dim to the panels.
          BlocProvider(
            lazy: false,
            create: (context) {
              final cubit = IdleDimCubit(
                settings: context.read<SettingsRepository>(),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          // Provided app-wide (not just on the looper page) so the settings
          // route — pushed on the root navigator, above the looper page — can
          // drive routing edits through the bloc, mirroring the in-view routing
          // controls. The TracksCubit below is hoisted for the same reason.
          // Remote and console controls are interpreted by ControlCubit.
          BlocProvider<NoticesCubit>.value(value: _notices),
          BlocProvider<LooperBloc>.value(value: _runtime.looper),
          BlocProvider<LooperNoticesCubit>.value(value: _runtime.looperNotices),
          BlocProvider<SessionCubit>.value(value: _runtime.session),
          BlocProvider<SetlistsCubit>.value(value: _runtime.setlists),
          BlocProvider<BackingCubit>.value(value: _runtime.backingView),
          // The Library's Use as backing, which goes on when it closes.
          BlocProvider(
            create: (context) => LibraryBackingCubit(
              player: _runtime.backingPlayer,
              performance: context.read<PerformanceRepository>(),
              sessions: context.read<SessionRepository>(),
              storage: context.read<StorageRepository>(),
              files: context.read<BackingRepository>().store,
              guards: context.read<GuardRegistry>(),
            ),
          ),
          // The Library's Use in loop, which goes on when it closes too.
          BlocProvider(
            create: (context) => LibraryLoopCubit(
              looper: context.read<LooperRepository>(),
              performance: context.read<PerformanceRepository>(),
              sessions: context.read<SessionRepository>(),
              storage: context.read<StorageRepository>(),
              files: context.read<BackingRepository>().store,
              guards: context.read<GuardRegistry>(),
            ),
          ),
          BlocProvider<BackingMixCubit>.value(value: _runtime.backingMixView),
          BlocProvider<TracksCubit>.value(value: _runtime.tracks),
          // The edit panel over the stage (SEG-233): opened from the stage,
          // from Sound above it and from the keyboard, so it is held here.
          BlocProvider<StageEditCubit>.value(value: _stageEdit),
          // The player's saved sounds. Three FX surfaces touch the same list —
          // the two editors save into it, the library recalls from it, and My
          // presets renames and deletes in it — so it is owned once, here,
          // rather than per page.
          // The factory catalogue Add effects offers, read on the first
          // Effects open (openFx asks for it) and kept for the process.
          BlocProvider(
            create: (context) => FxCatalogueCubit(
              repository: context.read<FxCatalogueRepository>(),
              log: AppLog.sink,
            ),
          ),
          BlocProvider(
            create: (context) {
              final cubit = FxPresetsCubit(
                settings: context.read<SettingsRepository>(),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          // Beside the track names and for the same reason: an input is called
          // what the player calls it on every surface that shows one — the
          // Audio face's input list, the Tracks routing summary, and the
          // per-track lane list — so the names load once, here.
          // The runtime creates it, eagerly: the names key off the OPEN
          // DEVICE, so the cubit has to be listening before the engine
          // reports one, and a take's arm records them (#1799).
          BlocProvider<InputsCubit>.value(value: _runtime.inputs),
          // Destination names, the output-side twin of the inputs above.
          BlocProvider<OutputsCubit>.value(value: _runtime.outputs),
          // The tuner is lazy on purpose, unlike its neighbours: it subscribes
          // to the looper stream and arms the engine, and a console that never
          // opens the Tuner face should pay for neither.
          BlocProvider(
            create: (context) => TunerCubit(
              repository: context.read<LooperRepository>(),
              settings: context.read<TunerSettings>(),
            ),
          ),
          BlocProvider(
            create: (context) {
              final cubit = HighContrastCubit(
                settings: context.read<SettingsRepository>(),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          // Setup › Appearance (SEG-229): the stage's track view, the overdub
          // colour and motion, read by the theme below and by the stage.
          BlocProvider(
            create: (context) {
              final cubit = AppearanceCubit(
                settings: context.read<SettingsRepository>(),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          // App-wide, not the face's: the facts are about the BOX, and the
          // About tab must not be the only thing that can ask. Loads on
          // create; the Storage face re-reads on open, because a USB stick may
          // have arrived since.
          //
          // Eager, and that is what makes those two separate reads. Both faces
          // that read this cubit also call `load()` from their own `initState`,
          // so created LAZILY it would be constructed by that very read — the
          // create-load and the face's re-read firing in the same instant, two
          // concurrent disk walks answering one question instead of a boot
          // read the face later refreshes.
          BlocProvider(
            lazy: false,
            create: (context) {
              final facts = context.read<ConsoleFactsRepository>();
              final settings = context.read<SettingsRepository>();
              final companion = widget.companionRepository;
              final cubit = ConsoleFactsCubit(
                facts: facts,
                settings: settings,
                onNamed: companion == null
                    ? null
                    : () async =>
                          companion.consoleName = await companionConsoleName(
                            facts: facts,
                            settings: settings,
                          ),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          BlocProvider(
            create: (context) {
              final cubit = WaveformWindowCubit(
                settings: context.read<SettingsRepository>(),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          BlocProvider(
            create: (context) {
              final cubit = ReadoutViewsCubit(
                settings: context.read<SettingsRepository>(),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          BlocProvider(
            // Not lazy: only the Displays page reads this cubit, but the saved
            // rate paces the meters and playheads from startup.
            lazy: false,
            create: (context) {
              final cubit = RefreshRateCubit(
                repository: context.read<LooperRepository>(),
                settings: context.read<SettingsRepository>(),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          BlocProvider<StorageCubit>.value(value: _runtime.storage),
          // The looper's PowerHost answers the rear power button's and the
          // pedals' presses through this cubit.
          BlocProvider(
            create: (context) => PowerInputsCubit(
              pedal: context.read<PedalRepository>(),
              console: context.read<ConsoleServicesRepository>(),
            ),
          ),
          BlocProvider<RecordTimingCubit>.value(value: _timingView),
          BlocProvider<FadeDurationsCubit>.value(value: _fadeView),
          BlocProvider<TempoCubit>.value(value: _tempoView),
          BlocProvider<PlaybackOptionsCubit>.value(value: _playbackView),
          BlocProvider<TrackTransportCubit>.value(value: _transportView),
          BlocProvider(
            // Not lazy: the monitor graph page is the only widget that reads
            // this cubit, but the saved per-input monitors must be applied to
            // the engine at startup — otherwise monitoring stays off until the
            // user opens "configure input monitoring".
            lazy: false,
            create: (context) {
              final cubit = MonitorCubit(
                repository: context.read<LooperRepository>(),
                settings: context.read<SettingsRepository>(),
                mixSettings: context.read<MixSettingsCoordinator>(),
                fxPersistence: context.read<FxChainPersistence>(),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          BlocProvider.value(value: _recordView),
          // Provided at the shell (not just the setup screen) so the device
          // picker, the persisted selection, and the connect/disconnect banner
          // stay live during normal looping, not only during first-run setup.
          // Eager (not lazy): it follows the boot's audio warm-up to its end,
          // so a player's config the device refused is told (#1533).
          BlocProvider(
            lazy: false,
            create: (context) => AudioSetupCubit(
              log: AppLog.sink,
              repository: context.read<LooperRepository>(),
              settings: context.read<SettingsRepository>(),
              savedConfig: widget.savedAudioConfig,
              guards: widget.guards,
              backing: widget.backingRepository,
              cardSharesTouchController: widget.cardSharesTouchController,
            ),
          ),
          // Eager (not lazy): the MIDI-setup cubit performs the launch
          // auto-reconnect of the saved foot controller, so it must be created
          // on startup, not only when the settings page first reads it. It
          // holds no audio dependency — switching/losing MIDI never restarts
          // the engine.
          BlocProvider(
            lazy: false,
            create: (context) => MidiSetupCubit(
              repository: context.read<MidiDeviceRepository>(),
            ),
          ),
          // The MIDI clock, sent and followed from launch.
          BlocProvider(
            lazy: false,
            create: (context) {
              final cubit = MidiSyncCubit(
                settings: context.read<SettingsRepository>(),
                looper: context.read<LooperRepository>(),
                devices: context.read<MidiDeviceRepository>(),
                instruments: widget.instrumentRepository,
                log: AppLog.sink,
              );
              unawaited(_loadMidiSync(cubit));
              return cubit;
            },
          ),
          BlocProvider<PowerCubit>.value(value: _runtime.power),
          BlocProvider<ControlCubit>.value(value: _runtime.control),
          // Eager (not lazy): the pedal LINK feature owns the repository's
          // lifecycle and mirrors the board's status. It shares the
          // PedalRepository with ControlCubit (status here, events/frames
          // there) — the cubits know nothing of each other.
          BlocProvider(
            lazy: false,
            create: (context) =>
                PedalCubit(pedal: context.read<PedalRepository>()),
          ),
          BlocProvider(
            create: (context) =>
                EncoderCubit(pedal: context.read<PedalRepository>()),
          ),
          // The console LEDs' brightness (#1564), Manual or following the
          // light sensor. Eager: it sends the board its level from launch.
          BlocProvider(
            lazy: false,
            create: (context) {
              final cubit = ConsoleLedsCubit(
                settings: context.read<SettingsRepository>(),
                pedal: context.read<PedalRepository>(),
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          // Eager (not lazy): the recovery cubit must be watching at boot for a
          // pinned interface that was unplugged when auto-start ran, so it can
          // start audio the moment it reappears. Inert when there is nothing to
          // recover (engine already running / no pinned device).
          BlocProvider(
            lazy: false,
            create: (context) {
              final cubit = AudioRecoveryCubit(
                looper: context.read<LooperRepository>(),
                recoveryConfig: widget.audioRecoveryConfig,
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          // Eager (not lazy): every start the console makes on its own is an
          // audio warm-up, and this opens the player's config once the
          // console has settled (#1533). It watches from the first frame on.
          BlocProvider(
            lazy: false,
            create: (context) {
              final cubit = AudioWarmUpCubit(
                log: AppLog.sink,
                looper: context.read<LooperRepository>(),
                guards: widget.guards,
                ready: () =>
                    WidgetsBinding.instance.waitUntilFirstFrameRasterized,
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          // Eager (not lazy): the boot-time silent salvage (D-SALVAGE, #679)
          // must start the moment the app composes, not whenever a widget
          // first reads this cubit — a crashed capture recovers in the
          // background whether or not the tracks view ever mounts.
          // The recorder's Save to (#1177): read by the recorder at each arm.
          BlocProvider(
            create: (_) => RecordingDestinationCubit(
              repository: _storage,
              looper: widget.repository,
            ),
          ),
          BlocProvider(
            lazy: false,
            create: (context) {
              final cubit = PerformanceRecorderCubit(
                performance: context.read<PerformanceRepository>(),
                // The rig and names a take's arm records (#375, #1799).
                currentChains: _runtime.currentChains,
                currentNames: _runtime.currentNames,
                // The runtime's lock, which also holds during an audio
                // warm-up (#1533).
                takeLocked: () => _runtime.takeLocked,
                storage: _storage,
                destination: () =>
                    context.read<RecordingDestinationCubit>().state.destination,
              );
              unawaited(cubit.load());
              return cubit;
            },
          ),
          BlocProvider(
            create: (context) => ReadoutDisplayCubit(
              log: AppLog.sink,
              repository: context.read<LooperRepository>(),
              readout: context.read<ReadoutRepository>(),
              // Below [MaterialApp] nothing is localized yet; the shell
              // pushes the context again once it is.
              displayContext: _readoutDisplayContext(context, _platformL10n()),
            ),
          ),
          BlocProvider(
            create: (context) => BluetoothRetiredCubit(
              log: AppLog.sink,
              settings: context.read<SettingsRepository>(),
              facts: context.read<ConsoleFactsRepository>(),
            ),
          ),
          BlocProvider(
            create: (context) =>
                LowPowerCubit(facts: context.read<ConsoleFactsRepository>()),
          ),
        ],
        child: const _AppView(),
      ),
    );
  }
}

/// Builds the themed [MaterialApp], wires the macOS system menu, and opens /
/// closes the secondary waveform window for tracks mode.
class _AppView extends StatefulWidget {
  const new();

  @override
  State<_AppView> createState() => _AppViewState();
}

class _AppViewState extends State<_AppView> {
  bool _restoreNoticeScheduled = false;

  /// "Not now" on the power-cycle message holds until the next boot.
  bool _powerCycleDismissed = false;

  /// Dismissing the low-power message holds until the supply recovers.
  bool _lowPowerDismissed = false;

  /// A build landed staged and the player has not been told yet.
  bool _updateReadyWaiting = false;

  /// Whether a USB update's failure still has to be said.
  bool _usbUpdateFailedWaiting = false;

  /// What the charger offered, in watts, in the last contract judged: not one
  /// whose message low power or the Power screen held back, or low power cut
  /// short, so that is said later.
  double? _chargerWatts;

  /// An audio interface takes its own MIDI ports with it, and the two
  /// hotplug paths report it seconds apart. Within this window of each
  /// other, a MIDI loss or return is the interface's, said once (#860).
  static const Duration _sameCauseWindow = Duration(seconds: 5);

  /// Running since the audio interface last went or came back. On the zone's
  /// clock, which tests fake; a clock step inside the window misjudges one
  /// message at worst.
  final Stopwatch _audioChanged = clock.stopwatch();
  DeviceConnectivity _audioConnectivity = DeviceConnectivity.none;

  /// Running since a MIDI loss or return was last said, and whose it was.
  final Stopwatch _midiSaid = clock.stopwatch();
  MidiConnection? _midiSaidFor;

  /// The MIDI device whose loss was folded into the interface's message, so
  /// that device's return is folded into the interface's too, however late.
  String? _foldedMidiId;

  /// The devices the MIDI loss warning on screen is for.
  final _midiLostIds = <String>{};

  static bool _within(Stopwatch since) =>
      since.isRunning && since.elapsed <= _sameCauseWindow;

  NoticesCubit get _notices => context.read<NoticesCubit>();

  /// Resolves localized strings from inside [MaterialApp] when this state
  /// sits above it in the tree.
  AppLocalizations get _l10n {
    final localizedContext = segnoNavigatorKey.currentContext;
    if (localizedContext != null) {
      return localizedContext.l10n;
    }
    return _platformL10n();
  }

  /// The tuner's readings while the foot mode is Tuner, which the readout
  /// shows (SEG-237). The tuner cubit is lazy, so it is read only then.
  StreamSubscription<TunerState>? _tunerReadings;
  ReadoutTuner? _readoutTuner;

  void _followTuner(ControlState control) {
    final on = control.mode == InteractionMode.tuner;
    if (on == (_tunerReadings != null)) return;
    if (!on) {
      unawaited(_tunerReadings?.cancel());
      _tunerReadings = null;
      _readoutTuner = null;
      return;
    }
    final tuner = context.read<TunerCubit>();
    _readoutTuner = readoutTunerOf(tuner.state);
    _tunerReadings = tuner.stream.listen((state) {
      final next = readoutTunerOf(state);
      if (next == _readoutTuner) return;
      _readoutTuner = next;
      _updateDisplayContext();
    });
  }

  @override
  void dispose() {
    segnoRouteStack.removeListener(_sayWaiting);
    unawaited(_tunerReadings?.cancel());
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    segnoRouteStack.addListener(_sayWaiting);
    _devicesSeen = context.read<AudioSetupCubit>().state.devices;
    unawaited(_judgePedalsOnceRead());
    _reconcileRestoreNotices();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_bootstrapWindow());
      context.read<BluetoothRetiredCubit>().load();
    });
  }

  /// Tells an install that had paired Bluetooth devices, once, that they will
  /// not reconnect: Bluetooth is retired and the image no longer runs BlueZ.
  /// The pairings themselves stay on the data volume, so a fallback to the
  /// previous system still has them.
  Future<void> _noticeRetiredBluetooth(int count) async {
    if (!mounted) return;
    final retired = context.read<BluetoothRetiredCubit>();
    _notices.show(
      Notice(
        id: AppNoticeId.bluetoothRetired,
        explains: true,
        icon: NoticeIcon.bluetoothOff,
        title: (l10n) => l10n.bluetoothRetiredTitle,
        body: (l10n) => l10n.bluetoothRetiredNotice(count),
      ),
    );
    // Recorded once it is on screen, not when it is queued: a console
    // switched off while it waits says it at the next start.
    bool said(NoticesState state) =>
        state.message?.notice.id == AppNoticeId.bluetoothRetired;
    if (!said(_notices.state) &&
        !said(
          await _notices.stream.firstWhere(
            said,
            orElse: () => const NoticesState(),
          ),
        )) {
      return;
    }
    retired.markShown();
  }

  void _reconcileRestoreNotices() {
    if (_restoreNoticeScheduled) return;
    _restoreNoticeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreNoticeScheduled = false;
      if (!mounted) return;
      final monitor = context.read<MonitorCubit>();
      if (monitor.isClosed) return;
      final session = context.read<SessionCubit>();
      bool needsSessionRecovery() =>
          !session.isClosed && session.state.bootRecoveryRequired;
      if (!needsSessionRecovery()) {
        _notices.clear(AppNoticeId.sessionBootRecovery);
      } else if (session.state.status == SessionStatus.failure) {
        // The loaded session is stopped until its settings are confirmed:
        // critical, with Retry.
        _notices.raise(
          Notice(
            id: AppNoticeId.sessionBootRecovery,
            tone: NoticeTone.critical,
            title: (l10n) => l10n.sessionBootRecoveryTitle,
            body: (l10n) => l10n.sessionBootRecoveryBody,
            action: retryNoticeAction(
              _notices,
              AppNoticeId.sessionBootRecovery,
              () async {
                await session.retryLoadedSession();
                return !session.isClosed && !session.state.bootRecoveryRequired;
              },
            ),
          ),
        );
      }
      bool needsMonitorRecovery() =>
          !monitor.isClosed &&
          monitor.state.restoreFailed &&
          !monitor.state.sessionTransitionActive &&
          !session.state.bootRecoveryRequired;
      if (!needsMonitorRecovery()) {
        _notices.clear(AppNoticeId.monitorRestore);
        return;
      }
      _notices.raise(
        Notice(
          id: AppNoticeId.monitorRestore,
          tone: NoticeTone.warning,
          title: (l10n) => l10n.monitorRestoreFailedTitle,
          action: retryNoticeAction(
            _notices,
            AppNoticeId.monitorRestore,
            () async {
              await monitor.load();
              return !monitor.isClosed && !monitor.state.restoreFailed;
            },
          ),
        ),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _updateDisplayContext() =>
      context.read<ReadoutDisplayCubit>().updateContext(
        _readoutDisplayContext(context, _l10n, tuner: _readoutTuner),
      );

  Future<void> _bootstrapWindow() async {
    await context.read<WaveformWindowCubit>().load();
    if (!mounted) return;
    context.read<ReadoutDisplayCubit>().start(
      enabled: context.read<WaveformWindowCubit>().state.enabled,
    );
  }

  void _syncWindow() => context.read<ReadoutDisplayCubit>().setEnabled(
    enabled: context.read<WaveformWindowCubit>().state.enabled,
  );

  /// The devices the audio setup listed last, so a new listing can say
  /// what appeared. Seeded in [initState] with the first listing.
  late List<AudioDevice> _devicesSeen;

  /// The interface "plugged in" offers, while its message may be up.
  PluggedInterface? _plugged;

  /// Another audio interface plugged in (`Audio / another interface plugged
  /// in`, SEG-230): its name and "Use it", which drafts it on the Device
  /// page, where Apply takes it through the guarded apply. The message goes
  /// if that interface is unplugged before it does.
  void _showPlugged(AudioSetupCubit audio, List<AudioDevice> devices) {
    final plugged = pluggedInterface(
      _devicesSeen,
      devices,
      playbackDeviceId: audio.state.playbackDeviceId,
    );
    _devicesSeen = devices;
    final offered = _plugged;
    if (offered != null &&
        !devices.any((device) => device.id == offered.playbackDeviceId)) {
      _plugged = null;
      _notices.clear(AppNoticeId.audioPlugged);
    }
    if (plugged == null) return;
    _plugged = plugged;
    _notices.show(
      Notice(
        id: AppNoticeId.audioPlugged,
        icon: NoticeIcon.plugZap,
        title: (l10n) => l10n.audioPluggedTitle(plugged.name),
        action: NoticeAction(
          id: AppNoticeId.audioPluggedUse,
          label: (l10n) => l10n.audioPluggedUse,
          onPressed: () {
            audio.editDevice(
              playbackDeviceId: plugged.playbackDeviceId,
              captureDeviceId: pluggedCaptureId(plugged, audio.state),
            );
            unawaited(openDeviceSettings());
          },
        ),
      ),
    );
  }

  /// The pedals' last state judged, so a new one can say what was plugged
  /// in.
  PedalState _pedalSeen = const PedalState();

  /// Whether the stored pedal setup has been read. Before that every pedal
  /// would look new.
  bool _pedalSetupRead = false;

  /// Judges the pedals on the CTRL jacks as they are once the stored setup
  /// has been read. If the read fails, none is announced: which are new is
  /// not known.
  Future<void> _judgePedalsOnceRead() async {
    final control = context.read<ControlCubit>();
    try {
      await control.load();
    } on Object {
      // The app's start reports it.
      return;
    }
    if (!mounted) return;
    _pedalSetupRead = true;
    _showPluggedPedal(control.state, context.read<PedalCubit>().state);
  }

  /// The jack the new pedal message is about, while it may be up.
  PedalCtrlJack? _pluggedJack;

  /// A pedal nothing was set up for is on a CTRL jack (`EXTERNAL / Plugged`,
  /// SEG-238): its jack and "Set up", which opens External pedals there and
  /// starts teaching it. The message goes if the pedal is unplugged, and is
  /// not said over External pedals, which shows the jack already.
  void _showPluggedPedal(ControlState control, PedalState state) {
    if (!_pedalSetupRead) return;
    final jack = pluggedPedal(_pedalSeen, state, control.pedalSetup.external);
    _pedalSeen = state;
    if (_pluggedJack case final said? when pluggedKind(state, said) == null) {
      _pluggedJack = null;
      _notices.clear(AppNoticeId.pedalPlugged);
    }
    // A stored setup that could not be decoded says nothing about the pedal.
    if (jack == null ||
        control.pedalSetupUnavailable ||
        isSegnoExternalPedalsOpen) {
      return;
    }
    _pluggedJack = jack;
    _notices.show(
      Notice(
        id: AppNoticeId.pedalPlugged,
        icon: NoticeIcon.pedal,
        title: (l10n) => l10n.pedalPluggedTitle(externalJackName(l10n, jack)),
        action: NoticeAction(
          id: AppNoticeId.pedalPluggedSetUp,
          label: (l10n) => l10n.pedalPluggedSetUp,
          filled: true,
          onPressed: () {
            _notices.clear(AppNoticeId.pedalPlugged);
            unawaited(openExternalPedals(jack: jack, teach: true));
          },
        ),
      ),
    );
  }

  /// The pinned audio interface came back: a confirmation.
  ///
  /// The loss itself is a must-act message (`StandingNotices`). A return
  /// that dropped some tracks (#1140: a Clear/Undo/Redo/cancel on them was
  /// still unapplied at the loss) is the same event with one fact added, so
  /// it is one warning naming those tracks; the rig plays on. A return that
  /// cleared every loop stands as must-act, never here (#860: one notice per
  /// cause).
  void _showDeviceRestored(AudioSetupState state) {
    if (state.deviceConnectivity != _audioConnectivity) {
      _audioConnectivity = state.deviceConnectivity;
      if (state.deviceConnectivity != DeviceConnectivity.none) {
        _audioChanged
          ..reset()
          ..start();
        // A MIDI message just said was this interface's own ports: the
        // interface's message takes its place rather than following it.
        final said = _midiSaidFor;
        if (said != null &&
            _within(_midiSaid) &&
            midiIsInterfacesOwn(said, state, audioJustChanged: true)) {
          if (said.connectivity == MidiConnectivity.lost) {
            _foldedMidiId = said.connectivityDeviceId;
            _midiLostIds.clear();
          }
          // Folded once: a second change of the interface finds it gone.
          _midiSaidFor = null;
          _notices
            ..clear(AppNoticeId.midiLost)
            ..clear(AppNoticeId.midiRestored);
        }
      }
    }
    final device = state.connectivityDeviceName;
    String name(AppLocalizations l10n) =>
        device.isEmpty ? l10n.audioDeviceFallbackName : device;
    switch (state.deviceConnectivity) {
      case DeviceConnectivity.restored:
        _notices.show(
          Notice(
            id: AppNoticeId.deviceRestored,
            tone: NoticeTone.success,
            title: (l10n) => l10n.deviceReconnectedSnackbar(name(l10n)),
          ),
        );
      case DeviceConnectivity.restoredPartial:
        final dropped = state.engineStatus.reopen?.droppedChannels ?? const [];
        _notices.show(
          Notice(
            id: AppNoticeId.deviceRestoredPartial,
            tone: NoticeTone.warning,
            title: (l10n) => l10n.deviceReconnectedSnackbar(name(l10n)),
            body: (l10n) => l10n.deviceRestoredPartialToastBody(
              dropped.length,
              dropped.map((channel) => '${channel + 1}').join(', '),
            ),
          ),
        );
      case DeviceConnectivity.none:
      case DeviceConnectivity.lost:
      case DeviceConnectivity.waiting:
      case DeviceConnectivity.restoredCleared:
        return;
    }
  }

  /// The MIDI controller's connectivity, as passing messages: losing it
  /// leaves the loops playing and only the mappings idle, so it is a
  /// warning that goes by itself (#453); its return is a confirmation that
  /// takes the warning's place.
  ///
  /// The audio interface's own MIDI ports go and come back with it: their
  /// loss or return is not said beside the interface's (#860), whether it is
  /// the same device by name or arrives within [_sameCauseWindow] of it.
  ///
  /// Only a device in use is said: the one the MIDI page shows, or one a
  /// mapping names. Another device coming and going changes nothing.
  void _showMidiConnectivity(MidiSetupState state) {
    final connection = state.connection;
    final device = connection.connectivityDeviceId;
    // A device that comes back takes its own loss warning down, even when it
    // is no longer in use.
    if (connection.connectivity == MidiConnectivity.restored) {
      _clearMidiLost(device);
    }
    if (connection.connectivity != MidiConnectivity.none &&
        device != connection.selectedId &&
        !context.read<ControlCubit>().state.midiMappings.mappings.any(
          (mapping) => mapping.source.device == device,
        )) {
      return;
    }
    switch (connection.connectivity) {
      case MidiConnectivity.lost when _interfacesOwn(connection):
        _foldedMidiId = connection.connectivityDeviceId;
        return;
      case MidiConnectivity.restored
          when _foldedMidiId == device || _interfacesOwn(connection):
        _foldedMidiId = null;
        _clearMidiLost(device);
        return;
      case MidiConnectivity.lost:
        _foldedMidiId = null;
        _midiLostIds.add(device);
        _midiSaid
          ..reset()
          ..start();
        _midiSaidFor = connection;
        _notices.show(
          Notice(
            id: AppNoticeId.midiLost,
            tone: NoticeTone.warning,
            title: (l10n) => l10n.midiLostToastTitle,
            body: (l10n) => l10n.midiLostToastBody,
          ),
        );
      case MidiConnectivity.restored:
        final name = connection.connectivityDeviceName.isEmpty
            ? connection.connectivityDeviceId
            : connection.connectivityDeviceName;
        _midiSaid
          ..reset()
          ..start();
        _midiSaidFor = connection;
        _clearMidiLost(device);
        _notices.show(
          Notice(
            id: AppNoticeId.midiRestored,
            tone: NoticeTone.success,
            title: (l10n) => l10n.midiReconnectedSnackbar(name),
          ),
        );
      case MidiConnectivity.none:
        _foldedMidiId = null;
        _midiLostIds.clear();
        _notices.clear(AppNoticeId.midiLost);
    }
  }

  /// What the MIDI clock and its settings have to say (#1228).
  void _showMidiSync(MidiSyncNotice? notice) {
    if (notice == null) return;
    final bpm = notice.bpm ?? 0;
    _notices.show(switch (notice.kind) {
      MidiSyncNoticeKind.saveFailed => Notice(
        id: AppNoticeId.midiSyncSettings,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.midiSyncSaveFailedTitle,
        body: (l10n) => l10n.midiSyncSaveFailedBody,
      ),
      MidiSyncNoticeKind.settingsUnreadable => Notice(
        id: AppNoticeId.midiSyncSettings,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.midiSyncUnreadableTitle,
        body: (l10n) => l10n.midiSyncUnreadableBody,
      ),
      MidiSyncNoticeKind.sourceLocked => Notice(
        id: AppNoticeId.midiSyncSource,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.midiSyncSourceKeptTitle,
        body: (l10n) => l10n.midiSyncSourceLockedBody,
      ),
      MidiSyncNoticeKind.sourceRefused => Notice(
        id: AppNoticeId.midiSyncSource,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.midiSyncSourceKeptTitle,
        body: (l10n) => l10n.midiSyncSourceRefusedBody,
      ),
      MidiSyncNoticeKind.sessionTempoSkipped => Notice(
        id: AppNoticeId.midiSyncSessionTempo,
        title: (l10n) => l10n.midiSyncSessionTempoTitle,
        body: (l10n) => l10n.midiSyncSessionTempoBody(tempoFigure(bpm)),
      ),
      MidiSyncNoticeKind.clockLost => Notice(
        id: AppNoticeId.midiClockLost,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.midiClockLostTitle,
        body: (l10n) => switch (notice.loss) {
          ClockLossEffect.takeEnded => l10n.midiClockLostEnded,
          ClockLossEffect.startCancelled => l10n.midiClockLostCancelled,
          ClockLossEffect.playCancelled => l10n.midiClockLostNotPlayed,
          ClockLossEffect.loopsStopped => l10n.midiClockLostStopped,
          ClockLossEffect.loopsPlay || null => l10n.midiClockLostPlaying,
        },
      ),
      MidiSyncNoticeKind.trackDetached => Notice(
        id: AppNoticeId.midiClockDetached,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.midiClockDetachedTitle,
        body: (l10n) => l10n.midiClockDetachedBody,
      ),
    });
  }

  /// Takes the loss warning down once every device it was for is back;
  /// another device's return leaves it up.
  void _clearMidiLost(String device) {
    if (!_midiLostIds.remove(device) || _midiLostIds.isNotEmpty) return;
    _notices.clear(AppNoticeId.midiLost);
  }

  bool _interfacesOwn(MidiConnection connection) => midiIsInterfacesOwn(
    connection,
    context.read<AudioSetupCubit>().state,
    audioJustChanged: _within(_audioChanged),
  );

  /// The USB-C contract predates the console profile, so the console runs on
  /// less than the charger offers until it is unplugged and plugged back in
  /// (#1352). A must-act message in the band in the warning tone; the player
  /// powers off with the console's own button (the owner's power decision,
  /// SEG-230). "Not now" puts it off until the next boot, and it clears
  /// itself once the new contract is in.
  void _showPowerCycle(PedalPowerSupply? supply) {
    if (supply == null || !supply.needsPowerCycle || _powerCycleDismissed) {
      _notices.clear(AppNoticeId.powerCycle);
      return;
    }
    _notices.raise(
      Notice(
        id: AppNoticeId.powerCycle,
        tone: NoticeTone.warning,
        icon: NoticeIcon.plugZap,
        title: (l10n) => l10n.powerCycleBannerTitle,
        action: NoticeAction(
          id: AppNoticeId.powerCycleDismiss,
          label: (l10n) => l10n.powerCycleBannerDismiss,
          onPressed: () {
            _powerCycleDismissed = true;
            _notices.clear(AppNoticeId.powerCycle);
            _showLowPower();
          },
        ),
      ),
    );
  }

  /// The Pi measures too little voltage, which has made the recordings' disk
  /// reset (SEG-102). It blocks nothing, and clears itself once the supply
  /// recovers.
  ///
  /// One message for one cause: while the power-cycle message stands, that
  /// names the exact fix and this waits behind it; the weak charger's passing
  /// message gives way to this one, which is measured, not judged by watts,
  /// and is said once the voltage recovers if the charger is still weak.
  void _showLowPower() {
    final low = context.read<LowPowerCubit>().state;
    if (!low) _lowPowerDismissed = false;
    if (low && _notices.state.message?.notice.id == AppNoticeId.weakCharger) {
      _chargerWatts = null;
      _notices.clear(AppNoticeId.weakCharger);
    }
    final supply = context.read<PedalCubit>().state.powerSupply;
    final cycleSaysIt =
        (supply?.needsPowerCycle ?? false) && !_powerCycleDismissed;
    if (!low || _lowPowerDismissed || cycleSaysIt) {
      _notices.clear(AppNoticeId.lowPower);
      return;
    }
    _notices.raise(
      lowPowerNotice(
        onDismiss: () {
          _lowPowerDismissed = true;
          _notices.clear(AppNoticeId.lowPower);
        },
      ),
    );
  }

  /// The charger itself offers too little for the console at full load.
  /// Said at boot, and again each time the offer drops while the console
  /// runs: a charger shared with other devices lowers it when they take more
  /// (SEG-38). A weak supply that holds steady is said once, also when the
  /// board's link or the contract goes and comes back. Never in the way: the
  /// console runs, and may only brown out at full brightness.
  void _showWeakCharger(PedalPowerSupply? supply) {
    if (supply == null || !supply.contracted) return;
    final before = _chargerWatts;
    final dropped = before == null || supply.offeredWatts < before;
    final due = chargerIsWeak(supply) && dropped;
    // Not said now, so not recorded: it is judged again once the voltage
    // recovers and once the Power screen, which drops passing messages, goes.
    if (due && (context.read<LowPowerCubit>().state || _notices.state.held)) {
      return;
    }
    _chargerWatts = supply.offeredWatts;
    if (!due) return;
    final offered = wattsText(supply.offeredWatts);
    _notices.show(
      Notice(
        id: AppNoticeId.weakCharger,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.weakChargerToast(offered),
        body: (l10n) => l10n.weakChargerBody,
      ),
    );
  }

  /// A newer build is available: said for a while at startup with Update…,
  /// which opens the Updates page, and Not now, which puts this version off
  /// until a newer one. The page keeps the offer; nothing here needs a
  /// touch. Not said while Updates is already open, nor once the build is
  /// staged: [_sayUpdateReady] says that.
  void _showUpdate(BuildContext context, UpdateState state) {
    final manifest = state.available;
    if (!state.shouldNotify ||
        manifest == null ||
        state.phase == UpdatePhase.staged ||
        isSegnoUpdatesSettingsOpen) {
      _notices.clear(AppNoticeId.update);
      return;
    }
    final version = '${manifest.version}';
    final updates = context.read<UpdateCubit>();
    // Not a one-time explanation: it is said at each start until it is
    // installed or put off, so it never waits in their queue.
    _notices.show(
      Notice(
        id: AppNoticeId.update,
        icon: NoticeIcon.download,
        title: (l10n) => l10n.updateBannerTitle(version),
        action: NoticeAction(
          id: AppNoticeId.updateAction,
          label: (l10n) => l10n.updateBannerUpdateAction,
          onPressed: () {
            _notices.clear(AppNoticeId.update);
            unawaited(openUpdateSettings());
          },
        ),
        secondary: NoticeAction(
          id: AppNoticeId.updateNotNow,
          label: (l10n) => l10n.updateBannerNotNow,
          onPressed: () => unawaited(updates.dismiss(manifest.version)),
        ),
      ),
    );
  }

  /// A build is staged and waits for Install and restart: said to a player
  /// who left Updates, with Open Updates, which lands on that button. It is
  /// said once, so it waits while something covers the message bar, and
  /// opening Updates settles it. Dismiss puts this version off, as Not now
  /// does.
  void _sayUpdateReady() {
    if (isSegnoUpdatesSettingsOpen) {
      _updateReadyWaiting = false;
      _notices.clear(AppNoticeId.updateReady);
    }
    if (!_updateReadyWaiting) return;
    final updates = context.read<UpdateCubit>();
    final manifest = updates.state.available;
    if (manifest == null || stagedUpdateVersion(updates.state) == null) {
      _updateReadyWaiting = false;
      return;
    }
    if (segnoRouteStack.coversMessageBar) return;
    // Behind another explanation it would come up later, whatever covers the
    // bar by then.
    if (_notices.state.message?.notice.explains ?? false) return;
    _updateReadyWaiting = false;
    _notices.show(
      Notice(
        id: AppNoticeId.updateReady,
        // Said once, so another message or the Power screen only delays it.
        explains: true,
        icon: NoticeIcon.download,
        title: (l10n) => l10n.updateReadyTitle('${manifest.version}'),
        action: NoticeAction(
          id: AppNoticeId.updateReadyOpen,
          label: (l10n) => l10n.updateReadyOpen,
          onPressed: () {
            _notices.clear(AppNoticeId.updateReady);
            unawaited(openUpdateSettings());
          },
        ),
        secondary: NoticeAction(
          id: AppNoticeId.updateReadyDismiss,
          label: (l10n) => l10n.updatesPageDismiss,
          onPressed: () {
            _notices.clear(AppNoticeId.updateReady);
            unawaited(updates.dismiss(manifest.version));
          },
        ),
      ),
    );
  }

  /// Says what waited for the message bar.
  void _sayWaiting() {
    _sayUsbUpdateFailed();
    _sayUpdateReady();
  }

  /// A USB update failed after the player left it: said once, with Install
  /// from USB, which has the reason. It waits as [_sayUpdateReady] does, and
  /// opening Updates or Install from USB, which both show it, settles it.
  void _sayUsbUpdateFailed() {
    if (isSegnoUpdatesSettingsOpen || isSegnoUsbUpdateOpen) {
      _usbUpdateFailedWaiting = false;
      _notices.clear(AppNoticeId.usbUpdateFailed);
    }
    if (!_usbUpdateFailedWaiting) return;
    if (segnoRouteStack.coversMessageBar) return;
    if (_notices.state.message?.notice.explains ?? false) return;
    _usbUpdateFailedWaiting = false;
    _notices.show(
      Notice(
        id: AppNoticeId.usbUpdateFailed,
        tone: NoticeTone.warning,
        explains: true,
        icon: NoticeIcon.usb,
        title: (l10n) => l10n.usbUpdateFailedTitle,
        action: NoticeAction(
          id: AppNoticeId.usbUpdateFailedOpen,
          label: (l10n) => l10n.setupInstallFromUsb,
          onPressed: () {
            _notices.clear(AppNoticeId.usbUpdateFailed);
            unawaited(openUsbUpdate());
          },
        ),
      ),
    );
  }

  /// The second screen's window failed to open. The Displays page holds the
  /// standing state with its Try again; this says it when it happens.
  void _showWaveformWindowFailed() {
    _notices.show(
      Notice(
        id: AppNoticeId.waveformFailed,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.waveformWindowFailedBanner,
      ),
    );
  }

  /// FX mode's Stop no longer switches every track's effects off, and MODE
  /// there now leaves FX (#1229, D13); said once, together, at the first FX
  /// entry after the update.
  void _showFxStopChanged() {
    _notices.show(
      Notice(
        id: AppNoticeId.fxStopChanged,
        explains: true,
        icon: NoticeIcon.info,
        title: (l10n) => l10n.footFxStopChanged,
        body: (l10n) => l10n.footFxModeChanged,
      ),
    );
  }

  /// The drive chosen in Save to went: the next take goes to Internal, and
  /// the player is told rather than finding out afterwards.
  void _showSaveToFellBack(String label) {
    _notices.show(
      Notice(
        id: AppNoticeId.saveToFellBack,
        tone: NoticeTone.warning,
        title: (l10n) =>
            l10n.saveToFellBack(label.isEmpty ? l10n.storageUsbUnnamed : label),
        body: (l10n) => l10n.saveToFellBackBody,
      ),
    );
  }

  /// The outputs' names the damaged signal warning last used.
  Map<int, String> _outputFaultNames = const {};

  /// Says that outputs met a damaged signal, by the names they have now.
  void _showOutputFault(OutputFaultNotice notice) {
    _outputFaultNames = context.read<OutputsCubit>().state.names;
    _notices.show(
      outputFaultNotice(
        notice.outputs,
        names: _outputFaultNames,
        channels: context.read<LooperRepository>().state.status.outputChannels,
      ),
    );
  }

  /// The console now always starts in Record; said once to an install whose
  /// retired boot default was Mute.
  void _showBootModeRetired() {
    _notices.show(
      Notice(
        id: AppNoticeId.bootModeRetired,
        explains: true,
        icon: NoticeIcon.info,
        title: (l10n) => l10n.bootModeRetiredNotice,
        body: (l10n) => l10n.bootModeRetiredBody,
      ),
    );
  }

  /// Labels come from [_l10n] (above [MaterialApp]), not a builder context —
  /// the menu bar must not live under [MaterialApp] or DevTools / theme
  /// rebuilds remount it and trip the single-delegate lock assertion.
  List<PlatformMenuItem> get _menus {
    final l10n = _l10n;
    return [
      PlatformMenu(
        label: l10n.appMenuLabel,
        menus: [
          PlatformMenuItem(
            label: l10n.settingsMenuItem,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.comma,
              meta: true,
            ),
            onSelected: openSegnoSettings,
          ),
          const PlatformProvidedMenuItem(
            type: PlatformProvidedMenuItemType.quit,
          ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final appearance = context.watch<AppearanceCubit>().state;
    // Setup › Appearance › Overdub colour › Red draws overdub as a take.
    ThemeData painted(ThemeData theme) =>
        appearance.overdubColour == OverdubColour.red
        ? AppTheme.overdubAsRecording(theme)
        : theme;
    final materialApp = MaterialApp(
      navigatorKey: segnoNavigatorKey,
      navigatorObservers: [segnoRouteStack],
      // Manual toggle forces high-contrast on every platform;
      // highContrastTheme also honors the OS flag (iOS).
      theme: painted(
        context.watch<HighContrastCubit>().state
            ? AppTheme.highContrast
            : AppTheme.neon,
      ),
      highContrastTheme: painted(AppTheme.highContrast),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: context.read<ApplianceHost>().isConsole
          ? const MotionFirst(child: SoundWarmUp(child: LooperPage()))
          : const LooperPage(),
      debugShowCheckedModeBanner: false,
      builder: (context, child) {
        // Desktop builds play instruments from the computer keyboard, on
        // every route (#1197 D9).
        final typed = EncoderNavigation(
          child: ComputerKeysHost(
            child: AppTextDefaults(
              // Setup › Appearance › Motion › Reduced: every animation
              // that honours the platform's reduce-motion flag stills.
              // Text size › Large grows the small text only.
              // Always one MediaQuery, so a change of Motion or Text size
              // keeps the Navigator's focus scope below it.
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  disableAnimations:
                      MediaQuery.disableAnimationsOf(context) ||
                      appearance.motion == StageMotion.reduced,
                  textScaler: switch (appearance.textSize) {
                    StageTextSize.normal => MediaQuery.textScalerOf(context),
                    StageTextSize.large => SmallTextScaler(
                      base: MediaQuery.textScalerOf(context),
                    ),
                  },
                ),
                child: child ?? const SizedBox.shrink(),
              ),
            ),
          ),
        );
        final console =
            BlocBuilder<DisplayBrightnessCubit, DisplayBrightnessState>(
              buildWhen: (previous, current) =>
                  previous.softwareOf(DisplayRole.main) !=
                  current.softwareOf(DisplayRole.main),
              builder: (context, brightness) {
                final stage = SoftwareBrightness(
                  brightness: brightness.softwareOf(DisplayRole.main),
                  child: IdleDimHost(
                    child: PerformanceAutoStopNotice(
                      child: WifiReconnectHoldHost(child: typed),
                    ),
                  ),
                );
                return BlocBuilder<PowerCubit, PowerState>(
                  buildWhen: (previous, current) => previous != current,
                  builder: (context, power) {
                    // Always the Stack: moving the app in and out of one
                    // would remount it, routes and all, as power-off begins.
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        // The console's startup screen, over the stage until it
                        // is ready; a desktop build starts straight on it.
                        if (context.read<ApplianceHost>().isConsole)
                          StartupCover(child: stage)
                        else
                          stage,
                        const OffscreenPassWarmup(),
                        PowerGoodbye(
                          state: power,
                          stagedUpdate: context.select<UpdateCubit, String?>(
                            (update) => stagedUpdateVersion(update.state),
                          ),
                          unplugToApply: context.select<PedalCubit, bool>(
                            (pedal) =>
                                pedal.state.powerSupply?.needsPowerCycle ??
                                false,
                          ),
                        ),
                      ],
                    );
                  },
                );
              },
            );
        // Outside everything the app draws, so overlays, sheets, the
        // keyboard and the power faces are all inside the visible area.
        return BlocSelector<VisibleAreaCubit, VisibleAreaState, VisibleArea>(
          selector: (state) => state.main,
          builder: (context, area) =>
              VisibleAreaFit(area: area, child: console),
        );
      },
    );

    // Above MaterialApp so WidgetsApp's inspector wrap / theme animation
    // cannot remount the macOS menu delegate (single-lock assertion).
    final rooted = defaultTargetPlatform == TargetPlatform.macOS
        ? PlatformMenuBar(
            key: const ValueKey<String>('segno_platform_menu'),
            menus: _menus,
            child: materialApp,
          )
        : materialApp;

    return MultiBlocListener(
      listeners: [
        BlocListener<SessionCubit, SessionState>(
          listener: (_, _) => _reconcileRestoreNotices(),
        ),
        // The Sessions face draws the session layer's catalogue, and a
        // cubit never reads a cubit: the app hands each change over (#1910).
        // The setlists follow it the same way, and the face shows the songs of
        // the set being played (SEG-309).
        BlocListener<SessionCubit, SessionState>(
          listener: (context, state) {
            final setlists = context.read<SetlistsCubit>();
            handSessionsToSetlists(setlists, state);
            context.read<ControlCubit>().setSessionCatalogue(
              footSessionCatalogueOf(state, setlists.state),
            );
          },
        ),
        BlocListener<SetlistsCubit, SetlistsState>(
          listener: (context, state) =>
              context.read<ControlCubit>().setSessionCatalogue(
                footSessionCatalogueOf(
                  context.read<SessionCubit>().state,
                  state,
                ),
              ),
        ),
        BlocListener<MonitorCubit, MonitorState>(
          listenWhen: (previous, current) =>
              previous.restoreFailed != current.restoreFailed,
          listener: (_, _) => _reconcileRestoreNotices(),
        ),
        BlocListener<ControlCubit, ControlState>(
          listener: (_, control) {
            _followTuner(control);
            _updateDisplayContext();
          },
        ),
        // The readout names tracks, inputs and instruments as the rig has them
        // now, and says what a pedal would switch. Its controller leaves out a
        // context that reads the same.
        BlocListener<LooperBloc, LooperState>(
          listener: (_, _) => _updateDisplayContext(),
        ),
        BlocListener<ReadoutViewsCubit, ReadoutViewSetup>(
          listener: (_, _) => _updateDisplayContext(),
        ),
        BlocListener<NoticesCubit, NoticesState>(
          listener: (_, _) => _updateDisplayContext(),
        ),
        // A Bank hold or an assigned Record performance starts and stops a
        // take as the recorder's own button does; a cubit never calls a
        // cubit, so the app hands each request over (SEG-147).
        BlocListener<ControlCubit, ControlState>(
          listenWhen: (previous, current) =>
              previous.performanceToggleRequest !=
              current.performanceToggleRequest,
          listener: (context, state) =>
              context.read<ControlCubit>().answerPerformanceToggle(
                state.performanceToggleRequest,
                context.read<PerformanceRecorderCubit>().toggleArm(),
              ),
        ),
        BlocListener<ControlCubit, ControlState>(
          listenWhen: (previous, current) =>
              previous.retiredBootMode == null &&
              current.retiredBootMode != null,
          listener: (_, _) => _showBootModeRetired(),
        ),
        BlocListener<ControlCubit, ControlState>(
          listenWhen: (previous, current) =>
              !previous.fxStopChangeNotice && current.fxStopChangeNotice,
          listener: (_, _) => _showFxStopChanged(),
        ),
        BlocListener<TracksCubit, TracksState>(
          listener: (_, _) => _updateDisplayContext(),
        ),
        // The pedals and the ring light overdub in the Appearance colour; a
        // cubit never reads a cubit, so the app hands the choice over.
        BlocListener<AppearanceCubit, AppearanceSettings>(
          listenWhen: (previous, current) =>
              previous.overdubColour != current.overdubColour,
          listener: (context, state) => context
              .read<ControlCubit>()
              .showOverdubInRed(red: state.overdubColour == OverdubColour.red),
        ),
        BlocListener<InputsCubit, InputsState>(
          listenWhen: (previous, current) => previous.names != current.names,
          listener: (_, _) => _updateDisplayContext(),
        ),
        BlocListener<LooperNoticesCubit, LooperNotice?>(
          listener: (_, notice) {
            if (notice is OutputFaultNotice) _showOutputFault(notice);
          },
        ),
        // Another device's outputs are not the ones that met the faults.
        BlocListener<OutputsCubit, OutputsState>(
          listenWhen: (previous, current) => previous.device != current.device,
          listener: (context, _) {
            context.read<LooperNoticesCubit>().endOutputFaultRuns();
            _notices.clear(AppNoticeId.outputFault);
          },
        ),
        BlocListener<OutputsCubit, OutputsState>(
          listenWhen: (previous, current) => previous.names != current.names,
          listener: (context, outputs) {
            _updateDisplayContext();
            // The names load after the device opens: a warning up by then
            // is said again with them. They are empty until they load.
            if (outputs.names.isEmpty ||
                mapEquals(outputs.names, _outputFaultNames)) {
              return;
            }
            final notice = context.read<LooperNoticesCubit>().state;
            if (notice is OutputFaultNotice &&
                _notices.state.message?.notice.id == AppNoticeId.outputFault) {
              _showOutputFault(notice);
            }
          },
        ),
        BlocListener<PowerCubit, PowerState>(
          listener: (_, _) => _updateDisplayContext(),
        ),
        BlocListener<IdleDimCubit, IdleDimState>(
          listenWhen: (previous, current) => previous.dimmed != current.dimmed,
          listener: (_, _) => _updateDisplayContext(),
        ),
        BlocListener<DisplayBrightnessCubit, DisplayBrightnessState>(
          listenWhen: (previous, current) =>
              previous.softwareOf(DisplayRole.track) !=
              current.softwareOf(DisplayRole.track),
          listener: (_, _) => _updateDisplayContext(),
        ),
        BlocListener<VisibleAreaCubit, VisibleAreaState>(
          listenWhen: (previous, current) =>
              previous.areaOf(DisplayRole.track) !=
              current.areaOf(DisplayRole.track),
          listener: (_, _) => _updateDisplayContext(),
        ),
        BlocListener<HighContrastCubit, bool>(
          listener: (_, _) => _updateDisplayContext(),
        ),
        BlocListener<WaveformWindowCubit, WaveformWindowState>(
          // Two changes re-sync, and deliberately not a third. The preference
          // flipping opens or closes the window; the failure being CLEARED is
          // the Display face's "Try again", which is why that button needs no
          // second control the shell would have to know about.
          //
          // The failure being RAISED must not, and that is not a nicety:
          // `_syncWindow` is what raises it, so re-entering on it would make
          // every failed open cost two attempts and two toasts.
          listenWhen: (previous, current) =>
              previous.enabled != current.enabled ||
              (previous.openFailed && !current.openFailed),
          listener: (_, _) => _syncWindow(),
        ),
        BlocListener<AudioSetupCubit, AudioSetupState>(
          // The readout's line also names the device.
          listenWhen: (previous, current) =>
              previous.deviceConnectivity != current.deviceConnectivity ||
              previous.connectivityDeviceName != current.connectivityDeviceName,
          listener: (_, state) {
            _updateDisplayContext();
            _showDeviceRestored(state);
          },
        ),
        BlocListener<AudioSetupCubit, AudioSetupState>(
          listenWhen: (previous, current) =>
              previous.devices != current.devices,
          listener: (context, state) =>
              _showPlugged(context.read<AudioSetupCubit>(), state.devices),
        ),
        BlocListener<PedalCubit, PedalState>(
          listenWhen: (previous, current) =>
              previous.ctrl != current.ctrl ||
              previous.status != current.status,
          listener: (context, state) =>
              _showPluggedPedal(context.read<ControlCubit>().state, state),
        ),
        BlocListener<MidiSetupCubit, MidiSetupState>(
          listenWhen: (previous, current) =>
              previous.connection.connectivity !=
                  current.connection.connectivity ||
              previous.connection.connectivityDeviceId !=
                  current.connection.connectivityDeviceId,
          listener: (_, state) => _showMidiConnectivity(state),
        ),
        BlocListener<MidiSyncCubit, MidiSyncState>(
          listenWhen: (previous, current) => previous.notice != current.notice,
          listener: (_, state) => _showMidiSync(state.notice),
        ),
        BlocListener<AudioRecoveryCubit, AudioRecoveryState>(
          listenWhen: (previous, current) => previous.status != current.status,
          // The stage's strip says it, not a toast (#1270 Part 5).
          listener: (context, state) =>
              context.read<AudioSetupCubit>().setWaitingForDevice(
                waiting: state.status == AudioRecoveryStatus.waitingForDevice,
              ),
        ),
        // The drive chosen in Save to went: the next take goes to Internal,
        // and the player is told rather than finding out afterwards.
        BlocListener<RecordingDestinationCubit, RecordingDestinationState>(
          listenWhen: (previous, current) =>
              current.fellBackFrom != null &&
              previous.fellBackFrom != current.fellBackFrom,
          listener: (_, state) => _showSaveToFellBack(state.fellBackFrom!),
        ),
        BlocListener<PedalCubit, PedalState>(
          listenWhen: (previous, current) =>
              previous.powerSupply != current.powerSupply,
          listener: (_, state) {
            _showPowerCycle(state.powerSupply);
            _showWeakCharger(state.powerSupply);
            _showLowPower();
          },
        ),
        BlocListener<LowPowerCubit, bool>(
          listener: (context, low) {
            _showLowPower();
            if (!low) {
              _showWeakCharger(context.read<PedalCubit>().state.powerSupply);
            }
          },
        ),
        BlocListener<ReadoutDisplayCubit, ReadoutDisplayState>(
          listenWhen: (previous, current) =>
              previous.openFailures != current.openFailures,
          listener: (context, _) {
            context.read<WaveformWindowCubit>().reportOpenFailed();
            _showWaveformWindowFailed();
          },
        ),
        // A touch on the Track display wakes an idle-dimmed console; the
        // readout takes no swipe while dimmed, so the waking touch turns
        // nothing.
        BlocListener<ReadoutDisplayCubit, ReadoutDisplayState>(
          listenWhen: (previous, current) =>
              previous.touches != current.touches,
          listener: (context, _) => context.read<IdleDimCubit>().activity(),
        ),
        BlocListener<BluetoothRetiredCubit, BluetoothRetiredState>(
          listenWhen: (previous, current) =>
              current.count != null && previous.count != current.count,
          listener: (context, state) =>
              unawaited(_noticeRetiredBluetooth(state.count!)),
        ),
        BlocListener<UpdateCubit, UpdateState>(
          listenWhen: (previous, current) =>
              previous.shouldNotify != current.shouldNotify ||
              previous.available?.version != current.available?.version,
          listener: _showUpdate,
        ),
        // The readout's Restarting face follows whether an update installs.
        BlocListener<UpdateCubit, UpdateState>(
          listenWhen: (previous, current) =>
              stagedUpdateVersion(previous) != stagedUpdateVersion(current),
          listener: (_, _) => _updateDisplayContext(),
        ),
        BlocListener<NoticesCubit, NoticesState>(
          listenWhen: (previous, current) =>
              previous.message != null && current.message == null,
          listener: (_, _) => _sayWaiting(),
        ),
        BlocListener<NoticesCubit, NoticesState>(
          listenWhen: (previous, current) => previous.held && !current.held,
          listener: (context, _) =>
              _showWeakCharger(context.read<PedalCubit>().state.powerSupply),
        ),
        // A build that lands staged is said. One an earlier run staged, which
        // the check finds, is said unless its version was put off.
        BlocListener<UpdateCubit, UpdateState>(
          listenWhen: (previous, current) =>
              stagedUpdateVersion(previous) != stagedUpdateVersion(current) &&
              (previous.phase != UpdatePhase.checking ||
                  current.shouldNotify ||
                  stagedUpdateVersion(current) == null),
          listener: (_, _) {
            _notices.clear(AppNoticeId.updateReady);
            _updateReadyWaiting = true;
            _sayUpdateReady();
          },
        ),
        BlocListener<UsbUpdateCubit, UsbUpdateState>(
          listenWhen: (previous, current) =>
              (previous.phase == UsbUpdatePhase.failed) !=
              (current.phase == UsbUpdatePhase.failed),
          listener: (_, state) {
            _notices.clear(AppNoticeId.usbUpdateFailed);
            _usbUpdateFailedWaiting = state.phase == UsbUpdatePhase.failed;
            _sayUsbUpdateFailed();
          },
        ),
      ],
      child: StandingNotices(child: UseInLoopNotices(child: rooted)),
    );
  }
}

/// The facts the Track display draws, read from the shell's cubits.
WaveformDisplayContext _readoutDisplayContext(
  BuildContext context,
  AppLocalizations l10n, {
  ReadoutTuner? tuner,
}) {
  final control = context.read<ControlCubit>().state;
  final looper = context.read<LooperBloc>().state;
  final power = context.read<PowerCubit>().state;
  final tracks = context.read<TracksCubit>().state;
  final name = tracks.nameOf(control.cursor);
  final inputNames = context.read<InputsCubit>().state.names;
  String inputName(int input) =>
      l10n.inputName(inputNames, input, sources: looper.liveSources);
  return WaveformDisplayContext(
    cursor: control.cursor,
    name: name,
    defaultName: name == storedDefaultTrackName(control.cursor),
    mode: control.mode.token,
    // The Sessions face pages its own list, so the readout shows its page.
    bank: control.mode == InteractionMode.sessions
        ? projectFootSessions(
            control.sessionCatalogue,
            control.footSessions,
          ).page
        : control.activeBank,
    goodbye: readoutGoodbyeOf(
      power,
      installsUpdate:
          stagedUpdateVersion(context.read<UpdateCubit>().state) != null,
    ),
    savingStep: power.step,
    savingProgress: power.progress,
    brightness: context.read<DisplayBrightnessCubit>().state.softwareOf(
      DisplayRole.track,
    ),
    dimmed: context.read<IdleDimCubit>().state.dimmed,
    visibleArea: context.read<VisibleAreaCubit>().state.areaOf(
      DisplayRole.track,
    ),
    highContrast: context.read<HighContrastCubit>().state,
    names: tracks.names,
    defaultNames: [
      for (var channel = 0; channel < tracks.names.length; channel++)
        tracks.names[channel] == storedDefaultTrackName(channel),
    ],
    views: readoutViewsOf(context.read<ReadoutViewsCubit>().state),
    tuner: tuner,
    pedals: readoutPedalsOf(
      l10n,
      fx: control.mode == InteractionMode.fx
          ? projectFootFx(
              control,
              context.read<LooperBloc>().state,
              chainAt: control.rig.chainEntriesAt,
            )
          : null,
      mode: control.mode,
      bank: control.activeBank,
      trackNames: tracks.names,
      selected: selectedTrackOf(looper, control.cursor),
      pedalSetup: control.pedalSetup,
      mixer: control.footMixer,
      mixerInput: (slot) =>
          switch (footMixerSlotChannel(looper, control.footMixer, slot)) {
            null => null,
            final channel => inputName(channel),
          },
      inputName: inputName,
    ),
    inputNames: inputNames,
    outputNames: context.read<OutputsCubit>().state.names,
  );
}

/// The strings for the platform's locales, resolved the way [MaterialApp]
/// resolves them, so a locale the app has no strings for falls back rather
/// than throwing.
AppLocalizations _platformL10n() => lookupAppLocalizations(
  basicLocaleListResolution(
    PlatformDispatcher.instance.locales,
    AppLocalizations.supportedLocales,
  ),
);
