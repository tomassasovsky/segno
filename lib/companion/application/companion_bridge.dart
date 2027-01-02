import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:ui' show Locale;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/companion/application/beat_area.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/edit_undo.dart';
import 'package:segno/companion/application/footswitches_area.dart';
import 'package:segno/companion/application/fx_area.dart';
import 'package:segno/companion/application/listen_area.dart';
import 'package:segno/companion/application/loop_area.dart';
import 'package:segno/companion/application/loop_mode_area.dart';
import 'package:segno/companion/application/mix_area.dart';
import 'package:segno/companion/application/names_area.dart';
import 'package:segno/companion/application/output_mix_area.dart';
import 'package:segno/companion/application/playing_area.dart';
import 'package:segno/companion/application/routing_area.dart';
import 'package:segno/companion/application/session_turns.dart';
import 'package:segno/companion/application/sessions_area.dart';
import 'package:segno/companion/application/takes_area.dart';
import 'package:segno/control/application/footswitch_edits.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/backing_settings.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/application/track_transport_settings.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/session/cubit/session_cubit.dart';
import 'package:segno/setlists/setlists.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

/// Shows the running console to the companion app and runs what its players
/// ask for, through the same owners the console's own screens use.
///
/// It reads what those owners say and polls nothing itself. A command never
/// throws into the app: what breaks is logged and answered `failed`.
class CompanionBridge implements CompanionConsole {
  /// Creates a [CompanionBridge] over the app's owners. It closes none of
  /// them, and has to be closed before them.
  new({
    required LooperRepository looper,
    required MixSettingsCoordinator mix,
    required SettingsRepository settings,
    required FxChainPersistence fxPersistence,
    required FxEdits fxEdits,
    required FxPresetsCubit fxPresets,
    required FxCatalogueRepository fxCatalogue,
    required TempoSettings tempo,
    required BackingSettings backing,
    required FadeSettings fade,
    required RecordTimingSettings timing,
    required RecordSettings record,
    required PlaybackSettings playback,
    required TrackTransportSettings transport,
    required ControlCubit control,
    required PedalRepository pedal,
    required TracksCubit tracks,
    required InputsCubit inputs,
    required OutputsCubit outputs,
    required InstrumentSettings? instruments,
    required SessionCubit session,
    required SetlistsCubit setlists,
    required SessionControls sessionControls,
    required PerformanceRepository performance,
    required bool Function() takeLocked,
    required bool Function() shutsDown,
    required LogSink log,
  }) : _looper = looper,
       _fxPersistence = fxPersistence,
       _performance = performance,
       _consoleShutsDown = shutsDown,
       _log = log {
    final footswitches = FootswitchEdits(control);
    final footswitchTurns = SessionTurns(looper);
    _fx = FxArea(
      looper: looper,
      fxPersistence: fxPersistence,
      fxEdits: fxEdits,
      presets: fxPresets,
      footswitches: footswitches,
      footswitchTurns: footswitchTurns,
      fxCatalogue: fxCatalogue,
      undo: _undo,
      shutsDown: _shutsDown,
      log: log,
    );
    _mix = MixArea(
      looper: looper,
      mix: mix,
      settings: settings,
      fxPersistence: fxPersistence,
      tempo: tempo,
      control: control,
      tracks: tracks,
      inputs: inputs,
      instruments: instruments,
      performance: performance,
      takeLocked: takeLocked,
      shutsDown: _shutsDown,
      looksOf: _fx.looksOf,
      now: () => Timeline.now,
      log: log,
      undo: _undo,
    );
    _beat = BeatArea(
      looper: looper,
      fxPersistence: fxPersistence,
      tempo: tempo,
      timing: timing,
      instruments: instruments,
      undo: _undo,
      takeLocked: takeLocked,
      log: log,
    );
    _routing = RoutingArea(
      looper: looper,
      mix: mix,
      settings: settings,
      fxPersistence: fxPersistence,
      tempo: tempo,
      backing: backing,
      outputs: outputs,
      undo: _undo,
      shutsDown: _shutsDown,
      log: log,
    );
    _listen = ListenArea(
      looper: looper,
      mix: mix,
      fxEdits: fxEdits,
      fxPersistence: fxPersistence,
      shutsDown: _shutsDown,
    );
    _outputMix = OutputMixArea(
      looper: looper,
      mix: mix,
      fxPersistence: fxPersistence,
      backing: backing,
      shutsDown: _shutsDown,
    );
    _names = NamesArea(
      looper: looper,
      fxPersistence: fxPersistence,
      tracks: tracks,
      inputs: inputs,
      outputs: outputs,
      instruments: instruments,
      undo: _undo,
    );
    _playing = PlayingArea(
      looper: looper,
      fxPersistence: fxPersistence,
      fade: fade,
      takeLocked: takeLocked,
    );
    _loop = LoopArea(
      looper: looper,
      fxPersistence: fxPersistence,
      tempo: tempo,
      timing: timing,
      record: record,
      playback: playback,
      transport: transport,
      takeLocked: takeLocked,
    );
    _loopModes = LoopModeArea(
      looper: looper,
      fxPersistence: fxPersistence,
      record: record,
      undo: _undo,
      takeLocked: takeLocked,
    );
    _footswitches = FootswitchesArea(
      looper: looper,
      fxPersistence: fxPersistence,
      control: control,
      pedal: pedal,
      edits: footswitches,
      turns: footswitchTurns,
      undo: _undo,
      has: _fx.has,
    );
    _sessions = SessionsArea(
      looper: looper,
      performance: performance,
      fxPersistence: fxPersistence,
      session: session,
      setlists: setlists,
      sessionControls: sessionControls,
      takeLocked: takeLocked,
      log: log,
    );
    _takes = TakesArea(looper: looper, performance: performance, log: log);
  }

