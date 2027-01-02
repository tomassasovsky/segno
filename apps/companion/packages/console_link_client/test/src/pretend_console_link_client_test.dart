import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

const _access = ConsoleAccess(
  address: ConsoleAddress.pretend,
  consoleId: 'pretend',
  token: 'secret-token',
);
const _paperLanterns = 's-20261120-200000';
const _nightBus = 's-20261121-200000';
const _newIdea = 's-20261125-200000';
const _voice = 'track:4';
const _reverb = 'track:4-1';

/// An app at the other end of the link. It keeps the state as the protocol
/// says, and checks the order of all that the console says.
class _App {
  new(this._time) {
    client = PretendConsoleLinkClient(now: () => now);
  }

  final FakeAsync _time;
  late final PretendConsoleLinkClient client;
  late ConsoleLink link;
  // What the last link said.
  List<ServerMessage> heard = [];
  Map<String, StateValue> state = {};
  int revision = 0;
  LinkEnd? ended;
  int _lastId = 0;
  int? _patchedAt;

  int get now => _time.elapsed.inMicroseconds;

  void open({String language = 'en', Watch? watch}) {
    final mine = heard = [];
    state = {};
    _patchedAt = null;
    ended = null;
    unawaited(
      client
          .open(
            _access,
            hello: ClientHello(app: '0.1.0', language: language),
          )
          .then((opened) {
            link = opened
              ..messages.listen((message) {
                identical(heard, mine) ? _hear(message) : mine.add(message);
              });
            unawaited(
              opened.done.then((how) {
                if (identical(heard, mine)) ended = how;
              }),
            );
          }),
    );
    elapse();
    if (watch != null) this.watch(watch);
  }

  void watch(Watch watch) {
    link.send(watch);
    elapse();
  }

  void elapse([int milliseconds = 40]) =>
      _time.elapse(Duration(milliseconds: milliseconds));

  int send(Command command, {int age = 0, int? revision}) {
    final id = ++_lastId;
    link.send(
      Do(
        id: id,
        revision: revision ?? this.revision,
        at: now - age * 1000,
        command: command,
      ),
    );
    return id;
  }

  List<T> of<T extends ServerMessage>() => heard.whereType<T>().toList();

  CommandAnswer answerOf(int id) =>
      of<Result>().singleWhere((result) => result.id == id).answer;

  CommandAnswer run(Command command, {int age = 0, int? revision}) {
    final id = send(command, age: age, revision: revision);
    elapse();
    return answerOf(id);
  }

  T value<T extends StateValue>(String key) => state[key]! as T;

  List<PedalInfo> pedals([String spot = _voice]) => [
    for (final run in value<BoardInfo>(StateKeys.board(spot)).runs)
      ...run.pedals,
  ];

  void _hear(ServerMessage message) {
    // It can go over the real link.
    expect(
      CompanionCodec.decodeServer(CompanionCodec.encode(message)),
      message,
    );
    switch (message) {
      case Welcome():
        expect(heard, isEmpty);
      case Snapshot():
        expect(heard, [isA<Welcome>()]);
        state = {...message.state};
        revision = message.revision;
      case Patch():
        expect(of<Snapshot>(), hasLength(1));
        if (_patchedAt case final at?) {
          expect(now - at, greaterThanOrEqualTo(33000));
        }
        _patchedAt = now;
        for (final MapEntry(:key, :value) in message.state.entries) {
          expect(value, isNot(state[key]), reason: key);
          value == null ? state.remove(key) : state[key] = value;
        }
        revision = message.revision;
      case Result() || Meters() || Anchors() || Wave():
        expect(of<Snapshot>(), hasLength(1));
      case ClockReply() || ServerBye():
        break;
    }
    heard.add(message);
  }
}

