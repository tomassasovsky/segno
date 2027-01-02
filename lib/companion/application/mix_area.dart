import 'dart:async';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/monitor_mute.dart';
import 'package:segno/app/track_mute.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/command_answers.dart';
import 'package:segno/companion/application/edit_undo.dart';
import 'package:segno/companion/application/peak_levels.dart';
import 'package:segno/companion/application/playhead_anchors.dart';
import 'package:segno/companion/application/rig_shows.dart';
import 'package:segno/companion/application/session_turns.dart';
import 'package:segno/companion/application/waiting_edits.dart';
import 'package:segno/control/control_projection.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/l10n/localized.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/input_kind.dart';
import 'package:segno/looper/model/loop_bars_scaling.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/model/tempo_lock.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/model/tempo_step.dart';
import 'package:settings_repository/settings_repository.dart';

/// The rig, the transport, the tracks and the inputs, for the companion app.
class MixArea extends BridgeArea {
  /// Creates a [MixArea]. [_now] is the console's time in µs.
  new({
    required this._looper,
    required this._mix,
    required this._settings,
    required this._fxPersistence,
    required this._tempo,
    required this._control,
    required this._tracks,
    required this._inputs,
    required this._instruments,
    required this._performance,
    required this._takeLocked,
    required bool Function() shutsDown,
    required this._looksOf,
    required this._now,
    required this._log,
    required this._undo,
  }) : _edits = WaitingEdits(
         mix: _mix,
         looper: _looper,
         fxPersistence: _fxPersistence,
         shutsDown: shutsDown,
       );

  /// The most gain a track takes. An input takes no more than 1.
  static const _loudestTrack = 2.0;

  final LooperRepository _looper;
  final MixSettingsCoordinator _mix;
  final SettingsRepository _settings;
  final FxChainPersistence _fxPersistence;
  final TempoSettings _tempo;
  final ControlCubit _control;
  final TracksCubit _tracks;
  final InputsCubit _inputs;
  final InstrumentSettings? _instruments;
  final PerformanceRepository _performance;
  final bool Function() _takeLocked;
  final List<LookInfo> Function(BoardPlace place) _looksOf;
  final int Function() _now;
  final LogSink _log;
  final EditUndo _undo;

  final WaitingEdits _edits;
  late final _scalings = SessionTurns(_looper);
  final _peaks = PeakLevels();
  final _anchors = PlayheadAnchors();
  final _subscriptions = <StreamSubscription<void>>[];
  final _armedChanges = StreamController<void>.broadcast(sync: true);
  bool _takeArmed = false;

  @override
  Iterable<Stream<Object?>> get wakes => [
    _looper.looperState,
    _looper.mixChanges,
    _looper.monitorChanges,
    _looper.monitorParamChanges,
    _looper.rigReplaced,
    _tracks.stream,
    _inputs.stream,
    _fxPersistence.sessionTransitions,
    _armedChanges.stream,
  ];

  /// Starts to follow the meters, the playheads and the takes.
  void start() {
    void place(Object _) =>
        _anchors.follow(_looper.lastState, _looper.playhead, at: _now());
    _subscriptions.addAll([
      // The state too: a loop that starts where it stopped moves no playhead
      // yet, and the last one is as old as the stop.
      _looper.looperState.listen(place),
      _looper.playheads.listen(place),
      _looper.meterLevels.listen(_peaks.hear),
      ?_instruments?.repository.monitorPeaks.listen(_peaks.hearInstruments),
      _performance.captureStatus.listen((status) {
        final armed = status == PerformanceCaptureStatus.armed;
        if (armed == _takeArmed) return;
        _takeArmed = armed;
        _armedChanges.add(null);
      }),
    ]);
  }