  /// How often [changes] speaks at most.
  static const _frame = Duration(milliseconds: 33);

  /// How long until the app's lock is asked again while Play waits for it.
  /// Nothing says when it ends.
  static const _lockCheck = Duration(milliseconds: 250);

  final LooperRepository _looper;
  final FxChainPersistence _fxPersistence;
  final PerformanceRepository _performance;

  final bool Function() _consoleShutsDown;
  final LogSink _log;
  final _undo = EditUndo();
  late final MixArea _mix;
  late final FxArea _fx;
  late final BeatArea _beat;
  late final RoutingArea _routing;
  late final ListenArea _listen;
  late final OutputMixArea _outputMix;
  late final NamesArea _names;
  late final PlayingArea _playing;
  late final LoopArea _loop;
  late final LoopModeArea _loopModes;
  late final FootswitchesArea _footswitches;
  late final SessionsArea _sessions;
  late final TakesArea _takes;
  late final List<BridgeArea> _areas = [
    _mix,
    _fx,
    _beat,
    _routing,
    _listen,
    _outputMix,
    _names,
    _playing,
    _loop,
    _loopModes,
    _footswitches,
    _sessions,
    _takes,
  ];

  final _changes = StreamController<void>.broadcast();
  final _subscriptions = <StreamSubscription<void>>[];
  final _texts = <String, AppLocalizations>{};
  Timer? _gate;
  Timer? _lockTimer;

  /// A change arrived while the gate was closed; the gate passes it on.
  bool _pending = false;
  bool _started = false;
  bool _closed = false;

  /// Whether the console saves its last state and takes no change any more: a
  /// change would be heard, and may never be saved.
  bool _shutsDown() => _closed || _consoleShutsDown();

  /// Starts to follow the owners.
  void start() {
    if (_started || _closed) return;
    _started = true;
    _mix.start();
    for (final area in _areas) {
      for (final wake in area.wakes) {
        _subscriptions.add(wake.listen((_) => _wake()));
      }
    }
  }

  void _wake() {
    if (_closed) return;
    if (_gate != null) {
      _pending = true;
      return;
    }
    _gate = Timer(_frame, () {
      _gate = null;
      if (!_pending) return;
      _pending = false;
      _wake();
    });
    _changes.add(null);
    if (_mix.playIsLocked) _lockTimer ??= Timer(_lockCheck, _checkLock);
  }

