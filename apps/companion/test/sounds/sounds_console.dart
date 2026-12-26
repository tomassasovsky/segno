import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';

import '../playing/scripted_console.dart';

/// A [ScriptedConsole] with two inputs, eight tracks and their boards.
class SoundsConsole extends ScriptedConsole {
  new() {
    rig();
    transport(playing: false);
    input(0, name: 'Vocal mic', gain: .5);
    input(1, name: 'Guitar', source: InputSource.guitar);
    for (var channel = 0; channel < 8; channel++) {
      rigTrack(channel);
    }
    rigTrack(2, inputs: [0]);
    board('input:0', [
      const BoardRun(input: 0, chains: ['input:0'], pedals: [reverb, delay]),
    ]);
    knobs('input:0', on: {'r': true, 'd': false});
  }

  /// Its main control is the second one.
  static const PedalInfo reverb = PedalInfo(
    slot: 'r',
    chain: 'input:0',
    look: 'Reverb',
    name: 'Reverb',
    plugin: false,
    controls: [
      PedalControl(index: 0, label: 'Decay', rest: .3, face: true),
      PedalControl(index: 4, label: 'Mix', rest: .2, face: true),
    ],
  );

  /// A control with choices is the only one it has.
  static const PedalInfo delay = PedalInfo(
    slot: 'd',
    chain: 'input:0',
    look: 'Delay',
    name: 'Delay',
    plugin: false,
    controls: [
      PedalControl(
        index: 0,
        label: 'Type',
        rest: 0,
        face: true,
        choices: ['Tape', 'Digital', 'Dub'],
      ),
    ],
  );

  static const PedalInfo plugin = PedalInfo(
    slot: 'p',
    chain: 'track:0',
    look: 'Plugin',
    name: 'Tape Machine',
    plugin: true,
    controls: [],
  );

  final StreamController<List<int>> _ids = StreamController.broadcast();
  final StreamController<LiveLevels> _levels = StreamController.broadcast();
  List<int> _inputs = [0, 1];

  /// The boards that were asked for, in order.
  final List<String?> shown = [];

  /// What was sent with a way back.
  final List<({Command to, Command back})> edits = [];

  @override
  Stream<List<int>> get inputs => Stream.multi((listener) {
    listener
      ..add(_inputs)
      ..onCancel = _ids.stream.listen(listener.add).cancel;
  });

  @override
  Stream<LiveLevels> get levels => _levels.stream;

  @override
  void showBoard(String? board) => shown.add(board);

  @override
  Future<CommandAnswer> edit(Command command, {required Command back}) async {
    edits.add((to: command, back: back));
    return const CommandAnswer.ok();
  }

  /// Plugs in exactly the inputs [ids].
  void plugIn(List<int> ids) => _ids.add(_inputs = ids);

  void loud(LiveLevels levels) => _levels.add(levels);

  void input(
    int id, {
    required String name,
    InputSource source = InputSource.mic,
    double gain = 1,
    double pan = 0,
    bool muted = false,
    InputHeard heard = InputHeard.on,
  }) => say(
    StateKeys.input(id),
    InputInfo(
      name: name,
      source: source,
      pair: false,
      gain: gain,
      pan: pan,
      muted: muted,
      heard: heard,
      looks: const [
        LookInfo(look: 'Reverb', on: true),
        LookInfo(look: 'Plugin', on: false),
      ],
    ),
  );

  void rigTrack(
    int channel, {
    List<int> inputs = const [],
    double gain = 1,
    TrackState state = TrackState.playing,
  }) => say(
    StateKeys.track(channel),
    TrackInfo(
      name: 'Track ${channel + 1}',
      state: state,
      gain: gain,
      pan: 0,
      muted: false,
      parked: false,
      inputs: inputs,
      locked: false,
      looks: const [],
    ),
  );

  void board(String spot, List<BoardRun> runs, {String? sound}) => say(
    StateKeys.board(spot),
    BoardInfo(
      sound: BoardSound(name: sound, changed: false),
      runs: runs,
    ),
  );

  void knobs(String spot, {required Map<String, bool> on}) => say(
    StateKeys.knobs(spot),
    KnobsInfo({
      for (final MapEntry(key: slot, value: on) in on.entries)
        slot: PedalSettings(
          on: on,
          values: const {0: KnobValue(.5, '2.1 s'), 4: KnobValue(.25, '25%')},
        ),
    }),
  );

  /// Track 1 with a cable from each input: the reverb is on that of the
  /// first, the delay on that of the second, and [shared] is for both.
  void twoCables({List<PedalInfo> shared = const [plugin]}) {
    rigTrack(0, inputs: [0, 1]);
    board('track:0', [
      const BoardRun(input: 0, chains: ['loop:0:0'], pedals: [reverb]),
      const BoardRun(input: 1, chains: ['loop:0:1'], pedals: [delay]),
      BoardRun(chains: const ['track:0'], pedals: shared),
    ]);
    knobs('track:0', on: {'r': true, 'd': true, 'p': true});
  }
}