  @override
  void addTo(Map<String, StateValue> view, ViewAsk ask) {
    final state = _looper.lastState;
    view[StateKeys.rig] = RigInfo(
      running: state.status.isConnected,
      starting: state.status.starting,
      mode: state.transport.looperMode,
      takeArmed: _takeArmed,
      busy: _fxPersistence.sessionTransitionActive,
      trackCount: state.tracks.length,
    );
    view[StateKeys.transport] = _transport(state);
    for (final track in state.tracks) {
      view[StateKeys.track(track.channel)] = _track(state, track, ask.l10n);
    }
    final rig = SoundRig.of(state);
    for (final (:input, :paired) in [...rig.inputs, ...rig.instruments]) {
      view[StateKeys.input(input)] = _input(
        state,
        input,
        paired: paired,
        l10n: ask.l10n,
      );
    }
  }

  /// Whether only the app's lock keeps Play from starting something.
  bool get playIsLocked =>
      canResume(_looper.lastState, takeLocked: false) && _takeLocked();

  TransportInfo _transport(LooperState state) {
    final playing = _playing(state);
    final scaling = loopBarsScaling(state);
    return TransportInfo(
      playing: playing,
      // The lock reads the engine, so it is asked last.
      canPlay: canResume(state, takeLocked: false) && !_takeLocked(),
      canStop: _canStop(state),
      bpm: liveTempoOf(state),
      loopBpm: state.loopBpm,
      numerator: state.transport.tsNum,
      denominator: state.transport.tsDen,
      loopBars: state.transport.loopBars,
      countingIn: state.transport.countingIn,
      tempoLocked: tempoLocked(state),
      externalClock: clockOwnsTempo(state),
      signatureLocked: signatureLocked(state),
      canHalve: scaling.halve,
      canDouble: scaling.double,
    );
  }

  TrackInfo _track(LooperState state, Track track, AppLocalizations l10n) {
    final route = TrackRoute.of(state, track.channel);
    return TrackInfo(
      name: l10n.trackName(_tracks.state.names, track.channel),
      state: track.state,
      gain: track.volume,
      pan: track.pan,
      muted: track.muted,
      parked: track.muted && track.lanes.any((lane) => lane.mutedByStop),
      inputs: [
        ...{for (final input in route.inputs) soundInputShown(state, input)},
      ],
      locked: route.locked,
      looks: _looksOf(BoardPlace.track(track.channel)),
    );
  }

  InputInfo _input(
    LooperState state,
    int input, {
    required bool paired,
    required AppLocalizations l10n,
  }) {
    final name = l10n.inputName(
      _inputs.state.names,
      input,
      sources: state.liveSources,
    );
    return InputInfo(
      name: name,
      source: _sourceOf(input, name),
      pair: paired,
      gain: _looper.monitorVolume(input),
      pan: paired
          ? state.inputSetup.balanceOf(input)
          : state.inputSetup.panOf(input),
      muted: _looper.monitorMuted(input),
      heard: switch (_looper.monitorMode(input)) {
        MonitorMode.off => InputHeard.off,
        MonitorMode.auto => InputHeard.auto,
        MonitorMode.on => InputHeard.on,
      },
      looks: _looksOf(BoardPlace.input(input)),
    );
  }

  static InputSource _sourceOf(int input, String name) =>
      input >= kInstrumentSourceBase
      ? InputSource.instrument
      : switch (inputKindOf(name)) {
          InputKind.mic => InputSource.mic,
          InputKind.guitar => InputSource.guitar,
          InputKind.keys => InputSource.keys,
          InputKind.synth => InputSource.synth,
          InputKind.drum => InputSource.drum,
          InputKind.pads => InputSource.pads,
          InputKind.unknown => InputSource.unknown,
        };

  /// Whether anything runs or records, or is about to.
  static bool _playing(LooperState state) => state.isPlaying || _canStop(state);

  /// Whether Stop has something to end. It leaves a first take alone.
  static bool _canStop(LooperState state) =>
      state.transport.countingIn || _toStop(state).isNotEmpty;

  /// The tracks that run or are about to.
  static Set<int> _toStop(LooperState state) => {
    for (final track in state.tracks)
      if (track.isRunning || track.waitsToStart || track.pendingLaunch != null)
        track.channel,
  };

  /// The highest levels since the last call.
  LiveLevels levels() => _peaks.take(SoundRig.of(_looper.lastState));

