import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:settings_repository/settings_repository.dart';

part 'midi_sync_state.dart';

/// Owns the console's MIDI clock settings (#1228): saves them, and gives each
/// repository its part. The looper follows the source and sends to the
/// outputs, the instruments share the MIDI input ports, and the MIDI devices
/// open the outputs.
///
/// A source or an output that is away stays selected, and is used once it is
/// back.
class MidiSyncCubit extends Cubit<MidiSyncState> {
  /// Creates a [MidiSyncCubit]; [load] applies the saved settings.
  new({
    required this._settings,
    required this._looper,
    required this._devices,
    required this._instruments,
    required this._log,
  }) : super(
         MidiSyncState(
           connection: _devices.connection,
           outputDevices: _devices.outputs,
         ),
       ) {
    _subscriptions
      ..add(_looper.looperState.listen(_onLooper))
      ..add(
        _looper.sessionTempoSkipped.listen(
          (bpm) => _notify(MidiSyncNoticeKind.sessionTempoSkipped, bpm: bpm),
        ),
      )
      ..add(
        _devices.connections.listen(
          (connection) => emit(state.copyWith(connection: connection)),
        ),
      )
      ..add(
        _devices.outputChanges.listen((outputs) {
          emit(state.copyWith(outputDevices: outputs));
          // The DIN output may be here only now.
          if (state.loaded && !state.saving) _useDevices(state.settings);
        }),
      );
  }

  final SettingsRepository _settings;
  final LooperRepository _looper;
  final MidiDeviceRepository _devices;

  /// Null in an app without instruments, which then has no port for a source.
  final InstrumentRepository? _instruments;
  final LogSink _log;
  final _subscriptions = <StreamSubscription<Object?>>[];

  /// Whether a track recorded, whether one was about to, and whether a
  /// count-in ran, when the looper last published.
  bool _capturing = false;
  bool _starting = false;
  bool _countingIn = false;

  /// The changes asked for so far, done one after another.
  Future<void> _changes = Future.value();

  /// Reads the saved settings and applies them. Unreadable ones are left as
  /// they are, and the defaults apply until something is changed.
  Future<void> load() async {
    var settings = const MidiSyncSettings();
    var unreadable = false;
    try {
      settings = await _settings.loadMidiSync();
    } on Object catch (error) {
      _log.warn('MIDI clock settings could not be read: $error');
      unreadable = true;
    }
    if (isClosed) return;
    emit(state.copyWith(settings: settings, loaded: true));
    _useDevices(settings);
    _followSource();
    if (unreadable) _notify(MidiSyncNoticeKind.settingsUnreadable);
  }

  /// Makes the device [id] set the tempo, or Segno itself for null.
  Future<void> selectSource(String? id) async {
    MidiSyncSource? source;
    if (id != null) {
      for (final device in state.sources) {
        if (device.id == id) source = (id: id, name: device.name);
      }
      if (source == null) return;
    }
    await _change((settings) => settings.withSource(source));
  }

  /// Whether the source's Start, Stop and Continue play and stop the loops.
  Future<void> setFollowTransport({required bool on}) =>
      _change((settings) => settings.copyWith(followTransport: on));

  /// Whether the loops stop when the clock is lost.
  Future<void> setStopLoopsOnLoss({required bool on}) =>
      _change((settings) => settings.copyWith(stopLoopsOnLoss: on));

  /// Whether the output [id] is sent the clock.
  Future<void> setOutputClock(String id, {required bool on}) =>
      _changeOutput(id, (output) => output.copyWith(clock: on));

  /// Whether the output [id] is also sent Start and Stop. It needs the clock.
  Future<void> setOutputPlayStop(String id, {required bool on}) =>
      _changeOutput(
        id,
        (output) => output.clock ? output.copyWith(playStop: on) : output,
      );

  /// Whether the DIN output repeats what arrives at the DIN input.
  Future<void> setThru({required bool on}) =>
      _change((settings) => settings.copyWith(thru: on));