void main() {
  group(PretendConsoleLinkClient, () {
    /// Does [body] in a time of its own, and leaves no timer behind.
    void withApp(void Function(_App app) body) => fakeAsync((time) {
      final app = _App(time);
      body(app);
      if (app.ended == null) unawaited(app.link.close());
      expect(time.pendingTimers, isEmpty);
    });

    group('the console', () {
      test('has the session of the drawing, and plays', () {
        withApp((app) {
          app.open();

          final sessions = app.value<SessionsInfo>(StateKeys.sessions);
          expect(sessions.currentName, 'Paper Lanterns');
          expect(sessions.items, hasLength(6));
          expect(app.value<TransportInfo>(StateKeys.transport).playing, isTrue);
          expect(
            [
              for (var channel = 0; channel < 8; channel++)
                app.value<TrackInfo>(StateKeys.track(channel)).name,
            ],
            [
              'Drums', 'Bass', 'Guitar', 'Keys', //
              'Voice', 'Shaker', 'Lead', 'Claps',
            ],
          );
          expect(app.value<TakesInfo>(StateKeys.takes).items, hasLength(3));
        });
      });

      test('takes every code, and any token', () async {
        final client = PretendConsoleLinkClient();

        final there = await client.hello(ConsoleAddress.pretend);
        final paired = await client.pair(
          ConsoleAddress.pretend,
          code: '000000',
          deviceName: 'Phone',
          installId: 'install-1',
        );

        expect(there.reply.protocol, kCompanionProtocolVersion);
        expect(paired.consoleId, there.consoleId);
        expect('${paired.reply}', isNot(contains(paired.reply.token)));
      });

      test('speaks the language of the app', () {
        withApp((app) {
          String shelf(String language) {
            app.open(
              language: language,
              watch: const Watch(CompanionPage.sounds, board: _voice),
            );
            return [
              for (final group in app.value<ShelfInfo>(StateKeys.shelf).groups)
                group.name,
              for (final pedal in app.pedals()) pedal.name,
            ].join();
          }

          expect(shelf('es'), isNot(shelf('en')));
        });
      });

      test('sends the pedals there are on Takes, where a take gets them', () {
        withApp((app) {
          app.open(watch: const Watch(CompanionPage.takes));
          expect(app.value<ShelfInfo>(StateKeys.shelf).groups, isNotEmpty);
        });
      });

      test('keeps its state from one link to the next', () {
        withApp((app) {
          app
            ..open()
            ..run(const SetTrackLevel(channel: 1, gain: 0.5));
          unawaited(app.link.close());
          final boot = app.of<Welcome>().single.boot;
          app.open();

          expect(app.value<TrackInfo>(StateKeys.track(1)).gain, 0.5);
          expect(app.of<Welcome>().single.boot, boot);
        });
      });
    });

    group('a command', () {
      const watch = Watch(CompanionPage.sounds, board: _voice);
      final board = StateKeys.board(_voice);
      final knobs = StateKeys.knobs(_voice);

      // What it does before, the command, and what is another one after.
      for (final (before, command, key) in <(List<Command>, Command, String)>[
        ([], const SetTrackLevel(channel: 1, gain: 2), 'track/1'),
        ([], const SetTrackPan(channel: 1, pan: -1), 'track/1'),
        ([], const SetTrackMute(channel: 1, muted: true), 'track/1'),
        ([], const SetInputLevel(input: 0, gain: 0), 'input/0'),
        ([], const SetInputPan(input: 0, pan: 1), 'input/0'),
        ([], const SetInputMute(input: 32, muted: true), 'input/32'),
        ([], const SetInputHeard(input: 32, heard: .auto), 'input/32'),
        ([], const SetMonitorThrough(channel: 4, mode: .recording), 'listen'),
        ([], const SetTrackSolo(channel: 4, solo: true), 'listen'),
        ([], const SetInputRecords(input: 32, channel: 4, on: true), board),
        (
          [],
          const SetPlaysIn(source: 'input:32', output: 1, on: true),
          'routing',
        ),
        (
          [const SetPlaysIn(source: 'click', output: 0, on: true)],
          const UndoEdit('change-1'),
          'routing',
        ),
        ([], const SetOutputLevel(output: 1, gain: 0), 'output/1'),
        ([], const SetOutputPan(output: 0, pan: 1), 'output/0'),
        ([], const SetOutputMute(output: 0, muted: true), 'output/0'),
        ([], const SetOutputMono(output: 0, mono: true), 'output/0'),
        ([], const SetBackingLevel(2), 'backing'),
        ([], const SetBackingPan(-1), 'backing'),
        ([], const SetClickPan(-1), 'clickPan'),
        ([], const RenameSpot(spot: 'input:0', name: 'Guitar'), 'input/0'),
        ([], const RenameSpot(spot: 'input:32', name: 'Beats'), 'input/32'),
        ([], const RenameSpot(spot: 'track:1', name: 'Lead'), 'track/1'),
        ([], const RenameSpot(spot: 'output:1', name: 'Booth'), 'routing'),
        (
          [const RenameSpot(spot: 'track:1', name: 'Lead')],
          const UndoEdit('change-1'),
          'track/1',
        ),
        ([], const SetTrails(spot: _voice, on: false), 'trails'),
        (
          [const SetTrails(spot: _voice, on: false)],
          const UndoEdit('change-1'),
          'trails',
        ),
        ([], const SetFadeTime(time: 8), 'fade'),
        ([], const SetFadeTime(channel: 1, time: 1), 'fade'),
        (
          [const SetFadeTime(channel: 1, time: 1)],
          const SetFadeTime(channel: 1, time: null),
          'fade',
        ),
        ([], const SetFadeUnit(FadeUnit.seconds), 'fade'),
        ([], const SetTrackReversed(channel: 1, reversed: true), 'directions'),
        (
          [],
          const SetFootswitch(chain: _voice, slot: _reverb, to: 'console:8'),
          'footswitches',
        ),
        (
          [],
          const SetFootswitch(chain: 'track:0', to: 'console:3'),
          'footswitches',
        ),
        (
          [const SetFootswitch(chain: 'output:0', to: 'console:3')],
          const SetFootswitch(chain: 'output:0', to: null),
          'footswitches',
        ),
        (
          [const SetFootswitch(chain: 'output:0', to: 'console:3')],
          const UndoEdit('change-1'),
          'footswitches',
        ),
        ([], const SetTempo(120), 'transport'),
        (
          [const OpenSession(_newIdea, interrupt: true)],
          const SetSignature(numerator: 7, denominator: 8),
          'transport',
        ),
        ([], const SetClickMode(ClickMode.off), 'click'),
        ([], const SetClickLevel(0.5), 'click'),
        ([], const SetRecordTiming(RecordTiming.immediately), 'click'),
        ([], const SetTrackTiming(channel: 1, timing: .bar), 'recording'),
        (
          [const SetTrackTiming(channel: 1, timing: .bar)],
          const SetTrackTiming(channel: 1, timing: null),
          'recording',
        ),
        ([], const SetTakeStart(countIn: 2, onSound: false), 'recording'),
        ([], const SetTakeStart(countIn: 0, onSound: true), 'recording'),
        ([], const SetSecondPress(overdubs: true), 'recording'),
        ([], const SetLoopLength(bars: 64), 'recording'),
        ([], const SetLayerFade(percent: 100), 'recording'),
        ([], const SetLayerFade(channel: 1, percent: 0), 'recording'),
        (
          [const SetLayerFade(channel: 1, percent: 30)],
          const SetLayerFade(channel: 1, percent: null),
          'recording',
        ),
        ([], const SetTrackStart(.aligned), 'playback'),
        ([], const SetTrackStop(.fade), 'playback'),
        ([], const SetStopInTracks(.stop), 'playback'),
        ([], const SetPlaysOnce(once: true), 'playback'),
        ([], const SetPlaysOnce(channel: 1, once: false), 'playback'),
        (
          [const SetPlaysOnce(channel: 1, once: true)],
          const SetPlaysOnce(channel: 1, once: null),
          'playback',
        ),
        ([], const SetFollowsTempo(follows: false), 'playback'),
        ([], const SetPitchMode(pitch: .followsSpeed), 'playback'),
        (
          [],
          const SetQuantize(quantize: LoopQuantize(.eighth, amount: 50)),
          'playback',
        ),
        ([], const SetLoopMode(.free, agreed: ModeSwitch(stops: true)), 'rig'),
        ([const Stop()], const SetLoopMode(.song), 'playback'),
        (
          [const Stop(), const SetLoopMode(.sync)],
          const SetLoopLength(channel: 1, bars: 8),
          'recording',
        ),
        (
          [const SetLoopMode(.sync, agreed: ModeSwitch(stops: true))],
          const SetTimingSource(2),
          'loopModes',
        ),
        (
          [
            const SetLoopMode(.band, agreed: ModeSwitch(stops: true)),
            const Play(),
          ],
          const SetTimingSource(1, stops: true),
          'loopModes',
        ),
        ([], const SetRhythmTrack(channel: 1, rhythm: true), 'loopModes'),
        ([], const SetRhythmTrack(channel: 0, rhythm: false), 'loopModes'),
        ([const Stop()], const Play(), 'transport'),
        ([], const Stop(), 'track/1'),
        ([], const AddKit('electronic-drums'), 'instruments'),
        (
          [],
          const SetKitSound(kit: 'kit-1', sound: 'electronic-drums'),
          'instruments',
        ),
        ([], const SetPedalOn(chain: _voice, slot: _reverb, on: false), knobs),
        (
          [],
          const SetKnob(chain: _voice, slot: _reverb, index: 0, setting: 1),
          knobs,
        ),
        ([], const AddPedal(chain: _voice, index: 0, look: 'Delay'), board),
        (
          [],
          const AddPedal(chain: 'allTracks', index: 0, look: 'Delay'),
          'sharedBoards',
        ),
        (
          [],
          const AddPedal(chain: 'output:1', index: 0, look: 'Delay'),
          'sharedBoards',
        ),
        ([], const RemovePedal(chain: _voice, slot: _reverb), board),
        (
          [const AddPedal(chain: _voice, index: 0, look: 'Delay')],
          const MovePedal(chain: _voice, slot: _reverb, to: _voice, index: 0),
          board,
        ),
        (
          [],
          const SwapPedal(chain: _voice, slot: _reverb, look: 'Delay'),
          board,
        ),
        (
          [],
          const CopyPedal(chain: _voice, slot: _reverb, to: 'allTracks'),
          'sharedBoards',
        ),
        (
          [const SetKnob(chain: _voice, slot: _reverb, index: 0, setting: 1)],
          const ResetPedal(chain: _voice, slot: _reverb),
          knobs,
        ),
        (
          [const SwapPedal(chain: _voice, slot: _reverb, look: 'Delay')],
          const SetPedalOnBeat(chain: _voice, slot: _reverb, onBeat: false),
          knobs,
        ),
        ([], const LoadSound(spot: _voice, sound: 'mine-1'), board),
        ([], const SaveSound(spot: _voice, name: 'Mine'), 'shelf'),
        (
          [const LoadSound(spot: _voice, sound: 'mine-1')],
          const RenameSound(spot: _voice, sound: 'mine-1', name: 'New tape'),
          board,
        ),
        ([], const DeleteSound('mine-1'), 'shelf'),
        ([], const SetEffectsOn(spot: _voice, on: false), 'track/4'),
        (
          [const RemovePedal(chain: _voice, slot: _reverb)],
          const UndoEdit('change-1'),
          board,
        ),
        ([], const OpenSession(_nightBus, interrupt: true), 'sessions'),
      ]) {
        test('${command.kind} changes $key', () {
          withApp((app) {
            app.open(watch: watch);
            for (final command in before) {
              expect(app.run(command).status, ResultStatus.ok);
              app.elapse(400);
            }
            final old = app.state[key];

            expect(app.run(command).status, ResultStatus.ok);

            expect(app.state[key], isNot(old));
          });
        });
      }

      test('hit is heard, and dies away', () {
        withApp((app) {
          app.open(watch: const Watch(CompanionPage.sounds));
          int kit() => app.of<Meters>().last.levels.inputs[32]!;
          expect(kit(), 0);

          app.run(const HitPad(kit: 'kit-1', note: 36, velocity: 127));
          final loud = kit();
          app.elapse(100);

          expect(loud, greaterThan(50));
          expect(kit(), allOf(greaterThan(0), lessThan(loud)));
        });
      });

      for (final (command, reason) in <(Command, CommandReason)>[
        (const SetTrackLevel(channel: 8, gain: 1), .notFound),
        (const SetTrackLevel(channel: 1, gain: 2.1), .invalid),
        (const SetTrackPan(channel: 1, pan: -1.1), .invalid),
        (const SetInputLevel(input: 9, gain: 1), .notFound),
        (const SetInputLevel(input: 0, gain: 1.1), .invalid),
        (const SetInputRecords(input: 9, channel: 1, on: true), .notFound),
        (const SetPlaysIn(source: 'track:8', output: 0, on: true), .notFound),
        (const SetPlaysIn(source: 'track:0', output: 2, on: true), .notFound),
        (const SetPlaysIn(source: 'x', output: 0, on: true), .notFound),
        (const SetOutputMute(output: 2, muted: true), .notFound),
        (const SetOutputLevel(output: 0, gain: 1.1), .invalid),
        (const SetOutputPan(output: 0, pan: 1.1), .invalid),
        (const SetInputHeard(input: 9, heard: .on), .notFound),
        (const SetMonitorThrough(channel: 8, mode: .off), .notFound),
        (const SetTrackSolo(channel: -1, solo: true), .notFound),
        (const SetBackingLevel(2.1), .invalid),
        (const SetBackingPan(-1.1), .invalid),
        (const SetClickPan(1.1), .invalid),
        (const SetTempo(29), .invalid),
        (const SetTempo(0), .locked),
        (const SetSignature(numerator: 3, denominator: 4), .locked),
        (const ScaleLoopBars(twice: true), .notReady),
        (const SetClickLevel(-1), .invalid),
        (const Play(), .notReady),
        (const HitPad(kit: 'kit-9', note: 36, velocity: 1), .notFound),
        (const HitPad(kit: 'kit-1', note: 36, velocity: 0), .invalid),
        (const AddKit('piano'), .notFound),
        (const SetKitSound(kit: 'kit-1', sound: 'piano'), .notFound),
        (const SetPedalOn(chain: _voice, slot: 'x', on: true), .notFound),
        (const RemovePedal(chain: 'nowhere', slot: _reverb), .notFound),
        (
          const SetKnob(chain: _voice, slot: 'x', index: 0, setting: 1),
          .notFound,
        ),
        (
          const SetKnob(chain: _voice, slot: _reverb, index: 9, setting: 1),
          .notFound,
        ),
        (
          const SetKnob(chain: _voice, slot: _reverb, index: 0, setting: 2),
          .invalid,
        ),
        (const AddPedal(chain: _voice, index: 0, look: 'Piano'), .notFound),
        (const AddPedal(chain: _voice, index: 9, look: 'Delay'), .invalid),
        (
          const MovePedal(chain: _voice, slot: 'x', to: _voice, index: 0),
          .notFound,
        ),
        (
          const MovePedal(
            chain: _voice,
            slot: _reverb,
            to: 'track:0',
            index: 0,
          ),
          .notFound,
        ),
        (
          const MovePedal(chain: _voice, slot: _reverb, to: _voice, index: 9),
          .invalid,
        ),
        (
          const SwapPedal(chain: _voice, slot: _reverb, look: 'Piano'),
          .notFound,
        ),
        (const SwapPedal(chain: _voice, slot: 'x', look: 'Delay'), .notFound),
        (const CopyPedal(chain: _voice, slot: 'x', to: 'track:0'), .notFound),
        (
          const CopyPedal(chain: _voice, slot: _reverb, to: 'nowhere'),
          .notFound,
        ),
        (const ResetPedal(chain: _voice, slot: 'x'), .notFound),
        (
          const SetPedalOnBeat(chain: _voice, slot: 'x', onBeat: true),
          .notFound,
        ),
        (
          const SetPedalOnBeat(chain: _voice, slot: _reverb, onBeat: true),
          .invalid,
        ),
        (const LoadSound(spot: _voice, sound: 'x'), .notFound),
        (const LoadSound(spot: 'nowhere', sound: null), .notFound),
        (const SaveSound(spot: 'nowhere', name: 'Mine'), .notFound),
        (const SaveSound(spot: 'output:0', name: 'Mine'), .invalid),
        (const SaveSound(spot: _voice, name: ' '), .invalid),
        (const SaveSound(spot: _voice, name: 'old tape'), .invalid),
        (const RenameSound(spot: _voice, sound: 'x', name: 'Mine'), .notFound),
        (const RenameSound(spot: _voice, sound: 'mine-1', name: ' '), .invalid),
        (const DeleteSound('x'), .notFound),
        (const RenameSpot(spot: 'nowhere', name: 'Lead'), .notFound),
        (const RenameSpot(spot: 'track:8', name: 'Lead'), .notFound),
        (const RenameSpot(spot: 'track:1', name: ' '), .invalid),
        (const SetTrails(spot: 'output:0', on: false), .notFound),
        (const SetFadeTime(channel: 8, time: 1), .notFound),
        (const SetTrackTiming(channel: 8, timing: .bar), .notFound),
        (const SetLoopLength(channel: 8, bars: 4), .notFound),
        (const SetLayerFade(channel: -1, percent: 4), .notFound),
        (const SetTakeStart(countIn: 3, onSound: false), .invalid),
        (const SetTakeStart(countIn: 1, onSound: true), .invalid),
        (const SetLoopLength(channel: 1, bars: 4), .locked),
        (const SetLoopLength(bars: 65), .invalid),
        (const SetLoopLength(bars: null), .invalid),
        (const SetLayerFade(percent: 101), .invalid),
        (const SetLayerFade(percent: null), .invalid),
        (const SetPlaysOnce(channel: 8, once: true), .notFound),
        (const SetPlaysOnce(once: null), .invalid),
        (const SetFollowsTempo(channel: 8, follows: true), .notFound),
        (const SetPitchMode(channel: 8, pitch: .unchanged), .notFound),
        (const SetQuantize(channel: 8, quantize: LoopQuantize.off), .notFound),
        (
          const SetQuantize(quantize: LoopQuantize(.eighth, amount: 101)),
          .invalid,
        ),
        (const SetLoopMode(.free), .wouldInterrupt),
        (const SetTimingSource(0), .notFound),
        (const SetRhythmTrack(channel: 8, rhythm: true), .notFound),
        (const SetFadeTime(time: 3), .invalid),
        (const SetFadeTime(time: null), .invalid),
        (const SetTrackReversed(channel: 4, reversed: true), .invalid),
        (const SetFootswitch(chain: 'nowhere', to: null), .notFound),
        (const SetFootswitch(chain: 'loop:0:0', to: null), .notFound),
        (const SetFootswitch(chain: _voice, slot: 'x', to: null), .notFound),
        (const SetFootswitch(chain: _voice, to: 'x'), .notFound),
        (const SetFootswitch(chain: 'track:0', to: null), .invalid),
        (const UndoEdit('change-9'), .notFound),
        (const OpenSession('x', interrupt: true), .notFound),
        (const OpenSession(_nightBus), .wouldInterrupt),
        (const UnknownCommand('dance'), .unsupported),
      ]) {
        test('is refused as ${reason.name} and does nothing: '
            '${command.toJson()}', () {
          withApp((app) {
            app.open(watch: watch);

            expect(app.run(command), CommandAnswer.refused(reason));

            expect(app.of<Patch>().where((p) => p.revision != 1), isEmpty);
            expect(
              app.of<Patch>(),
              hasLength(1),
              reason: 'only the one with the board',
            );
          });
        });
      }

      test('to name an input says what is plugged into it', () {
        withApp((app) {
          app.open();
          InputSource source() =>
              app.value<InputInfo>(StateKeys.input(0)).source;
          expect(source(), InputSource.mic);

          for (final (name, plugged) in const [
            ('Drums', InputSource.drum),
            ('Flute', InputSource.unknown),
          ]) {
            app
              ..run(RenameSpot(spot: 'input:0', name: name))
              ..elapse(400);
            expect(source(), plugged);
          }
        });
      });

      test('to take the name of a jack calls it by its number', () {
        for (final (language, input, output) in const [
          ('en', 'Input 1', 'Outputs 3–4'),
          ('es', 'Entrada 1', 'Salidas 3–4'),
        ]) {
          withApp((app) {
            app
              ..open(language: language)
              ..run(const RenameSpot(spot: 'input:0', name: ''))
              ..run(const RenameSpot(spot: 'output:1', name: ' '))
              ..elapse(400);
            expect(app.value<InputInfo>(StateKeys.input(0)).name, input);
            expect(
              app.value<RoutingInfo>(StateKeys.routing).outputs[1].name,
              output,
            );
            expect(
              app.run(const RenameSpot(spot: 'input:32', name: '')),
              const CommandAnswer.refused(CommandReason.invalid),
            );
          });
        }
      });

      test('that is what there is already leaves nothing to undo', () {
        withApp((app) {
          app.open();
          for (final command in const <Command>[
            RenameSpot(spot: 'track:1', name: 'Bass'),
            SetTrails(spot: _voice, on: true),
            // It has no pedals yet.
            SetTrails(spot: 'input:32', on: false),
          ]) {
            expect(app.run(command), const CommandAnswer.ok());
          }
        });
      });

      for (final (command, other) in const <(Command, Command)>[
        (
          RenameSpot(spot: 'track:1', name: 'Lead'),
          RenameSpot(spot: 'track:1', name: 'Low'),
        ),
        (SetTrails(spot: _voice, on: false), SetTrails(spot: _voice, on: true)),
        (
          SetFootswitch(chain: _voice, to: 'console:0'),
          SetFootswitch(chain: _voice, to: 'console:1'),
        ),
      ]) {
        test('${command.kind} is not undone over what came after', () {
          withApp((app) {
            app.open();
            final undo = app.run(command).undo!;
            app.run(other);

            expect(
              app.run(UndoEdit(undo)),
              const CommandAnswer.refused(CommandReason.notFound),
            );
          });
        });
      }

      test('a footswitch turns one thing, and a track has its own', () {
        for (final (language, clear) in const [
          ('en', 'Clear'),
          ('es', 'Borrar'),
        ]) {
          withApp((app) {
            app.open(language: language);
            List<String> turning(String chain) => [
              for (final each
                  in app
                      .value<FootswitchesInfo>(StateKeys.footswitches)
                      .turning(chain))
                each.name,
            ];
            void put(String chain, String? to) => app
              ..run(SetFootswitch(chain: chain, to: to))
              ..elapse(400);

            expect(turning('track:2'), ['3']);
            put('input:0', 'console:2');
            expect(turning('input:0'), ['3']);
            expect(turning('track:2'), isEmpty);
            put('input:0', 'console:8');
            expect(turning('input:0'), [clear]);
            put('input:0', 'console:2');
            put('track:2', 'console:2');
            expect(turning('input:0'), isEmpty);
            expect(turning('track:2'), ['3']);
          });
        }
      });

      test('to stop mutes what is heard, and play gives it back', () {
        withApp((app) {
          app.open();
          List<bool> muted() => [
            for (var channel = 0; channel < 8; channel++)
              app.value<TrackInfo>(StateKeys.track(channel)).muted,
          ];
          final before = muted();
          expect(before, contains(true));

          app.run(const Stop());
          expect(app.value<TrackInfo>(StateKeys.track(1)).parked, isTrue);
          // The player's own mute stays.
          app.run(const SetTrackMute(channel: 2, muted: true));
          expect(app.run(const Stop()), const CommandAnswer.ok());
          app.run(const Play());

          expect(muted(), [...before]..[2] = true);
        });
      });

      test('that adds has room for so many', () {
        withApp((app) {
          app.open(watch: watch);
          Command add(int index) => index < 3
              ? const AddKit('drums')
              : const AddPedal(chain: _voice, index: 0, look: 'Delay');
          for (var index = 0; index < 9; index++) {
            expect(app.run(add(index)).status, ResultStatus.ok);
          }

          const full = CommandAnswer.refused(CommandReason.noRoom);
          expect(app.run(const AddKit('drums')), full);
          expect(app.run(add(3)), full);
          expect(
            app.value<InstrumentsInfo>(StateKeys.instruments).canAdd,
            isFalse,
          );
        });
      });

      test('that loads a sound can be undone, until somebody changes '
          'it', () {
        withApp((app) {
          app.open(watch: watch);
          BoardSound sound() => app.value<BoardInfo>(board).sound;
          final (oldSound, oldPedals) = (sound(), app.pedals());

          var undo = app
              .run(const LoadSound(spot: _voice, sound: 'mine-1'))
              .undo!;
          expect(sound().name, 'Old tape');
          expect(sound().changed, isFalse);
          expect(app.pedals().last.plugin, isTrue);

          expect(app.run(UndoEdit(undo)), const CommandAnswer.ok());
          expect(sound(), oldSound);
          expect(app.pedals(), oldPedals);

          undo = app.run(const LoadSound(spot: _voice, sound: null)).undo!;
          expect(app.pedals(), isEmpty);
          expect(sound().name, isNull);
          app.run(const AddPedal(chain: _voice, index: 0, look: 'Delay'));
          expect(
            app.run(UndoEdit(undo)),
            const CommandAnswer.refused(CommandReason.notFound),
          );
        });
      });

      test('that saves a sound replaces only what it may', () {
        withApp((app) {
          app.open(watch: watch);
          List<String> saved() => [
            for (final sound in app.value<ShelfInfo>(StateKeys.shelf).saved)
              '${sound.id} ${sound.name}',
          ];
          BoardSound sound() => app.value<BoardInfo>(board).sound;

          app.run(const SaveSound(spot: _voice, name: 'Mine'));
          expect(saved(), ['mine-1 Old tape', 'mine-2 Mine']);
          expect(
            sound(),
            const BoardSound(id: 'mine-2', name: 'Mine', changed: false),
          );

          app.run(
            const SaveSound(
              spot: _voice,
              name: 'old tape',
              replacing: 'mine-1',
            ),
          );
          expect(saved(), ['mine-1 Old tape', 'mine-2 Mine']);
          expect(sound().id, 'mine-1');

          RenameSound rename({String? replacing}) => RenameSound(
            spot: _voice,
            sound: 'mine-1',
            name: 'Mine',
            replacing: replacing,
          );
          expect(
            app.run(rename()),
            const CommandAnswer.refused(CommandReason.invalid),
          );
          app.run(rename(replacing: 'mine-2'));
          expect(saved(), ['mine-1 Mine']);
          expect(sound().name, 'Mine');

          // And another one stays as it is.
          app
            ..run(const SaveSound(spot: _voice, name: 'Third'))
            ..run(
              const RenameSound(spot: _voice, sound: 'mine-1', name: 'First'),
            );
          expect(saved(), ['mine-1 First', 'mine-3 Third']);
          expect(sound().name, 'Third');
        });
      });

      test('that deletes a sound can be undone while its name is free', () {
        withApp((app) {
          app.open(watch: watch);
          List<SoundInfo> saved() =>
              app.value<ShelfInfo>(StateKeys.shelf).saved;
          final before = saved();

          var undo = app.run(const DeleteSound('mine-1')).undo!;
          expect(saved(), isEmpty);
          app.run(UndoEdit(undo));
          expect(saved(), before);

          undo = app.run(const DeleteSound('mine-1')).undo!;
          app.run(const SaveSound(spot: _voice, name: 'Old tape'));
          expect(
            app.run(UndoEdit(undo)),
            const CommandAnswer.refused(CommandReason.notFound),
          );
        });
      });

      test('of an output is undone until somebody else changes it', () {
        withApp((app) {
          app.open();
          List<int> plays() =>
              app.value<RoutingInfo>(StateKeys.routing).plays['track:0']!;
          SetPlaysIn toOutput(int output, {required bool on}) =>
              SetPlaysIn(source: 'track:0', output: output, on: on);
          expect(plays(), [0]);

          final added = app.run(toOutput(1, on: true)).undo!;
          expect(plays(), [0, 1]);
          final taken = app.run(toOutput(0, on: false)).undo!;
          expect(plays(), [1]);

          expect(
            app.run(UndoEdit(added)),
            const CommandAnswer.refused(CommandReason.notFound),
          );
          expect(app.run(UndoEdit(taken)), const CommandAnswer.ok());
          expect(plays(), [0, 1]);
          expect(app.run(toOutput(1, on: true)), const CommandAnswer.ok());
        });
      });

      test('hears an input that was off again once it plays somewhere, until '
          'that is undone', () {
        withApp((app) {
          app.open();
          InputHeard heard() => app.value<InputInfo>(StateKeys.input(0)).heard;
          List<int> plays() =>
              app.value<RoutingInfo>(StateKeys.routing).plays['input:0']!;

          final off = app.run(const SetInputHeard(input: 0, heard: .off)).undo!;
          expect(plays(), isEmpty);
          final on = app
              .run(const SetPlaysIn(source: 'input:0', output: 1, on: true))
              .undo!;
          expect(heard(), InputHeard.on);
          expect(plays(), [1]);

          expect(app.run(UndoEdit(on)), const CommandAnswer.ok());
          expect(heard(), InputHeard.off);
          expect(app.run(UndoEdit(off)), const CommandAnswer.ok());
          expect(heard(), InputHeard.on);
        });
      });

      test('can be undone for the last forty changes of the link', () {
        withApp((app) {
          app.open(watch: watch);
          final undo = [
            for (var index = 0; index < 41; index++)
              app.run(SetEffectsOn(spot: _voice, on: index.isOdd)).undo!,
          ];
          const gone = CommandAnswer.refused(CommandReason.notFound);

          expect(app.run(UndoEdit(undo.first)), gone);
          expect(app.run(UndoEdit(undo.last)), const CommandAnswer.ok());
          app.open(watch: watch);
          expect(app.run(UndoEdit(undo[39])), gone);
        });
      });

      test('works on the cable of one input of a track', () {
        withApp((app) {
          app
            ..open(watch: watch)
            ..run(const SetInputRecords(input: 1, channel: 4, on: true));
          final runs = app.value<BoardInfo>(board).runs;
          expect([for (final run in runs) run.input], [0, 1, null]);

          final chain = runs[1].chains.single;
          app.run(AddPedal(chain: chain, index: 0, look: 'Delay'));

          expect(
            app.value<BoardInfo>(board).runs[1].pedals.single.chain,
            chain,
          );
          expect(app.value<BoardInfo>(board).sound.changed, isTrue);
          expect(app.value<TrackInfo>('track/4').looks, hasLength(5));
        });
      });

      test('works on the one cable that all tracks, or an output, run '
          'through', () {
        withApp((app) {
          for (final spot in ['allTracks', 'output:1']) {
            app
              ..open(watch: Watch(CompanionPage.sounds, board: spot))
              ..run(AddPedal(chain: spot, index: 0, look: 'Delay'));

            final run = app.value<BoardInfo>(StateKeys.board(spot)).runs.single;
            expect(run.input, isNull);
            expect(run.chains, [spot]);
            expect(run.pedals.single.look, 'Delay');
          }
        });
      });
    });

    group('the link', () {
      test('says the result after the state it made', () {
        withApp((app) {
          app.open();
          final id = app.send(const SetTrackLevel(channel: 1, gain: 0.5));
          app.elapse(0);

          expect(app.heard.skip(app.heard.length - 2), [
            isA<Patch>().having((p) => p.state.keys, 'keys', ['track/1']),
            Result(id: id, answer: const CommandAnswer.ok()),
          ]);
        });
      });

      test('puts many changes in few patches, and ends on the last', () {
        withApp((app) {
          app.open();
          for (var step = 0; step <= 100; step++) {
            app
              ..send(SetTrackLevel(channel: 1, gain: step / 100))
              ..elapse(1);
          }
          app.elapse();

          expect(app.of<Patch>().length, inInclusiveRange(3, 5));
          expect(app.value<TrackInfo>('track/1').gain, 1);
          expect(app.of<Result>(), hasLength(101));
        });
      });

      test('says nothing while nothing changes', () {
        withApp((app) {
          app
            ..open(watch: const Watch(CompanionPage.mix))
            ..run(const Stop())
            ..elapse(200);
          final heard = app.heard.length;
          app.elapse(10000);

          expect(app.heard, hasLength(heard));
        });
      });

      test('says how loud it is thirty times a second, while the mixer is '
          'open', () {
        withApp((app) {
          app
            ..open()
            ..elapse(1000);
          expect(app.of<Meters>(), isEmpty);

          app
            ..watch(const Watch(CompanionPage.mix))
            ..elapse(1000);
          final levels = [for (final meters in app.of<Meters>()) meters.levels];
          expect(levels.length, inInclusiveRange(15, 32));
          // Muted by hand.
          expect(levels.map((level) => level.tracks[0]).toSet(), {0});
          expect(
            levels.map((level) => level.tracks[1]).toSet().length,
            greaterThan(5),
          );

          app.watch(const Watch(CompanionPage.songs));
          final heard = app.of<Meters>().length;
          app.elapse(1000);
          expect(app.of<Meters>(), hasLength(heard));
        });
      });

      test('hears only the tracks that play alone', () {
        withApp((app) {
          app
            ..open(watch: const Watch(CompanionPage.mix))
            ..run(const SetTrackSolo(channel: 1, solo: true))
            ..elapse(100);
          final before = app.of<Meters>().length;
          app.elapse(1000);

          final tracks = [
            for (final meters in app.of<Meters>().skip(before))
              meters.levels.tracks,
          ];
          expect(tracks.map((levels) => levels[1]).toSet(), isNot({0}));
          expect(tracks.map((levels) => levels[2]).toSet(), {0});
        });
      });

      test('says where the loops are', () {
        withApp((app) {
          app
            ..open()
            ..elapse(6000);
          final anchors = app.of<Anchors>();
          expect(anchors, hasLength(4));
          final first = anchors.first.loop!;
          expect(first.lapMicros, 10000000);
          for (final Anchors(:at, :loop) in anchors) {
            expect(loop!.position, closeTo(first.positionAt(at), 1e-9));
          }

          final old = app.of<Anchors>().last.loop!;
          app.run(const SetTempo(192));
          final faster = app.of<Anchors>().last;
          expect(faster.loop!.lapMicros, 5000000);
          expect(
            faster.loop!.position,
            closeTo(old.positionAt(faster.at), 1e-9),
          );

          app.run(const Stop());
          expect(app.of<Anchors>().last.loop!.running, isFalse);
          app
            ..run(const OpenSession(_newIdea))
            ..elapse(400);
          expect(app.of<Anchors>().last.loop, isNull);
        });
      });

      test('sends each picture once for the mixer', () {
        withApp((app) {
          app
            ..open()
            ..watch(const Watch(CompanionPage.sounds));
          expect(app.of<Wave>(), isEmpty);
          app
            ..watch(const Watch(CompanionPage.mix))
            ..watch(const Watch(CompanionPage.songs))
            ..watch(const Watch(CompanionPage.mix))
            ..run(const SetTrackLevel(channel: 1, gain: 0.5));

          expect(
            [for (final wave in app.of<Wave>()) wave.channel],
            [0, 1, 2, 3, 5, 7],
          );
        });
      });

      test('takes the pictures away when a session has no loops', () {
        withApp((app) {
          app
            ..open(watch: const Watch(CompanionPage.mix))
            ..run(const OpenSession(_newIdea, interrupt: true))
            ..elapse(400);

          final last = {
            for (final wave in app.of<Wave>()) wave.channel: wave.peaks,
          };
          expect(last.keys, [0, 1, 2, 3, 5, 7]);
          expect(last.values, everyElement(isEmpty));
        });
      });

      test('sends the shelf once, from the first look at the sounds', () {
        withApp((app) {
          app.open();
          expect(app.state, isNot(contains(StateKeys.shelf)));

          app
            ..watch(const Watch(CompanionPage.sounds))
            ..watch(const Watch(CompanionPage.mix))
            ..watch(const Watch(CompanionPage.sounds));

          final shelf = app.value<ShelfInfo>(StateKeys.shelf);
          expect(shelf.families, hasLength(9));
          expect(shelf.saved.single.name, 'Old tape');
          expect(
            app.of<Patch>().where((p) => p.state.containsKey('shelf')),
            hasLength(1),
          );
        });
      });

      test('sends the pedals of the open board only', () {
        withApp((app) {
          List<String> boards() => [
            for (final key in app.state.keys)
              if (key.startsWith(StateKeys.boardPrefix) ||
                  key.startsWith(StateKeys.knobsPrefix))
                key,
          ];
          app.open(watch: const Watch(CompanionPage.edit, board: _voice));
          expect(boards(), ['board/$_voice', 'knobs/$_voice']);

          app.watch(const Watch(CompanionPage.edit, board: 'input:0'));
          expect(boards(), ['board/input:0', 'knobs/input:0']);
          expect(app.pedals('input:0'), hasLength(4));

          app.watch(const Watch(CompanionPage.edit, board: 'input:9'));
          expect(boards(), isEmpty);
        });
      });

      test('turns a knob without sending the pedal again', () {
        withApp((app) {
          app.open(watch: const Watch(CompanionPage.edit, board: _voice));
          // The first turn says that the sound is another one now.
          for (final setting in [0.5, 1.0]) {
            app.run(
              SetKnob(chain: _voice, slot: _reverb, index: 0, setting: setting),
            );
          }

          expect(app.of<Patch>().last.state.keys, ['knobs/$_voice']);
          expect(
            app
                .value<KnobsInfo>('knobs/$_voice')
                .pedals[_reverb]!
                .values[0]!
                .text,
            '20.0 s',
          );
        });
      });

      test('turns a knob with choices from one to the next', () {
        withApp((app) {
          app
            ..open(watch: const Watch(CompanionPage.edit, board: _voice))
            ..run(
              const SetKnob(
                chain: _voice,
                slot: _reverb,
                index: 2,
                setting: 0.9,
              ),
            );

          expect(
            app.value<KnobsInfo>('knobs/$_voice').pedals[_reverb]!.values[2],
            const KnobValue(1, 'Plate'),
          );
        });
      });

      test('has every pedal of the shelf', () {
        withApp((app) {
          app
            ..open(watch: const Watch(CompanionPage.sounds))
            ..watch(const Watch(CompanionPage.edit, board: 'track:5'));
          final shelf = app.value<ShelfInfo>(StateKeys.shelf);

          for (final group in shelf.groups) {
            for (final PedalChoice(:look, :name) in group.pedals) {
              app.run(AddPedal(chain: 'track:5', index: 0, look: look));
              final pedal = app.pedals('track:5').single;
              expect((pedal.look, pedal.name), (look, name));
              expect(pedal.controls, isNotEmpty);
              app.run(RemovePedal(chain: 'track:5', slot: pedal.slot));
            }
          }
        });
      });

      test('refuses what is too old', () {
        withApp((app) {
          app.open();
          const tooLate = CommandAnswer.refused(CommandReason.tooLate);
          const hit = HitPad(kit: 'kit-1', note: 36, velocity: 100);
          const mute = SetTrackMute(channel: 1, muted: true);

          expect(app.run(hit, age: 250), const CommandAnswer.ok());
          expect(app.run(hit, age: 251), tooLate);
          expect(app.run(mute, age: 1001), tooLate);
          expect(app.value<TrackInfo>('track/1').muted, isFalse);
          expect(app.run(mute, age: 1000), const CommandAnswer.ok());
        });
      });

      test('starts over with a new session', () {
        withApp((app) {
          app.open(watch: const Watch(CompanionPage.mix));
          const open = OpenSession(_nightBus, interrupt: true);
          final undo = app.run(const SetEffectsOn(spot: _voice, on: false));
          app.run(open);
          expect(app.value<RigInfo>(StateKeys.rig).busy, isTrue);
          expect(
            app.run(const Stop()),
            const CommandAnswer.refused(CommandReason.sessionBusy),
          );
          final waves = app.of<Wave>().length;
          app.elapse(400);

          final patch = app.of<Patch>().last;
          expect(patch.revision, 2);
          expect(
            patch.state.keys,
            containsAll(['rig', 'transport', 'sessions', 'track/1']),
          );
          expect(
            app.value<SessionsInfo>(StateKeys.sessions).currentName,
            'Night Bus',
          );
          expect(app.value<TransportInfo>(StateKeys.transport).bpm, 118);
          expect(app.of<Wave>(), hasLength(waves * 2));
          expect(
            app.run(const Stop(), revision: 1),
            const CommandAnswer.refused(CommandReason.staleRevision),
          );
          expect(
            app.run(UndoEdit(undo.undo!)),
            const CommandAnswer.refused(CommandReason.notFound),
          );
          expect(app.run(open), const CommandAnswer.ok());
        });
      });

      test('says what time it is', () {
        withApp((app) {
          app.open();
          app.client.delay = const Duration(milliseconds: 20);
          app.link.send(const ClockAsk(5));
          final at = app.now + 20000;
          app.elapse();

          expect(
            app.of<ClockReply>().single,
            ClockReply(t1: 5, t2: at, t3: at),
          );
        });
      });

      test('is replaced by another one of this device', () {
        withApp((app) {
          app.open();
          final (link, heard) = (app.link, app.heard);
          LinkEnd? end;
          unawaited(link.done.then((how) => end = how));
          app.open();

          expect(heard.last, const ServerBye(ByeReason.replaced));
          expect(end, const LinkEnd(reason: ByeReason.replaced));
          expect(app.heard.first, isA<Welcome>());
          expect(app.ended, isNull);
        });
      });

      for (final (how, act) in <(String, void Function(ConsoleLink link))>[
        ('closes it', (link) => unawaited(link.close())),
        ('says goodbye', (link) => link.send(const ClientBye())),
      ]) {
        test('ends when the app $how, and says no more', () {
          withApp((app) {
            app
              ..open(watch: const Watch(CompanionPage.mix))
              ..send(const OpenSession(_nightBus, interrupt: true))
              ..elapse(0);
            act(app.link);
            app.elapse(0);
            final heard = app.heard.length;
            app
              ..send(const Stop())
              ..elapse(5000);

            expect(app.ended, const LinkEnd(reason: ByeReason.closing));
            expect(app.heard, hasLength(heard));
            // The session it was loading is there for the next link.
            app.open();
            expect(
              app.value<SessionsInfo>(StateKeys.sessions).current,
              _nightBus,
            );
          });
        });
      }
    });

    group('on request', () {
      test('takes its time', () {
        withApp((app) {
          app.client.delay = const Duration(milliseconds: 100);
          app
            ..open()
            ..elapse(300);
          final id = app.send(const SetTrackLevel(channel: 1, gain: 0.5));
          app.elapse(199);
          expect(app.of<Result>(), isEmpty);

          app.elapse(1);

          expect(app.answerOf(id), const CommandAnswer.ok());
        });
      });

      test('is silent both ways, and says it all when that is over', () {
        withApp((app) {
          app.open(watch: const Watch(CompanionPage.mix));
          app.client.silent = true;
          final heard = app.heard.length;
          final id = app.send(const SetTrackLevel(channel: 1, gain: 0.5));
          app.client.act(const SetTrackLevel(channel: 2, gain: 0.5));
          Object? error;
          unawaited(
            app.client
                .hello(ConsoleAddress.pretend)
                .then<void>((_) {}, onError: (Object e) => error = e),
          );
          app.elapse(3000);
          expect(app.heard, hasLength(heard));
          expect(app.ended, isNull);
          expect(error, isA<NoConsole>());

          app.client.silent = false;
          app.elapse();

          expect(
            app.answerOf(id),
            const CommandAnswer.refused(CommandReason.tooLate),
          );
          expect(app.value<TrackInfo>('track/2').gain, 0.5);
          expect(app.of<Meters>().length, greaterThan(1));
        });
      });

      test('refuses every call until told otherwise', () async {
        final client = PretendConsoleLinkClient()
          ..refusal = const UnknownDevice();
        final folder = await Directory.systemTemp.createTemp('pretend');
        addTearDown(() => folder.delete(recursive: true));

        for (final call in [
          () => client.hello(ConsoleAddress.pretend),
          () => client.open(
            _access,
            hello: const ClientHello(app: '1', language: 'en'),
          ),
          () => client.takeFiles(_access, 'x'),
          () => client.takePeaks(_access, 'x'),
          () => client
              .download(
                _access,
                takeId: 'x',
                file: const TakeFileInfo(name: 'a', bytes: 1, etag: '"1"'),
                to: '${folder.path}/a',
              )
              .last,
        ]) {
          await expectLater(call(), throwsA(isA<UnknownDevice>()));
        }
        client.refusal = null;

        await expectLater(client.hello(ConsoleAddress.pretend), completes);
      });

      test('gives every command the same answer and does nothing', () {
        withApp((app) {
          app.open();
          const failed = CommandAnswer.failed();
          app.client.answer = failed;
          expect(app.run(const Stop()), failed);
          app.client.answer = null;

          expect(app.value<TransportInfo>(StateKeys.transport).playing, isTrue);
          expect(app.run(const Stop()), const CommandAnswer.ok());
        });
      });

      test('ends the link as the console would', () {
        withApp((app) {
          app.open();
          const end = LinkEnd(reason: ByeReason.wrongVersion, protocol: 2);
          app.client
            ..endLink(end)
            ..endLink(end);
          app.elapse();

          expect(app.of<ServerBye>(), [
            const ServerBye(ByeReason.wrongVersion, protocol: 2),
          ]);
          expect(app.ended, end);

          app
            ..open()
            ..client.endLink()
            ..elapse();
          expect(app.of<ServerBye>(), isEmpty);
          expect(app.ended, const LinkEnd());
        });
      });

      test('lets somebody at the console do something', () {
        withApp((app) {
          app.client.act(const OpenSession(_nightBus, interrupt: true));
          app.open();
          expect(
            app.value<SessionsInfo>(StateKeys.sessions).current,
            _nightBus,
          );

          app.client.act(const OpenSession(_paperLanterns));
          app.elapse(400);

          expect(app.revision, 3);
          expect(app.of<Result>(), isEmpty);
          expect(app.client.act(const Play()), const CommandAnswer.ok());
        });
      });
    });

    group('the takes', () {
      late PretendConsoleLinkClient client;
      late Directory folder;

      setUp(() async {
        client = PretendConsoleLinkClient();
        folder = await Directory.systemTemp.createTemp('pretend');
      });

      tearDown(() => folder.delete(recursive: true));

      Future<List<TakeItem>> list() async {
        final link = await client.open(
          _access,
          hello: const ClientHello(app: '1', language: 'en'),
        );
        final snapshot = await link.messages
            .where((message) => message is Snapshot)
            .cast<Snapshot>()
            .first;
        await link.close();
        return (snapshot.state[StateKeys.takes]! as TakesInfo).items;
      }

      test('are as long and as big as the console says', () async {
        for (final take in await list()) {
          final TakeFilesReply(:files, :sampleRate) = await client.takeFiles(
            _access,
            take.id,
          );
          int frames(String start) => files
              .where((file) => file.name.startsWith(start))
              .fold(0, (sum, file) => sum + file.frames!);

          expect(files.map((file) => file.name), contains('performance.json'));
          expect(take.seconds, frames('master-') / sampleRate);
          final bytes = files.fold(0, (sum, file) => sum + file.bytes);
          expect(take.bytes, closeTo(bytes, bytes / 100));
          final peaks = await client.takePeaks(_access, take.id);
          expect(peaks, hasLength(kPeakCount));
          expect(peaks.reduce((a, b) => a > b ? a : b), greaterThan(50));
        }
      });

      test('come over in parts that fit together', () async {
        final take = (await list()).first;
        final files = await client.takeFiles(_access, take.id);
        final file = files.files.firstWhere((f) => f.name.contains('master-'));
        final to = '${folder.path}/${take.id}/a.wav';
        Stream<int> download() =>
            client.download(_access, takeId: take.id, file: file, to: to);

        await expectLater(
          download().map((bytes) {
            if (bytes > 0) client.silent = true;
            return bytes;
          }).last,
          throwsA(isA<NoConsole>()),
        );
        client.silent = false;
        final there = File('$to.part').lengthSync();
        expect(there, allOf(greaterThan(0), lessThan(file.bytes)));
        final progress = await download().toList();
        expect(progress.first, there);
        expect(progress.last, file.bytes);
        final cut = await File(to).readAsBytes();
        await File(to).delete();
        await download().drain<void>();

        expect(cut.length, file.bytes);
        expect(await File(to).readAsBytes(), cut);
        expect(Uint8List.sublistView(cut, 0, 4), 'RIFF'.codeUnits);
      });

      test('are not there under another name', () async {
        final take = (await list()).first;

        await expectLater(
          client.takeFiles(_access, 'x'),
          throwsA(isA<NotFound>()),
        );
        await expectLater(
          client
              .download(
                _access,
                takeId: take.id,
                file: const TakeFileInfo(name: 'x', bytes: 1, etag: '"1"'),
                to: '${folder.path}/x',
              )
              .last,
          throwsA(isA<NotFound>()),
        );
      });

      test('need room on this device', () async {
        final take = (await list()).first;

        await IOOverrides.runZoned(
          () => expectLater(
            client.takeFiles(_access, take.id),
            throwsA(isA<NoSpace>()),
          ),
          getSystemTempDirectory: () => Directory('${folder.path}/none'),
        );

        await expectLater(client.takeFiles(_access, take.id), completes);
      });
    });
  });
}