  /// Where the loops are, or null when what was said before still holds.
  Anchors? anchors() => _anchors.next(session: _looper.sessionRevision);

  /// The picture of the loop of [channel], or null when there is none.
  Wave? wave(int channel) {
    final samples = _looper.readTrackWaveform(channel);
    if (samples.isEmpty) return null;
    final peaks = Uint8List(
      samples.length < kPeakCount ? samples.length : kPeakCount,
    );
    // Several samples in one point show the loudest.
    for (final (index, sample) in samples.indexed) {
      final point = index * peaks.length ~/ samples.length;
      final peak = (sample.abs().clamp(0.0, 1.0) * 255).round();
      if (peak > peaks[point]) peaks[point] = peak;
    }
    return Wave(channel: channel, peaks: peaks);
  }

  /// Sets the level of a track.
  Future<CommandAnswer> setTrackLevel(SetTrackLevel command) => _edits.run(
    command.control,
    refusal: () =>
        _noTrack(command.channel) ??
        refusalOutside(command.gain, to: _loudestTrack),
    write: () async => answerOfMix(
      await _mix.setTrackVolume(command.gain, channel: command.channel),
    ),
  );

  /// Sets the pan of a track.
  Future<CommandAnswer> setTrackPan(SetTrackPan command) => _edits.run(
    command.control,
    refusal: () =>
        _noTrack(command.channel) ?? refusalOutside(command.pan, from: -1),
    write: () async => answerOfMix(
      await _mix.setTrackPan(command.pan, channel: command.channel),
    ),
  );

  /// Silences a track or lets it be heard.
  Future<CommandAnswer> setTrackMute(SetTrackMute command) async {
    final SetTrackMute(:channel, :muted) = command;
    // Read live: a take the last poll has not shown yet would end here.
    final track = _looper.state.tracks
        .where((track) => track.channel == channel)
        .firstOrNull;
    final refused = track == null
        ? CommandReason.notFound
        : _fxPersistence.sessionTransitionActive
        ? CommandReason.sessionBusy
        : muted && track.isCapturing
        ? CommandReason.wouldInterrupt
        : null;
    if (refused != null) return CommandAnswer.refused(refused);
    final result = applyTrackMute(
      looper: _looper,
      settings: _settings,
      persistence: _fxPersistence,
      onError: (error, stack) =>
          _log.error('companion track mute', error: error, stack: stack),
      channel: channel,
      muted: muted,
    );
    if (result.isOk) {
      await rigShows(
        _looper,
        (state) => state.tracks.any(
          (track) => track.channel == channel && track.muted == muted,
        ),
      );
    }
    return answerOf(result);
  }

  /// Sets how loud an input is heard.
  Future<CommandAnswer> setInputLevel(SetInputLevel command) => _edits.run(
    command.control,
    refusal: () => _noInput(command.input) ?? refusalOutside(command.gain),
    write: () async => answerOfMix(
      await _mix.setMonitorVolumes({
        for (final member in _membersOf(command.input)) member: command.gain,
      }),
    ),
  );

  /// Sets the pan of an input, or the balance of a pair.
  Future<CommandAnswer> setInputPan(SetInputPan command) {
    final SetInputPan(:input, :pan) = command;
    return _edits.run(
      command.control,
      refusal: () =>
          _noInput(input) ??
          refusalOutside(pan, from: -1) ??
          refusalOfInterface(_looper.lastState),
      write: () async => answerOfMix(
        _membersOf(input).length > 1
            ? await _mix.setPairBalance(input: input, balance: pan)
            : await _mix.setInputPan(input: input, pan: pan),
      ),
    );
  }

  /// Silences the live sound of an input, both sides of a pair or neither.
  Future<CommandAnswer> setInputMute(SetInputMute command) => _edits.run(
    command.control,
    refusal: () => _noInput(command.input),
    write: () => _muteInput(_membersOf(command.input), muted: command.muted),
  );