  /// Turns the offset of the output [id] by [steps] milliseconds. It is a
  /// draft until [commitOffset].
  void turnOffset(String id, int steps) {
    final output = state.outputOf(id);
    if (output == null) return;
    const limit = MidiSyncOutput.maxOffsetMs;
    final from = switch (state.offsetDraft) {
      (id: final drafted, :final offsetMs) when drafted == id => offsetMs,
      _ => output.offsetMs,
    };
    final to = (from + steps).clamp(-limit, limit);
    emit(state.withOffsetDraft((id: id, offsetMs: to)));
  }

  /// Saves the drafted offset. It stays drafted until it is saved, so the
  /// value shown does not go back meanwhile; dropping or replacing the draft
  /// then does not change what is saved.
  Future<void> commitOffset() async {
    final draft = state.offsetDraft;
    if (draft == null) return;
    await _changeOutput(
      draft.id,
      (output) => output.copyWith(offsetMs: draft.offsetMs),
    );
    if (!isClosed && state.offsetDraft == draft) cancelOffset();
  }

  /// Drops the drafted offset: the saved one stands.
  void cancelOffset() {
    if (state.offsetDraft != null) emit(state.withOffsetDraft(null));
  }

  /// Sets the offset of the output [id] back to 0.
  Future<void> resetOffset(String id) {
    emit(state.withOffsetDraft((id: id, offsetMs: 0)));
    return commitOffset();
  }

  Future<void> _changeOutput(
    String id,
    MidiSyncOutput Function(MidiSyncOutput output) change,
  ) => _change((settings) {
    final output = state.outputOf(id);
    if (output == null) return settings;
    final next = change(output);
    if (next == output) return settings;
    return settings.copyWith(outputs: {...settings.outputs, id: next});
  });

  /// Makes [change] to the settings once the changes before it are done.
  Future<void> _change(
    MidiSyncSettings Function(MidiSyncSettings settings) change,
  ) {
    if (!state.loaded) return Future.value();
    final done = _changes.then((_) => _save(change));
    // One that throws does not hold up the next.
    _changes = done.then((_) {}, onError: (_) {});
    return done;
  }

  /// Saves the settings with [change] and applies them. A write that fails
  /// changes nothing; a source the engine refuses puts the saved settings
  /// back.
  Future<void> _save(
    MidiSyncSettings Function(MidiSyncSettings settings) change,
  ) async {
    if (isClosed) return;
    final before = state.settings;
    final next = change(before);
    if (next == before) return;
    emit(state.copyWith(saving: true));
    try {
      await _settings.saveMidiSync(next);
    } on Object catch (error) {
      _log.warn('MIDI clock settings were not saved: $error');
      if (isClosed) return;
      emit(state.copyWith(saving: false));
      _notify(MidiSyncNoticeKind.saveFailed);
      return;
    }
    if (isClosed) return;
    final result = await _apply(before, next);
    if (isClosed) return;
    if (result.isOk) {
      emit(state.copyWith(settings: next, saving: false));
      return;
    }
    try {
      await _settings.saveMidiSync(before);
    } on Object catch (error) {
      _log.warn('MIDI clock settings were not put back: $error');
    }
    if (isClosed) return;
    emit(state.copyWith(saving: false));
    _notify(
      result == EngineResult.syncLocked
          ? MidiSyncNoticeKind.sourceLocked
          : MidiSyncNoticeKind.sourceRefused,
    );
  }

  Future<EngineResult> _apply(
    MidiSyncSettings before,
    MidiSyncSettings next,
  ) async {
    // The source in force keeps its port until the engine has left it.
    _instruments?.keepMidiInputs({..._inputsOf(before), ..._inputsOf(next)});
    var result = EngineResult.ok;
    if (next.source != before.source ||
        next.followTransport != before.followTransport ||
        next.stopLoopsOnLoss != before.stopLoopsOnLoss) {
      // An engine start may be replaying the settings.
      await _looper.settleClockSettings();
      if (isClosed) return EngineResult.notReady;
      final clock = _clockOf(next);
      if (clock == null) {
        // A source that never got a port must not refuse the other settings.
        if (next.source != before.source) result = EngineResult.capacity;
      } else if (clock != _looper.clockSettings) {
        result = _looper.setClockSettings(clock);
        if (result.isOk) result = await _looper.settleClockSettings();
        // Unanswered while the audio device is away, the looper keeps it for
        // when the device is back.
        if (clock == _looper.clockSettings) result = EngineResult.ok;
      }
    }
    if (!isClosed) _useDevices(result.isOk ? next : before);
    return result;
  }

