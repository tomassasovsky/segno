import 'dart:async';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_link_client/testing.dart';
import 'package:console_repository/console_repository.dart';
import 'package:discovery_client/testing.dart';
import 'package:document_store_client/testing.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:token_store_client/testing.dart';

/// Where the console of a [Rig] listens.
const home = ConsoleAddress('segno.local', kCompanionPort);

/// How far a [ScriptedConsole]'s clock is ahead of the app's, in µs.
const ahead = 5000000;

/// Runs [body] in fake time, and fails when the repository leaves a timer.
void inFakeTime(void Function(Rig rig) body) => fakeAsync((async) {
  final rig = Rig(async);
  body(rig);
  unawaited(rig.app.close());
  async.elapse(Duration.zero);
  expect(async.pendingTimers, isEmpty);
});

/// An app, the network it is on, and a console at [home] that it knows.
class Rig {
  new(this.async) {
    network.consoles[home] = console;
  }

  final FakeAsync async;
  late final ScriptedNetwork network = ScriptedNetwork(this);
  late final ScriptedConsole console = ScriptedConsole(this);
  final FakeDiscoveryClient discovery = FakeDiscoveryClient();
  final FakeTokenStore tokens = FakeTokenStore(tokens: {'console-1': 'secret'});
  final FakeDocumentStore documents = FakeDocumentStore()
    ..documents['consoles'] =
        '{"consoles": [{"id": "console-1", "name": "Segno", '
        '"host": "segno.local", "port": 7346}]}';

  /// The app's repository. A test that starts it anew gives another one.
  late ConsoleRepository app = newApp();

  /// What the app told the player.
  final List<CommandReason> refusals = [];

  /// The status of each state, without repeats.
  final List<ConsoleLinkStatus> statuses = [];

  int get now => async.elapsed.inMicroseconds;

  ConsoleRepository newApp() {
    final app = ConsoleRepository(
      link: network,
      discovery: discovery,
      tokens: tokens,
      documents: documents,
      version: '0.1.0',
      language: () => 'es',
      now: () => now,
    );
    app.refusals.listen(refusals.add);
    app.states.listen((state) {
      if (statuses.lastOrNull != state.link) statuses.add(state.link);
    });
    return app;
  }

  void wait(int milliseconds) =>
      async.elapse(Duration(milliseconds: milliseconds));

  /// Starts the app and waits until it is linked.
  void link() {
    unawaited(app.load());
    wait(400);
    expect(app.state.link, ConsoleLinkStatus.online);
  }

  /// What [future] gave so far.
  T? resultOf<T>(Future<T> future) {
    T? result;
    unawaited(future.then((value) => result = value));
    async.flushMicrotasks();
    return result;
  }
}

/// The consoles that answer, by their address.
class ScriptedNetwork implements ConsoleLinkClient {
  new(this.rig);

  final Rig rig;
  final Map<ConsoleAddress, ScriptedConsole> consoles = {};

  /// When each question went to a console or to nobody, in ms.
  final List<int> asked = [];

  /// What each link was opened with.
  final List<ConsoleAccess> accesses = [];

  /// Holds the next [hello] back until it completes.
  Completer<void>? stall;

  /// Holds the next [pair] back until it completes.
  Completer<void>? stallPair;

  /// Holds the next [open] back until it completes.
  Completer<void>? stallOpen;

  ScriptedConsole _at(ConsoleAddress address) =>
      consoles[address] ?? (throw const NoConsole());

  @override
  Future<FromConsole<HelloReply>> hello(ConsoleAddress address) async {
    asked.add(rig.now ~/ 1000);
    final waiting = stall;
    stall = null;
    await waiting?.future;
    final console = _at(address);
    return (consoleId: console.id, reply: console.hello);
  }

  @override
  Future<FromConsole<PairAccepted>> pair(
    ConsoleAddress address, {
    required String code,
    required String deviceName,
    required String installId,
  }) async {
    final waiting = stallPair;
    stallPair = null;
    await waiting?.future;
    final console = _at(address);
    if (code != '123456') throw const WrongCode();
    console
      ..deviceName = deviceName
      ..token = 'token of $installId';
    return (
      consoleId: console.id,
      reply: PairAccepted(
        consoleName: console.name,
        deviceId: 'device-1',
        token: console.token,
      ),
    );
  }