  Future<CommandAnswer> _muteInput(
    List<int> members, {
    required bool muted,
  }) async {
    final before = {
      for (final member in members) member: _looper.monitorMuted(member),
    };
    final accepted = <int>{};
    final saves = [
      // Each reaches the audio before the next one starts.
      for (final member in members)
        _muteMember(member, muted: muted, onAccepted: accepted.add),
    ];
    if (accepted.length < members.length) {
      for (final member in accepted) {
        saves.add(_muteMember(member, muted: before[member]!));
      }
      await Future.wait(saves);
      return const CommandAnswer.refused(CommandReason.notReady);
    }
    final saved = await Future.wait(saves);
    return CommandAnswer.ok(
      reason: saved.contains(false) ? CommandReason.notSaved : null,
    );
  }

  /// Whether the mute was taken and saved.
  Future<bool> _muteMember(
    int member, {
    required bool muted,
    void Function(int member)? onAccepted,
  }) async {
    try {
      await applyMonitorMute(
        repository: _looper,
        settings: _settings,
        persistence: _fxPersistence,
        mixSettings: _mix,
        input: member,
        muted: muted,
        onAccepted: () => onAccepted?.call(member),
      );
      return true;
    } on Object catch (error, stack) {
      _log.error('companion input mute', error: error, stack: stack);
      return false;
    }
  }

  /// Sets whether an input records to a track.
  Future<CommandAnswer> setInputRecords(SetInputRecords command) {
    final SetInputRecords(:input, :channel, :on) = command;
    return _edits.run(
      command.control,
      refusal: () =>
          _noTrack(channel) ??
          refusalOfInterface(_looper.lastState) ??
          _cannotRecord(input, channel, on: on),
      write: () async => answerOfMix(
        await _mix.setRecordingInput(
          channel: channel,
          input: input,
          selected: on,
        ),
      ),
    );
  }

  CommandReason? _cannotRecord(int input, int channel, {required bool on}) {
    final state = _looper.lastState;
    final route = TrackRoute.of(state, channel);
    // A track keeps an input that this interface lacks, to be switched off.
    final known =
        SoundRig.of(state).has(input) || (!on && route.inputs.contains(input));
    if (!known) return CommandReason.notFound;
    if (_fxPersistence.inputRestoreFailed) return CommandReason.sessionBusy;
    if (_looper.recordingInputsLocked(channel)) return CommandReason.locked;
    final next = _looper.prepareRecordingInputs(
      _looper.mixSettingsSnapshot,
      channel: channel,
      input: input,
      selected: on,
    );
    return next == null ? CommandReason.noRoom : null;
  }

  /// Sets the tempo, or clears it with 0.
  Future<CommandAnswer> setTempo(SetTempo command) async {
    final bpm = command.bpm;
    final (slowest, fastest) = kTempoRange;
    final state = _looper.state;
    final refused =
        (bpm == 0 ? null : refusalOutside(bpm, from: slowest, to: fastest)) ??
        (_fxPersistence.sessionTransitionActive
            ? CommandReason.sessionBusy
            : clockOwnsTempo(state)
            ? CommandReason.externalClock
            // A new tempo takes the loops along. They cannot do without one.
            : tempoLocked(state) || (bpm == 0 && signatureLocked(state))
            ? CommandReason.locked
            // Stopped audio takes a tempo and cannot clear it, so the first
            // one could not be undone.
            : !state.status.isConnected && liveTempoOf(state) == 0
            ? CommandReason.notReady
            : null);
    if (refused != null) return CommandAnswer.refused(refused);
    CommandReason? unsaved;
    try {
      final result = bpm == 0
          ? await _tempo.clearTempo()
          : await _tempo.setTempo(bpm);
      if (!result.isOk) return answerOf(result);
    } on Object catch (error, stack) {
      // It saves last, so the tempo is heard all the same.
      _log.error('companion tempo save', error: error, stack: stack);
      unsaved = CommandReason.notSaved;
    }
    await rigShows(_looper, (state) => (liveTempoOf(state) - bpm).abs() < .01);
    return CommandAnswer.ok(reason: unsaved);
  }