  /// Gives the ports and the outputs of [settings] to who uses them.
  void _useDevices(MidiSyncSettings settings) {
    _instruments?.keepMidiInputs(_inputsOf(settings));
    final din = _dinOutput;
    final outputs = {
      for (final MapEntry(key: id, value: output) in settings.outputs.entries)
        id: ClockOutput(
          clock: output.clock,
          playStop: output.playStop,
          offsetMs: output.offsetMs,
          thru: settings.thru && id == din,
        ),
      if (din != null && settings.thru && !settings.outputs.containsKey(din))
        din: const ClockOutput(thru: true),
    }..removeWhere((_, output) => !output.clock && !output.thru);
    // The engine first: an output it leaves is sent its Stop while it is open.
    _looper.setClockOutputs(outputs);
    _devices.useOutputs({...outputs.keys});
  }

  /// The devices whose input the engine reads: the source, and the DIN input
  /// while its output repeats it.
  Set<String> _inputsOf(MidiSyncSettings settings) => {
    ?settings.source?.id,
    if (settings.thru) ?_dinOutput,
  };

  String? get _dinOutput {
    for (final output in _devices.outputs) {
      if (output.isDin) return output.id;
    }
    return null;
  }

  /// The looper's settings for [settings]; null when the source has no port.
  ClockSettings? _clockOf(MidiSyncSettings settings) {
    final source = settings.source;
    final port = source == null ? null : _instruments?.midiPortOf(source.id);
    if (source != null && port == null) return null;
    return ClockSettings(
      sourcePort: port,
      followTransport: settings.followTransport,
      lossPolicy: settings.stopLoopsOnLoss
          ? ClockLossPolicy.stopLoops
          : ClockLossPolicy.keepPlaying,
    );
  }

  /// Asks the looper for the settings in force here when it holds others: at
  /// launch it may still be starting or loading a Session. Tried again with
  /// every state it publishes.
  void _followSource() {
    if (!state.loaded || state.saving) return;
    final clock = _clockOf(state.settings);
    if (clock == null || clock == _looper.clockSettings) return;
    _looper.setClockSettings(clock);
  }

  void _onLooper(LooperState looper) {
    final clock = looper.transport.clock;
    final before = state.clock;
    if (clock != before) {
      emit(state.copyWith(clock: clock));
      if (clock.losses > before.losses) {
        _notify(MidiSyncNoticeKind.clockLost, loss: _lossEffect(clock));
      }
      if (clock.detaches > 0 && before.detaches == 0) {
        _notify(MidiSyncNoticeKind.trackDetached);
      }
    }
    _capturing = looper.tracks.any((track) => track.isCapturing);
    _countingIn = looper.transport.countingIn;
    _starting = looper.tracks.any(
      (track) =>
          track.pending ||
          track.pendingLaunch == PendingLaunchAction.record ||
          track.pendingLaunch == PendingLaunchAction.overdub,
    );
    _followSource();
  }

  /// What the loss just reported did, from what ran before it.
  ClockLossEffect _lossEffect(ClockStatus clock) {
    if (clock.cutFrames > 0) return ClockLossEffect.takeCut;
    if (_capturing) return ClockLossEffect.takeEnded;
    if (_starting) return ClockLossEffect.startCancelled;
    if (_countingIn) return ClockLossEffect.playCancelled;
    return state.settings.stopLoopsOnLoss
        ? ClockLossEffect.loopsStopped
        : ClockLossEffect.loopsPlay;
  }

  void _notify(MidiSyncNoticeKind kind, {double? bpm, ClockLossEffect? loss}) =>
      emit(
        state.copyWith(
          notice: MidiSyncNotice(
            kind,
            number: (state.notice?.number ?? 0) + 1,
            bpm: bpm,
            loss: loss,
          ),
        ),
      );

  @override
  Future<void> close() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    return super.close();
  }
}
