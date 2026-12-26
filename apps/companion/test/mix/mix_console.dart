import 'dart:async';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';

import '../playing/scripted_console.dart';

/// A [ScriptedConsole] with everything the mixer shows. A control under a
/// finger has the finger's value, as in the real repository.
class MixConsole extends ScriptedConsole {
  final MixClock _mixClock = MixClock();

  @override
  MixClock get clock => _mixClock;

  final StreamController<List<int>> _inputs = StreamController.broadcast();
  List<int> _ids = const [];

  /// The changes with a way back, besides [sent].
  final List<({Command command, Command back})> edits = [];

  @override
  Stream<List<int>> get inputs => Stream.multi((listener) {
    listener
      ..add(_ids)
      ..onCancel = _inputs.stream.listen(listener.add).cancel;
  });

  @override
  Future<CommandAnswer> edit(Command command, {required Command back}) {
    edits.add((command: command, back: back));
    return send(command);
  }

  @override
  ControlHold hold({required Command back}) {
    final hold = _MirroredHold(this, back);
    holds.add(hold);
    return hold;
  }

  /// The inputs called [names], by their ids.
  void nameInputs(Map<int, String> names) {
    for (final MapEntry(key: id, value: name) in names.entries) {
      say(
        StateKeys.input(id),
        InputInfo(
          name: name,
          source: InputSource.unknown,
          pair: false,
          gain: 1,
          pan: 0,
          muted: false,
          heard: InputHeard.on,
          looks: const [],
        ),
      );
    }
    _inputs.add(_ids = names.keys.toList());
  }

  TrackInfo trackAt(int channel) => value(StateKeys.track(channel))!;

  void mixTrack(
    int channel, {
    String? name,
    TrackState state = TrackState.playing,
    double gain = 1,
    double pan = 0,
    bool muted = false,
    bool parked = false,
    List<int> inputs = const [],
    List<LookInfo> looks = const [],
  }) => say(
    StateKeys.track(channel),
    TrackInfo(
      name: name ?? 'Track ${channel + 1}',
      state: state,
      gain: gain,
      pan: pan,
      muted: muted,
      parked: parked,
      inputs: inputs,
      locked: false,
      looks: looks,
    ),
  );
}

class _MirroredHold extends ScriptedHold {
  new(this._console, super.back);

  final MixConsole _console;

  @override
  void turn(Command command) {
    super.turn(command);
    switch (command) {
      case SetTrackLevel(:final channel, :final gain):
        _console._set(channel, gain: gain);
      case SetTrackPan(:final channel, :final pan):
        _console._set(channel, pan: pan);
      default:
    }
  }
}

extension on MixConsole {
  void _set(int channel, {double? gain, double? pan}) {
    final track = trackAt(channel);
    mixTrack(
      channel,
      name: track.name,
      state: track.state,
      gain: gain ?? track.gain,
      pan: pan ?? track.pan,
    );
  }
}

class MixClock extends ScriptedClock {
  final Map<int, LoopAnchor> loops = {};
  final Map<int, Uint8List> pictures = {};

  @override
  LoopAnchor? track(int channel) => loops[channel];

  @override
  Uint8List? picture(int channel) => pictures[channel];

  /// Says that [loops] or [pictures] changed.
  void tell() => anchor(loop);
}