  /// Reads the loop as twice its bars, or as half of them. Each goes by the
  /// bars that the one before it left.
  Future<CommandAnswer> scaleLoopBars(
    ScaleLoopBars command, {
    required String deviceId,
  }) => _scalings.run(ScaleLoopBars, () async {
    final twice = command.twice;
    final revision = _looper.sessionRevision;
    final answer = await _scaleLoopBars(twice: twice);
    if (answer.status != ResultStatus.ok) return answer;
    final left = _sharedLoop;
    bool stands() => _sharedLoop == left;
    return CommandAnswer.ok(
      undo: _undo.keep(
        deviceId,
        EditStep(
          revision: revision,
          stands: stands,
          // Another change may have had its turn first.
          back: () => _scalings.run(
            ScaleLoopBars,
            () async => stands()
                ? await _scaleLoopBars(twice: !twice)
                : const CommandAnswer.refused(CommandReason.notFound),
          ),
        ),
      ),
    );
  });

  /// The loop that the tracks share: its bars, and how long it is.
  (int, int) get _sharedLoop {
    final transport = _looper.state.transport;
    return (transport.loopBars, transport.masterLengthFrames);
  }

  Future<CommandAnswer> _scaleLoopBars({required bool twice}) async {
    final state = _looper.state;
    final can = loopBarsScaling(state);
    final refused = _fxPersistence.sessionTransitionActive
        ? CommandReason.sessionBusy
        : clockOwnsTempo(state)
        ? CommandReason.externalClock
        : (twice ? can.double : can.halve)
        ? null
        : CommandReason.notReady;
    if (refused != null) return CommandAnswer.refused(refused);
    final result = _tempo.scaleLoopBars(double: twice);
    if (!result.isOk) return answerOf(result);
    final bars = state.transport.loopBars;
    return await rigShows(
          _looper,
          (state) => state.transport.loopBars == (twice ? bars * 2 : bars ~/ 2),
        )
        ? const CommandAnswer.ok()
        : const CommandAnswer.refused(CommandReason.notReady);
  }

  /// Starts what the console's own Play would.
  Future<CommandAnswer> play() async {
    if (_fxPersistence.sessionTransitionActive) {
      return const CommandAnswer.refused(CommandReason.sessionBusy);
    }
    if (!canResume(_looper.state, takeLocked: _takeLocked())) {
      return const CommandAnswer.refused(CommandReason.notReady);
    }
    _control.resumeAll();
    return await rigShows(_looper, _playing)
        ? const CommandAnswer.ok()
        : const CommandAnswer.refused(CommandReason.notReady);
  }

  /// Stops everything that plays, or ends a count-in. A first take goes on.
  Future<CommandAnswer> stop() async {
    final state = _looper.state;
    if (!_canStop(state)) {
      return _playing(state)
          ? const CommandAnswer.refused(CommandReason.wouldInterrupt)
          : const CommandAnswer.ok();
    }
    // It stops what the last poll showed, which misses a loop closed since
    // and a start that waits since.
    final toStop = _toStop(state);
    await rigShows(
      _looper,
      (state) => _canStop(state) && _toStop(state).containsAll(toStop),
    );
    _control.parkAll();
    return await rigShows(_looper, (state) => !_canStop(state))
        ? const CommandAnswer.ok()
        : const CommandAnswer.refused(CommandReason.notReady);
  }

  List<int> _membersOf(int input) =>
      _looper.lastState.inputSetup.membersOf(input);

  CommandReason? _noTrack(int channel) =>
      _looper.lastState.tracks.any((track) => track.channel == channel)
      ? null
      : CommandReason.notFound;

  CommandReason? _noInput(int input) {
    final rig = SoundRig.of(_looper.lastState);
    if (![
      ...rig.inputs,
      ...rig.instruments,
    ].any((source) => source.input == input)) {
      return CommandReason.notFound;
    }
    // Its saved mute and effects are not on the rig, so nothing may be saved
    // over them.
    return _fxPersistence.inputRestoreFailed ? CommandReason.sessionBusy : null;
  }

  @override
  Future<void> close() async {
    await _edits.close();
    await Future.wait([
      for (final subscription in _subscriptions) subscription.cancel(),
    ]);
    await _armedChanges.close();
  }
}