  @override
  Future<ConsoleLink> open(
    ConsoleAccess access, {
    required ClientHello hello,
  }) async {
    accesses.add(access);
    final waiting = stallOpen;
    stallOpen = null;
    await waiting?.future;
    return _at(access.address)._open(access, hello);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A console that welcomes the app and answers its clock, and leaves every
/// command to the test.
class ScriptedConsole {
  new(this.rig, {this.id = 'console-1', this.name = 'Segno'});

  final Rig rig;
  final String id;
  String name;
  String token = 'secret';
  String? deviceName;
  int protocol = kCompanionProtocolVersion;
  String boot = 'boot-1';
  int revision = 1;
  Map<String, StateValue> state = {
    StateKeys.transport: transportOf(),
    StateKeys.track(0): trackOf(),
  };

  /// What opening a link fails with.
  LinkException? refusal;

  /// Whether it says welcome and its state to a new link.
  bool greets = true;

  /// Whether it answers the app's clock, [delay] ms after the question.
  bool answersClock = true;
  int delay = 10;

  final List<ScriptedLink> links = [];

  ScriptedLink get link => links.last;

  HelloReply get hello =>
      HelloReply(consoleName: name, pairing: false, protocol: protocol);

  /// The commands of the newest link.
  List<Do> get commands => [...link.sent.whereType<Do>()];

  ConsoleLink _open(ConsoleAccess access, ClientHello hello) {
    if (refusal case final refusal?) throw refusal;
    if (access.token != token) throw const UnknownDevice();
    final link = ScriptedLink(this)..send(hello);
    links.add(link);
    if (greets) {
      link
        ..say(Welcome(consoleName: name, boot: boot))
        ..say(Snapshot(revision: revision, state: {...state}));
    }
    return link;
  }

  /// Changes its state, and tells the app.
  void patch(Map<String, StateValue?> changes, {int? revision}) {
    this.revision = revision ?? this.revision;
    for (final MapEntry(:key, :value) in changes.entries) {
      value == null ? state.remove(key) : state[key] = value;
    }
    link.say(Patch(revision: this.revision, state: changes));
  }

  /// Answers [command], or the newest one.
  void answer(CommandAnswer answer, {Do? command}) {
    link.say(Result(id: (command ?? commands.last).id, answer: answer));
    rig.async.flushMicrotasks();
  }
}

/// A link with a [ScriptedConsole].
class ScriptedLink extends FakeConsoleLink {
  new(this._console);

  final ScriptedConsole _console;

  final Set<Timer> _replies = {};

  @override
  void send(ClientMessage message) {
    super.send(message);
    if (message is! ClockAsk || !_console.answersClock) return;
    final delay = Duration(milliseconds: _console.delay);
    late final Timer reply;
    reply = Timer(delay, () {
      _replies.remove(reply);
      final there = _console.rig.now - delay.inMicroseconds ~/ 2 + ahead;
      say(ClockReply(t1: message.t1, t2: there, t3: there));
    });
    _replies.add(reply);
  }

  @override
  void end([LinkEnd how = const LinkEnd()]) {
    for (final reply in _replies) {
      reply.cancel();
    }
    super.end(how);
  }
}

TrackInfo trackOf({
  double gain = 1,
  double pan = 0,
  bool muted = false,
  bool parked = false,
  TrackState state = TrackState.playing,
  List<int> inputs = const [],
}) => TrackInfo(
  name: 'Bass',
  state: state,
  gain: gain,
  pan: pan,
  muted: muted,
  parked: parked,
  inputs: inputs,
  locked: false,
  looks: const [],
);

InputInfo inputOf({
  double gain = 1,
  double pan = 0,
  bool muted = false,
  InputHeard heard = InputHeard.on,
}) => InputInfo(
  name: 'Voice',
  source: InputSource.mic,
  pair: false,
  gain: gain,
  pan: pan,
  muted: muted,
  heard: heard,
  looks: const [],
);

/// The times of Fade.
FadeInfo fadeOf({
  FadeUnit unit = FadeUnit.loops,
  double time = 1,
  Map<int, double> own = const {},
}) => FadeInfo(unit: unit, time: time, own: own);

/// Two tracks, the second [reversed] or not.
DirectionsInfo directionsOf({bool reversed = false}) => DirectionsInfo([
  const TrackDirection(reversed: false, canTurn: true),
  TrackDirection(reversed: reversed, canTurn: true),
]);

/// The second of two tracks as given, and the first as any.
ListenInfo listenOf({
  bool solo = false,
  MonitorThrough through = MonitorThrough.off,
}) => ListenInfo([
  const TrackListen(solo: false, through: MonitorThrough.off),
  TrackListen(solo: solo, through: through),
]);

TransportInfo transportOf({
  double bpm = 100,
  int numerator = 4,
  int denominator = 4,
}) => TransportInfo(
  playing: true,
  canPlay: false,
  canStop: true,
  bpm: bpm,
  numerator: numerator,
  denominator: denominator,
  loopBars: 4,
  countingIn: false,
  tempoLocked: false,
  externalClock: false,
  signatureLocked: false,
);

OutputMixInfo outputOf({
  double gain = 1,
  double pan = 0,
  bool muted = false,
  bool mono = false,
}) => OutputMixInfo(gain: gain, pan: pan, muted: muted, mono: mono);

ClickInfo clickOf({
  ClickMode mode = ClickMode.off,
  double gain = 1,
  RecordTiming timing = RecordTiming.immediately,
}) => ClickInfo(mode: mode, gain: gain, timing: timing);

RecordingInfo recordingOf({
  Map<int, RecordTiming> ownTimings = const {},
  int countIn = 0,
  bool onSound = false,
  bool overdubs = false,
  int bars = 0,
  Map<int, int> ownBars = const {},
  int fade = 0,
  Map<int, int> ownFades = const {},
}) => RecordingInfo(
  ownTimings: ownTimings,
  countIn: countIn,
  onSound: onSound,
  overdubs: overdubs,
  bars: bars,
  ownBars: ownBars,
  end: FirstLoopEnd.byPress,
  fade: fade,
  ownFades: ownFades,
);

PlaybackInfo playbackOf({
  TrackStart start = TrackStart.immediate,
  TrackStop stop = TrackStop.now,
  StopInTracks stopInTracks = StopInTracks.mute,
  bool once = false,
  Map<int, bool> ownOnce = const {},
  bool follows = true,
  Map<int, bool> ownFollows = const {},
  PitchMode pitch = PitchMode.unchanged,
  Map<int, PitchMode> ownPitches = const {},
  LoopQuantize quantize = LoopQuantize.off,
  Map<int, LoopQuantize> ownQuantizes = const {},
}) => PlaybackInfo(
  start: start,
  stop: stop,
  stopInTracks: stopInTracks,
  once: once,
  ownOnce: ownOnce,
  follows: follows,
  ownFollows: ownFollows,
  pitch: pitch,
  ownPitches: ownPitches,
  quantize: quantize,
  ownQuantizes: ownQuantizes,
);

LoopModesInfo modesOf({int? source, Set<int> rhythm = const {}}) =>
    LoopModesInfo(
      switches: const {},
      lengths: const {},
      source: source,
      sources: const {},
      rhythm: rhythm,
    );

RigInfo rigIn(LooperMode mode) => RigInfo(
  running: true,
  starting: false,
  mode: mode,
  takeArmed: false,
  busy: false,
  trackCount: 1,
);

InstrumentsInfo kitsOf(String sound) => InstrumentsInfo(
  kits: [
    KitInfo(id: 'kit-1', input: 32, name: 'Kit', sound: sound, pads: const []),
  ],
  sounds: const [],
  canAdd: true,
);

/// The board of track 0: a pedal of its own, and one of what it recorded.
final boardOfTrack = BoardInfo(
  sound: const BoardSound(changed: false),
  runs: [
    BoardRun(
      chains: const ['loop:0:0', 'track:0'],
      pedals: [
        for (final (slot, chain) in [('a', 'loop:0:0'), ('b', 'track:0')])
          PedalInfo(
            slot: slot,
            chain: chain,
            look: 'delay',
            name: 'Delay',
            plugin: false,
            controls: const [],
          ),
      ],
    ),
  ],
);

KnobsInfo knobsOf(double setting, {String text = '300 ms'}) => KnobsInfo({
  'a': PedalSettings(
    on: true,
    values: {0: KnobValue(setting, text), 1: const KnobValue(0.5, '50 %')},
  ),
  'b': const PedalSettings(on: true, values: {0: KnobValue(0.1, '10 %')}),
});

/// The peaks of a picture, all of them [level].
Uint8List pictureOf(int level) => Uint8List(kPeakCount)..fillRange(0, 9, level);
