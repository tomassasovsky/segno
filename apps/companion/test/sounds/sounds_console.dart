import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';

import '../mix/mix_console.dart' show MixClock;
import '../outputs/routing.dart';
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

  final MixClock _loops = MixClock();

  @override
  MixClock get clock => _loops;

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

  /// It has more controls than any dialog shows at once.
  static final PedalInfo harmonizer = PedalInfo(
    slot: 'h',
    chain: 'input:0',
    look: 'Harmonizer',
    name: 'Harmonizer',
    plugin: false,
    controls: [
      for (var index = 0; index < 31; index++)
        PedalControl(
          index: index,
          label: 'Control $index',
          rest: .5,
          face: index < 4,
        ),
    ],
  );

  /// Two sounds share a name, and the last pedal is newer than this app.
  static const ShelfInfo shelfInfo = ShelfInfo(
    groups: [
      PedalGroup(
        name: 'Drive',
        pedals: [
          PedalChoice(look: 'Overdrive', name: 'Overdrive'),
          PedalChoice(look: 'Amp', name: 'Amp'),
        ],
      ),
      PedalGroup(
        name: 'Tone',
        pedals: [PedalChoice(look: 'Prism', name: 'Prism')],
      ),
    ],
    families: [
      SoundFamily(
        name: 'Studio',
        sounds: [
          SoundInfo(id: 'studio-double', name: 'Double', looks: []),
          SoundInfo(id: 'studio-bass', name: 'Bass DI', looks: []),
        ],
      ),
      SoundFamily(
        name: 'Vocal',
        sounds: [
          SoundInfo(
            id: 'vocal-double',
            name: 'Double',
            looks: [LookInfo(look: 'Reverb', on: true)],
          ),
          SoundInfo(id: 'vocal-long', name: 'Long Reverb', looks: []),
        ],
      ),
      SoundFamily(
        name: 'Guitar',
        sounds: [SoundInfo(id: 'guitar-lead', name: 'Lead Wet', looks: [])],
      ),
    ],
    saved: [SoundInfo(id: 'mine-1', name: 'My voice', looks: [])],
  );

  final StreamController<List<int>> _ids = StreamController.broadcast();
  final StreamController<LiveLevels> _levels = StreamController.broadcast();
  List<int> _inputs = [0, 1];

  /// The boards that were asked for, in order.
  final List<String?> shown = [];

  /// What was sent with a way back.
  final List<({Command to, Command back})> edits = [];

  /// The answers to [edits], for a test to give. Each is there at once when
  /// this is null.
  List<Completer<CommandAnswer>>? answers;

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
    final waiting = answers;
    if (waiting == null) return const CommandAnswer.ok();
    waiting.add(Completer());
    return await waiting.last.future;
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
    bool muted = false,
    bool parked = false,
  }) => say(
    StateKeys.track(channel),
    TrackInfo(
      name: 'Track ${channel + 1}',
      state: state,
      gain: gain,
      pan: 0,
      muted: muted,
      parked: parked,
      inputs: inputs,
      locked: false,
      looks: const [],
    ),
  );

  /// Main and Monitor, the boards of both, and that of all tracks.
  void sharedBoards() {
    route();
    [0, 1].forEach(output);
    say(
      StateKeys.sharedBoards,
      const SharedBoardsInfo({
        'allTracks': [LookInfo(look: 'Reverb', on: true)],
        'output:0': [],
        'output:1': [],
      }),
    );
    for (final spot in ['allTracks', 'output:0', 'output:1']) {
      board(spot, [
        BoardRun(chains: [spot], pedals: const []),
      ]);
      knobs(spot, on: {});
    }
  }

  void output(
    int id, {
    double gain = 1,
    double pan = 0,
    bool muted = false,
    bool mono = false,
  }) => say(
    StateKeys.output(id),
    OutputMixInfo(gain: gain, pan: pan, muted: muted, mono: mono),
  );

  /// What the dialog with more sets. The tracks [empty] hold no loop.
  void spotSettings({
    FadeUnit unit = FadeUnit.loops,
    double time = 1,
    Map<int, double> own = const {},
    Set<int> reversed = const {},
    Set<int> empty = const {},
    Map<String, Trails> trails = const {},
  }) {
    say(StateKeys.fade, FadeInfo(unit: unit, time: time, own: own));
    say(
      StateKeys.directions,
      DirectionsInfo([
        for (var channel = 0; channel < 8; channel++)
          TrackDirection(
            reversed: reversed.contains(channel),
            canTurn: !empty.contains(channel),
          ),
      ]),
    );
    say(StateKeys.trails, TrailsInfo(trails));
  }

  /// The footswitches, with what was put on them by their ids. With [ctrl]
  /// there is one on CTRL 1, which is plugged in when it says so.
  void footswitches({
    Map<String, FootswitchTurn> turns = const {},
    bool? ctrl,
  }) => say(
    StateKeys.footswitches,
    FootswitchesInfo([
      for (final (id, name, plugged) in [
        for (var index = 0; index < 8; index++)
          ('console:$index', '${index + 1}', true),
        ('console:8', 'Clear', true),
        if (ctrl != null) ('ctrl1:0', 'CTRL 1', ctrl),
      ])
        FootswitchInfo(
          id: id,
          name: name,
          plugged: plugged,
          turns: [?turns[id]],
        ),
    ]),
  );

  void shelf([ShelfInfo info = shelfInfo]) => say(StateKeys.shelf, info);

  void board(
    String spot,
    List<BoardRun> runs, {
    String? sound,
    String? soundId,
  }) => say(
    StateKeys.board(spot),
    BoardInfo(
      sound: BoardSound(id: soundId, name: sound, changed: false),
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

  /// The first input with only the [harmonizer], every control in the middle.
  void harmonies({double first = .5}) {
    board('input:0', [
      BoardRun(input: 0, chains: const ['input:0'], pedals: [harmonizer]),
    ]);
    say(
      StateKeys.knobs('input:0'),
      KnobsInfo({
        'h': PedalSettings(
          on: true,
          values: {
            for (final PedalControl(:index) in harmonizer.controls)
              index: KnobValue(index == 0 ? first : .5, '0.0 dB'),
          },
        ),
      }),
    );
  }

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
