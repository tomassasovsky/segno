import 'dart:async';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:mocktail/mocktail.dart';

/// A [ConsoleRepository] that says what a test lets it say. The pretend
/// console never records and never holds a tempo.
class ScriptedConsole extends Mock implements ConsoleRepository {
  new() {
    registerFallbackValue(const Play());
    when(() => send(any())).thenAnswer((call) {
      final command = call.positionalArguments.single as Command;
      sent.add(command);
      return Future.syncValue(answer(command));
    });
    when(undo).thenAnswer((_) async => undos++);
  }

  final Map<String, StateValue> _values = {};
  final StreamController<String> _changes = StreamController.broadcast();
  final StreamController<ConsoleState> _states = StreamController.broadcast();
  final StreamController<int> _depths = StreamController.broadcast();

  /// What was sent, and what the holds turned.
  final List<Command> sent = [];
  final List<ScriptedHold> holds = [];

  /// What was changed with a step back, and the step.
  final List<(Command, Command)> edited = [];
  int undos = 0;

  /// The tracks that were to mute, or to come in.
  final List<int> muteSwitches = [];

  /// What the console says to a command.
  CommandAnswer Function(Command command) answer = (_) =>
      const CommandAnswer.ok();

  @override
  ConsoleState state = const ConsoleState(link: ConsoleLinkStatus.online);

  @override
  Stream<ConsoleState> get states => _states.stream;

  @override
  final ScriptedClock clock = ScriptedClock();

  @override
  Stream<int> get undoDepth => _depths.stream;

  @override
  T? value<T extends StateValue>(String key) => _values[key] as T?;

  @override
  Stream<T?> watchValue<T extends StateValue>(String key) =>
      Stream.multi((listener) {
        listener
          ..add(value<T>(key))
          ..onCancel = _changes.stream
              .where((changed) => changed == key)
              .listen((_) => listener.add(value<T>(key)))
              .cancel;
      });

  @override
  Future<void> switchTrackMute(int channel) async => muteSwitches.add(channel);

  @override
  Future<CommandAnswer> edit(Command command, {required Command back}) {
    edited.add((command, back));
    return Future.syncValue(answer(command));
  }

  @override
  ControlHold hold({required Command back, bool isTaps = false}) {
    final hold = ScriptedHold(back, isTaps: isTaps);
    holds.add(hold);
    return hold;
  }

  void say(String key, StateValue value) {
    _values[key] = value;
    _changes.add(key);
  }

  void link(ConsoleLinkStatus link) =>
      _states.add(state = ConsoleState(link: link));

  void steps(int depth) => _depths.add(depth);

  /// The sessions of [names], with [current] open.
  void sessions(
    Map<String, String> names, {
    String? current,
    SessionsStatus status = SessionsStatus.idle,
  }) => say(
    StateKeys.sessions,
    SessionsInfo(
      status: status,
      current: current,
      currentName: names[current],
      items: [
        for (final MapEntry(key: id, value: name) in names.entries)
          session(id, name),
      ],
    ),
  );

  void rig({
    bool running = true,
    bool takeArmed = false,
    bool busy = false,
    LooperMode mode = LooperMode.multi,
  }) => say(
    StateKeys.rig,
    RigInfo(
      running: running,
      starting: false,
      mode: mode,
      takeArmed: takeArmed,
      busy: busy,
      trackCount: 8,
    ),
  );

  /// Which of the eight tracks play alone, and where what they record goes.
  void listen({
    Set<int> solo = const {},
    Map<int, MonitorThrough> through = const {},
  }) => say(
    StateKeys.listen,
    ListenInfo([
      for (var channel = 0; channel < 8; channel++)
        TrackListen(
          solo: solo.contains(channel),
          through: through[channel] ?? MonitorThrough.off,
        ),
    ]),
  );

  void transport({
    bool playing = true,
    bool? canPlay,
    bool? canStop,
    double bpm = 96,
    int loopBars = 4,
    bool tempoLocked = false,
    bool externalClock = false,
    bool signatureLocked = true,
    bool canHalve = false,
    bool canDouble = false,
  }) => say(
    StateKeys.transport,
    TransportInfo(
      playing: playing,
      canPlay: canPlay ?? !playing,
      canStop: canStop ?? playing,
      bpm: bpm,
      numerator: 4,
      denominator: 4,
      loopBars: loopBars,
      countingIn: false,
      tempoLocked: tempoLocked,
      externalClock: externalClock,
      signatureLocked: signatureLocked,
      canHalve: canHalve,
      canDouble: canDouble,
    ),
  );

  void track(int channel, TrackState state) => say(
    StateKeys.track(channel),
    TrackInfo(
      name: 'Bass',
      state: state,
      gain: 1,
      pan: 0,
      muted: false,
      parked: false,
      inputs: const [],
      locked: false,
      looks: const [],
    ),
  );
}

SessionItem session(String id, String name) => SessionItem(
  id: id,
  name: name,
  tracks: 4,
  bpm: 96,
  numerator: 4,
  denominator: 4,
);

class ScriptedHold implements ControlHold {
  new(this.back, {this.isTaps = false});

  final Command back;

  /// Whether Undo ends it, and takes it back.
  final bool isTaps;
  final List<Command> turned = [];
  bool released = false;

  @override
  bool ended = false;

  @override
  void turn(Command command) => turned.add(command);

  @override
  Future<CommandAnswer?> release() async {
    released = true;
    return const CommandAnswer.ok();
  }
}

class ScriptedClock implements ConsoleClock {
  final StreamController<void> _changes = StreamController.broadcast();

  @override
  int now = 0;

  @override
  LoopAnchor? loop;

  @override
  ({String boot, int revision})? epoch;

  @override
  LinkDelay? get delay => null;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  LoopAnchor? track(int channel) => null;

  @override
  Uint8List? picture(int channel) => null;

  /// The console loads its session number [revision] since it started.
  void session(int revision) {
    epoch = (boot: 'boot', revision: revision);
    _changes.add(null);
  }

  void anchor(LoopAnchor? anchor) {
    loop = anchor;
    _changes.add(null);
  }
}
