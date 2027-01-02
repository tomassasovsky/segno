import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/src/control_values.dart';

/// What the console said last, and over it what the fingers hold.
class ConsoleMirror {
  final Map<String, StateValue> _said = {};

  /// The last setting of each finger that holds a control, the newest finger
  /// last.
  final Map<Object, Command> _held = {};

  /// The keys whose value may be another one. In the turn of the change, so
  /// that nobody compares with a value that is already the next one.
  final StreamController<Set<String>> _changes = StreamController.broadcast(
    sync: true,
  );

  final StreamController<void> _inputChanges = StreamController.broadcast(
    sync: true,
  );

  /// The session the values belong to.
  int revision = 0;

  /// The value of [key] with what the fingers hold.
  T? value<T extends StateValue>(String key) {
    var value = _said[key];
    if (value == null) return null;
    for (final command in _held.values) {
      if (_keyOf(command) == key) value = withSetting(command, value!);
    }
    return value as T?;
  }

  /// The value of [key] now, and again at each change.
  Stream<T?> watch<T extends StateValue>(String key) => nowAndLater(
    () => value<T>(key),
    _changes.stream.where((keys) => keys.contains(key)),
  ).distinct();

  /// The ids of the inputs the console has, in order.
  List<int> get inputs =>
      [for (final key in _said.keys) ?StateKeys.inputOf(key)]..sort();

  /// The [inputs] now, and again when one comes or goes.
  Stream<List<int>> get watchInputs =>
      nowAndLater(() => inputs, _inputChanges.stream);

  /// What the console itself has for what [command] sets, or null when it did
  /// not say.
  Object? settingFor(Command command) {
    final value = _said[_keyOf(command)];
    return value == null ? null : settingOf(command, value);
  }

  /// Everything the console has. What is not in [state] is gone.
  void replace(Map<String, StateValue> state) => patch({
    for (final key in _said.keys)
      if (!state.containsKey(key)) key: null,
    ...state,
  });

  /// The new value of each changed key, null for one that is gone.
  void patch(Map<String, StateValue?> state) {
    var inputsChanged = false;
    for (final MapEntry(:key, :value) in state.entries) {
      if (StateKeys.inputOf(key) != null &&
          _said.containsKey(key) != (value != null)) {
        inputsChanged = true;
      }
      if (value == null) {
        _said.remove(key);
      } else {
        _said[key] = value;
      }
    }
    _changes.add(state.keys.toSet());
    if (inputsChanged) _inputChanges.add(null);
  }

  /// [finger] sets its control to [command].
  void hold(Object finger, Command command) {
    // Removed first: of two fingers on one control, the last to move counts.
    _held
      ..remove(finger)
      ..[finger] = command;
    _touched(command);
  }

  /// The control [finger] holds is the console's again.
  void letGo(Object finger) {
    if (_held.remove(finger) case final command?) _touched(command);
  }

  void _touched(Command command) {
    if (_keyOf(command) case final key?) _changes.add({key});
  }

  /// Nobody hears of a change any more.
  void close() {
    unawaited(_changes.close());
    unawaited(_inputChanges.close());
  }

  /// The key whose value holds what [command] sets.
  String? _keyOf(Command command) => switch (command) {
    SetTrackLevel(:final channel) ||
    SetTrackPan(:final channel) ||
    SetTrackMute(:final channel) ||
    SetInputRecords(:final channel) => StateKeys.track(channel),
    SetInputLevel(:final input) ||
    SetInputPan(:final input) ||
    SetInputMute(:final input) ||
    SetInputHeard(:final input) => StateKeys.input(input),
    SetMonitorThrough() || SetTrackSolo() => StateKeys.listen,
    SetOutputLevel(:final output) ||
    SetOutputPan(:final output) ||
    SetOutputMute(:final output) ||
    SetOutputMono(:final output) => StateKeys.output(output),
    SetBackingLevel() || SetBackingPan() => StateKeys.backing,
    SetClickPan() => StateKeys.clickPan,
    SetFadeTime() || SetFadeUnit() => StateKeys.fade,
    SetTrackReversed() => StateKeys.directions,
    SetTempo() || SetSignature() => StateKeys.transport,
    SetClickMode() || SetClickLevel() || SetRecordTiming() => StateKeys.click,
    SetTrackTiming() ||
    SetTakeStart() ||
    SetSecondPress() ||
    SetLoopLength() ||
    SetLayerFade() => StateKeys.recording,
    SetTrackStart() ||
    SetTrackStop() ||
    SetStopInTracks() ||
    SetPlaysOnce() ||
    SetFollowsTempo() ||
    SetPitchMode() ||
    SetQuantize() => StateKeys.playback,
    SetLoopMode() => StateKeys.rig,
    SetTimingSource() || SetRhythmTrack() => StateKeys.loopModes,
    SetKitSound() => StateKeys.instruments,
    SetKnob(:final chain, :final slot) => _knobsOf(chain, slot),
    // What they change is no value of its own. Each by its name, so that a new
    // command has to say where its value is.
    SetPlaysIn() ||
    ScaleLoopBars() ||
    RenameSpot() ||
    SetTrails() ||
    SetFootswitch() ||
    Play() ||
    Stop() ||
    HitPad() ||
    AddKit() ||
    SetPedalOn() ||
    AddPedal() ||
    RemovePedal() ||
    MovePedal() ||
    SwapPedal() ||
    CopyPedal() ||
    ResetPedal() ||
    SetPedalOnBeat() ||
    LoadSound() ||
    SaveSound() ||
    RenameSound() ||
    DeleteSound() ||
    SetEffectsOn() ||
    UndoEdit() ||
    OpenSession() ||
    UnknownCommand() => null,
  };

  /// A command names a pedal by its chain, and the settings are kept by the
  /// spot whose board shows it. Only the board says which chains are on it.
  String? _knobsOf(String chain, String slot) {
    for (final MapEntry(:key, :value) in _said.entries) {
      if (value is BoardInfo &&
          value.runs.any(
            (run) => run.pedals.any(
              (pedal) => pedal.chain == chain && pedal.slot == slot,
            ),
          )) {
        return StateKeys.knobs(key.substring(StateKeys.boardPrefix.length));
      }
    }
    return null;
  }
}

/// What [read] gives now, and again at each of [changes].
Stream<T> nowAndLater<T>(T Function() read, Stream<void> changes) =>
    Stream.multi((listener) {
      listener.add(read());
      final subscription = changes.listen(
        (_) => listener.add(read()),
        onDone: listener.close,
      );
      listener.onCancel = subscription.cancel;
    });