  void _checkLock() {
    _lockTimer = null;
    _wake();
  }

  @override
  int get revision => _looper.sessionRevision;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Map<String, StateValue> view({
    required Set<String> boards,
    required String language,
    required bool shelf,
  }) {
    final view = <String, StateValue>{};
    final ask = (boards: boards, l10n: _textsIn(language), shelf: shelf);
    for (final area in _areas) {
      area.addTo(view, ask);
    }
    return view;
  }

  AppLocalizations _textsIn(String language) =>
      _texts[language] ??= lookupAppLocalizations(Locale(language));

  @override
  LiveLevels levels() => _mix.levels();

  @override
  Anchors? anchors() => _mix.anchors();

  @override
  Wave? wave(int channel) => _mix.wave(channel);

  @override
  Future<CommandAnswer> run(Command command, {required String deviceId}) async {
    if (_shutsDown()) {
      return const CommandAnswer.refused(CommandReason.notReady);
    }
    try {
      return await _run(command, deviceId);
    } on Object catch (error, stack) {
      _log.error(
        'companion command ${command.kind} failed',
        error: error,
        stack: stack,
      );
      return const CommandAnswer.failed();
    }
  }

  Future<CommandAnswer> _run(Command command, String deviceId) =>
      switch (command) {
        SetTrackLevel() => _mix.setTrackLevel(command),
        SetTrackPan() => _mix.setTrackPan(command),
        SetTrackMute() => _mix.setTrackMute(command),
        SetInputLevel() => _mix.setInputLevel(command),
        SetInputPan() => _mix.setInputPan(command),
        SetInputMute() => _mix.setInputMute(command),
        SetInputRecords() => _mix.setInputRecords(command),
        SetInputHeard() => _routing.setHeard(command, deviceId: deviceId),
        SetMonitorThrough() => _listen.setMonitorThrough(command),
        SetTrackSolo() => _listen.setSolo(command),
        SetPlaysIn() => _routing.setPlaysIn(command, deviceId: deviceId),
        SetOutputLevel() => _outputMix.setOutputLevel(command),
        SetOutputPan() => _outputMix.setOutputPan(command),
        SetOutputMute() => _outputMix.setOutputMute(command),
        SetOutputMono() => _outputMix.setOutputMono(command),
        SetBackingLevel() => _outputMix.setBackingLevel(command),
        SetBackingPan() => _outputMix.setBackingPan(command),
        SetClickPan() => _outputMix.setClickPan(command),
        RenameSpot() => _names.rename(command, deviceId: deviceId),
        SetTrails() => _fx.setTrails(command, deviceId: deviceId),
        SetFadeTime() => _playing.setFadeTime(command),
        SetFadeUnit() => _playing.setFadeUnit(command),
        SetTrackReversed() => _playing.setReversed(command),
        SetFootswitch() => _footswitches.set(command, deviceId: deviceId),
        SetTempo() => _mix.setTempo(command),
        Play() => _mix.play(),
        Stop() => _mix.stop(),
        SetSignature() => _beat.setSignature(command),
        ScaleLoopBars() => _mix.scaleLoopBars(command, deviceId: deviceId),
        SetClickMode() => _beat.setClickMode(command),
        SetClickLevel() => _beat.setClickLevel(command),
        SetRecordTiming() => _beat.setRecordTiming(command),
        SetTrackTiming() => _loop.setTrackTiming(command),
        SetTakeStart() => _loop.setTakeStart(command),
        SetSecondPress() => _loop.setSecondPress(command),
        SetLoopLength() => _loop.setLoopLength(command),
        SetLayerFade() => _loop.setLayerFade(command),
        SetTrackStart() => _loop.setTrackStart(command),
        SetTrackStop() => _loop.setTrackStop(command),
        SetStopInTracks() => _loop.setStopInTracks(command),
        SetPlaysOnce() => _loop.setPlaysOnce(command),
        SetFollowsTempo() => _loop.setFollowsTempo(command),
        SetPitchMode() => _loop.setPitchMode(command),
        SetQuantize() => _loop.setQuantize(command),
        SetLoopMode() => _loopModes.setLoopMode(command, deviceId: deviceId),
        SetTimingSource() => _loopModes.setTimingSource(command),
        SetRhythmTrack() => _loopModes.setRhythmTrack(command),
        HitPad() => _beat.hitPad(command),
        AddKit() => _beat.addKit(command),
        SetKitSound() => _beat.setKitSound(command, deviceId: deviceId),
        SetPedalOn() => _fx.setPedalOn(command, deviceId: deviceId),
        SetKnob() => _fx.setKnob(command),
        AddPedal() => _fx.addPedal(command, deviceId: deviceId),
        RemovePedal() => _fx.removePedal(command, deviceId: deviceId),
        MovePedal() => _fx.movePedal(command, deviceId: deviceId),
        SwapPedal() => _fx.swapPedal(command, deviceId: deviceId),
        CopyPedal() => _fx.copyPedal(command, deviceId: deviceId),
        ResetPedal() => _fx.resetPedal(command, deviceId: deviceId),
        SetPedalOnBeat() => _fx.setPedalOnBeat(command, deviceId: deviceId),
        LoadSound() => _fx.loadSound(command, deviceId: deviceId),
        SaveSound() => _fx.saveSound(command),
        RenameSound() => _fx.renameSound(command),
        DeleteSound() => _fx.deleteSound(command, deviceId: deviceId),
        SetEffectsOn() => _fx.setEffectsOn(command, deviceId: deviceId),
        UndoEdit() => _undoEdit(command, deviceId),
        OpenSession() => _sessions.open(command),
        UnknownCommand() => Future.syncValue(
          const CommandAnswer.refused(CommandReason.unsupported),
        ),
      };

  /// Takes back one change of [deviceId], unless someone changed the same
  /// thing since.
  Future<CommandAnswer> _undoEdit(UndoEdit command, String deviceId) async {
    if (_fxPersistence.sessionTransitionActive) {
      return const CommandAnswer.refused(CommandReason.sessionBusy);
    }
    final step = _undo.find(deviceId, command.undo);
    if (step == null || step.revision != revision || !step.stands()) {
      _undo.drop(deviceId, command.undo);
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    final answer = await step.back();
    if (answer.status == ResultStatus.ok) _undo.drop(deviceId, command.undo);
    return answer;
  }

  @override
  Future<ServedTake?> takeFiles(String takeId) => _takes.files(takeId);

  @override
  Future<PeaksReply> takePeaks(String takeId) => _takes.peaks(takeId);

  @override
  Future<TakePedalsReply?> takePedals(
    String takeId, {
    required String language,
  }) => _takes.pedals(takeId, _textsIn(language));

  @override
  Future<TakeBoard?> setTakePedals(
    String takeId,
    String track,
    PedalsAsk ask, {
    required String language,
  }) => _takes.setPedals(takeId, track, ask, _textsIn(language));

  @override
  Future<RemadeReply?> remade(
    String takeId,
    String track,
    String name, {
    required String deviceId,
  }) => _takes.remade(takeId, track, name, deviceId: deviceId);

  @override
  Future<RemadePiece?> remadePiece(
    String takeId,
    String track,
    String name,
    int piece, {
    required String deviceId,
  }) => _takes.remadePiece(takeId, track, name, piece, deviceId: deviceId);

  @override
  Stream<bool> get takeArmed => _performance.captureStatus
      .map(
        (status) => switch (status) {
          // A Stop writes the loops while the take still records, and the
          // status says finalizing from then on.
          PerformanceCaptureStatus.armed ||
          PerformanceCaptureStatus.finalizing => true,
          PerformanceCaptureStatus.idle ||
          PerformanceCaptureStatus.done => false,
        },
      )
      .distinct();

  /// Stops following the owners. A command that still waits is refused.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _gate?.cancel();
    _lockTimer?.cancel();
    await Future.wait([
      for (final subscription in _subscriptions) subscription.cancel(),
      for (final area in _areas) area.close(),
    ]);
    await _changes.close();
  }
}
