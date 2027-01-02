import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../sounds_console.dart';

void main() {
  group(SoundsCubit, () {
    late SoundsConsole console;

    setUp(() => console = SoundsConsole());

    SoundsCubit build() => SoundsCubit(console: console);
    Future<void> heard() => Future<void>.delayed(Duration.zero);

    group('the board', () {
      blocTest<SoundsCubit, SoundsState>(
        'is that of the first input to begin with',
        build: build,
        act: (_) => heard(),
        verify: (cubit) {
          expect(cubit.state.spot, const BoardPlace.input(0));
          expect(cubit.state.name, 'Vocal mic');
          expect(cubit.state.cable.pedals, [
            SoundsConsole.reverb,
            SoundsConsole.delay,
          ]);
          expect(console.shown.last, 'input:0');
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'is that of the first track without an input',
        setUp: () => console.plugIn([]),
        build: build,
        act: (_) => heard(),
        verify: (cubit) => expect(cubit.state.spot, const BoardPlace.track(0)),
      );

      blocTest<SoundsCubit, SoundsState>(
        'is asked for when it is chosen, and follows the console from then',
        build: build,
        act: (cubit) async {
          await heard();
          cubit.choose(const BoardPlace.track(1));
          await heard();
          console.board('track:1', [
            const BoardRun(
              chains: ['loop:1:0', 'track:1'],
              pedals: [SoundsConsole.plugin],
            ),
          ]);
          await heard();
        },
        verify: (cubit) {
          expect(console.shown.last, 'track:1');
          expect(cubit.state.cable.pedals, [SoundsConsole.plugin]);
          expect(cubit.state.track?.name, 'Track 2');
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'stays with a track the player chose when an input is plugged in',
        setUp: () => console.plugIn([]),
        build: build,
        act: (cubit) async {
          await heard();
          cubit.choose(const BoardPlace.track(0));
          console.plugIn([0]);
          await heard();
        },
        verify: (cubit) {
          expect(cubit.state.spot, const BoardPlace.track(0));
          expect(cubit.state.inputs.keys, [0]);
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'gives way to the first one when its input is unplugged',
        build: build,
        act: (cubit) async {
          await heard();
          cubit.choose(const BoardPlace.input(1));
          console.plugIn([0]);
          await heard();
        },
        verify: (cubit) {
          expect(cubit.state.spot, const BoardPlace.input(0));
          expect(cubit.state.inputs.keys, [0]);
        },
      );
    });

    group('a swap', () {
      const input = 'input:0';
      late Completer<CommandAnswer> answer;

      PedalInfo amp(String slot) => PedalInfo(
        slot: slot,
        chain: input,
        look: 'Amp',
        name: 'Amp',
        plugin: false,
        controls: const [],
      );
      void has(List<PedalInfo> pedals) => console.board(input, [
        BoardRun(input: 0, chains: const [input], pedals: pedals),
      ]);

      setUp(() {
        answer = Completer();
        when(() => console.send(any())).thenAnswer((call) {
          console.sent.add(call.positionalArguments.single as Command);
          return answer.future;
        });
      });

      blocTest<SoundsCubit, SoundsState>(
        'leads from the old pedal to the one in its place, also when that is '
        'swapped too',
        build: build,
        act: (cubit) async {
          await heard();
          final first = cubit.swapPedal(SoundsConsole.reverb, 'Amp');
          has([amp('1'), SoundsConsole.delay]);
          await heard();
          answer.complete(const CommandAnswer.ok(undo: '1'));
          await first;
          answer = Completer();
          final second = cubit.swapPedal(amp('1'), 'Amp');
          has([amp('2'), SoundsConsole.delay]);
          await heard();
          answer.complete(const CommandAnswer.ok(undo: '2'));
          await second;
        },
        verify: (cubit) {
          expect(console.sent, const [
            SwapPedal(chain: input, slot: 'r', look: 'Amp'),
            SwapPedal(chain: input, slot: '1', look: 'Amp'),
          ]);
          expect(cubit.state.pedalIn('r'), amp('2'));
          expect(cubit.state.pedalIn('d'), SoundsConsole.delay);
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'that is taken back leads to the old pedal again',
        build: build,
        act: (cubit) async {
          await heard();
          cubit.swapPedal(SoundsConsole.reverb, 'Amp').ignore();
          has([amp('1'), SoundsConsole.delay]);
          await heard();
          has([SoundsConsole.reverb, SoundsConsole.delay]);
        },
        verify: (cubit) =>
            expect(cubit.state.pedalIn('r'), SoundsConsole.reverb),
      );

      blocTest<SoundsCubit, SoundsState>(
        'that is taken back while its pedal is swapped leads nowhere once '
        'both are gone',
        build: build,
        act: (cubit) async {
          await heard();
          cubit.swapPedal(SoundsConsole.reverb, 'Amp').ignore();
          has([amp('1'), SoundsConsole.delay]);
          await heard();
          cubit.swapPedal(amp('1'), 'Amp').ignore();
          has([SoundsConsole.reverb, SoundsConsole.delay]);
          await heard();
          has([SoundsConsole.delay]);
        },
        verify: (cubit) {
          expect(cubit.state.pedalIn('r'), isNull);
          expect(cubit.state.pedalIn('1'), isNull);
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'that the console refused does not lead to a later pedal',
        build: build,
        act: (cubit) async {
          await heard();
          answer.complete(const CommandAnswer.refused(.noRoom));
          await cubit.swapPedal(SoundsConsole.reverb, 'Amp');
          has([SoundsConsole.delay, amp('1')]);
        },
        verify: (cubit) => expect(cubit.state.pedalIn('r'), isNull),
      );
    });

    group('of a track with two inputs', () {
      blocTest<SoundsCubit, SoundsState>(
        'has the pedals of the first input, and those that both share',
        setUp: () => console.twoCables(),
        build: build,
        act: (cubit) async {
          await heard();
          cubit.choose(const BoardPlace.track(0));
        },
        verify: (cubit) {
          expect(cubit.state.cable.inputs, [0, 1]);
          expect(cubit.state.shownInput, 0);
          expect(cubit.state.cable.pedals, [
            SoundsConsole.reverb,
            SoundsConsole.plugin,
          ]);
          expect(cubit.state.joining, ['Guitar']);
          expect(cubit.state.cable.joined, SoundsConsole.plugin);
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'has those of the input that is picked',
        setUp: () => console.twoCables(shared: []),
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..choose(const BoardPlace.track(0))
            ..chooseInput(1);
        },
        verify: (cubit) {
          expect(cubit.state.cable.pedals, [SoundsConsole.delay]);
          expect(cubit.state.joining, ['Vocal mic']);
          expect(cubit.state.cable.joined, isNull);
        },
      );
    });

    group('moving a pedal', () {
      late Completer<CommandAnswer> answer;

      setUp(() {
        answer = Completer();
        when(() => console.send(any())).thenAnswer((call) {
          console.sent.add(call.positionalArguments.single as Command);
          return answer.future;
        });
      });

      blocTest<SoundsCubit, SoundsState>(
        'shows it in its new place before the console answers',
        build: build,
        act: (cubit) async {
          await heard();
          cubit.movePedal(SoundsConsole.delay, 0).ignore();
        },
        verify: (cubit) {
          expect(console.sent, const [
            MovePedal(chain: 'input:0', slot: 'd', to: 'input:0', index: 0),
          ]);
          expect(cubit.state.cable.pedals, [
            SoundsConsole.delay,
            SoundsConsole.reverb,
          ]);
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'puts it back when the console refuses',
        build: build,
        act: (cubit) async {
          await heard();
          answer.complete(const CommandAnswer.refused(.sessionBusy));
          await cubit.movePedal(SoundsConsole.delay, 0);
        },
        verify: (cubit) => expect(cubit.state.cable.pedals, [
          SoundsConsole.reverb,
          SoundsConsole.delay,
        ]),
      );

      blocTest<SoundsCubit, SoundsState>(
        'shows the order that the console made of it',
        build: build,
        act: (cubit) async {
          await heard();
          final moved = cubit.movePedal(SoundsConsole.reverb, 1);
          // Another device was faster, and its pedal is there too.
          console.board('input:0', [
            BoardRun(
              input: 0,
              chains: const ['input:0'],
              pedals: [
                SoundsConsole.delay,
                SoundsConsole.reverb,
                SoundsConsole.harmonizer,
              ],
            ),
          ]);
          await heard();
          answer.complete(const CommandAnswer.ok());
          await moved;
        },
        verify: (cubit) => expect(cubit.state.cable.pedals, [
          SoundsConsole.delay,
          SoundsConsole.reverb,
          SoundsConsole.harmonizer,
        ]),
      );

      blocTest<SoundsCubit, SoundsState>(
        'to where it is sends nothing',
        build: build,
        act: (cubit) async {
          await heard();
          await cubit.movePedal(SoundsConsole.delay, 1);
        },
        verify: (_) => expect(console.sent, isEmpty),
      );

      blocTest<SoundsCubit, SoundsState>(
        'that is gone sends nothing',
        build: build,
        act: (cubit) async {
          await heard();
          await cubit.movePedal(SoundsConsole.plugin, 0);
        },
        verify: (_) => expect(console.sent, isEmpty),
      );

      group('along a cable of two chains', () {
        const loop = 'loop:0:0';
        const track = 'track:0';
        PedalInfo pedal(String slot, String chain) => PedalInfo(
          slot: slot,
          chain: chain,
          look: 'Reverb',
          name: slot,
          plugin: false,
          controls: const [],
        );
        final [a, b, c, d] = [
          pedal('a', loop),
          pedal('b', loop),
          pedal('c', track),
          pedal('d', track),
        ];

        setUp(
          () => console.board(track, [
            BoardRun(chains: const [loop, track], pedals: [a, b, c, d]),
          ]),
        );

        void moves(
          String name,
          PedalInfo Function() pedal,
          int to,
          MovePedal move,
          List<String> order,
        ) => blocTest<SoundsCubit, SoundsState>(
          name,
          build: build,
          act: (cubit) async {
            await heard();
            cubit.choose(const BoardPlace.track(0));
            await heard();
            cubit.movePedal(pedal(), to).ignore();
          },
          verify: (cubit) {
            expect(console.sent, [move]);
            expect([
              for (final pedal in cubit.state.cable.pedals) pedal.slot,
            ], order);
          },
        );

        moves(
          'it stays in its own beside another pedal of it',
          () => a,
          1,
          const MovePedal(chain: loop, slot: 'a', to: loop, index: 1),
          ['b', 'a', 'c', 'd'],
        );
        moves(
          'it goes to the other one between two pedals of that',
          () => a,
          2,
          const MovePedal(chain: loop, slot: 'a', to: track, index: 1),
          ['b', 'c', 'a', 'd'],
        );
        moves(
          'it goes to the other one at the end',
          () => a,
          3,
          const MovePedal(chain: loop, slot: 'a', to: track, index: 2),
          ['b', 'c', 'd', 'a'],
        );
        moves(
          'it goes to the first one at the beginning',
          () => d,
          0,
          const MovePedal(chain: track, slot: 'd', to: loop, index: 0),
          ['d', 'a', 'b', 'c'],
        );

        blocTest<SoundsCubit, SoundsState>(
          'a second move is from its new chain, also before the board shows '
          'that',
          build: build,
          act: (cubit) async {
            await heard();
            cubit.choose(const BoardPlace.track(0));
            await heard();
            cubit
              ..movePedal(a, 3).ignore()
              ..movePedal(a, 0).ignore();
          },
          verify: (_) => expect(console.sent, const [
            MovePedal(chain: loop, slot: 'a', to: track, index: 2),
            MovePedal(chain: track, slot: 'a', to: loop, index: 0),
          ]),
        );

        blocTest<SoundsCubit, SoundsState>(
          'every change to it goes to its new chain before the console '
          'answers',
          setUp: () => console.knobs(track, on: {'a': true}),
          build: build,
          act: (cubit) async {
            await heard();
            cubit.choose(const BoardPlace.track(0));
            await heard();
            cubit.movePedal(a, 3).ignore();
            const control = PedalControl(
              index: 0,
              label: 'Decay',
              rest: .3,
              face: true,
            );
            final moved = cubit.state.cable.pedals.last;
            cubit
              ..switchPedal(moved)
              ..turnKnob(moved, control, .8)
              ..releaseKnob(moved, control)
              ..movePedal(moved, 0).ignore()
              ..removePedal(cubit.state.cable.pedals.first);
          },
          verify: (_) {
            expect(console.sent, const [
              MovePedal(chain: loop, slot: 'a', to: track, index: 2),
              SetPedalOn(chain: track, slot: 'a', on: false),
              MovePedal(chain: track, slot: 'a', to: loop, index: 0),
              RemovePedal(chain: loop, slot: 'a'),
            ]);
            expect(console.holds.single.turned, const [
              SetKnob(chain: track, slot: 'a', index: 0, setting: .8),
            ]);
          },
        );
      });
    });

    blocTest<SoundsCubit, SoundsState>(
      'knows which session its boards belong to',
      setUp: () => console.clock.session(1),
      build: build,
      act: (_) async {
        await heard();
        console.clock.session(2);
        await heard();
      },
      verify: (cubit) =>
          expect(cubit.state.session, (boot: 'boot', revision: 2)),
    );

    group('a finger', () {
      blocTest<SoundsCubit, SoundsState>(
        'on the level of an input is one step to take back',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..turnLevel(.6)
            ..turnLevel(.7)
            ..releaseLevel();
        },
        verify: (_) {
          final hold = console.holds.single;
          expect(hold.back, const SetInputLevel(input: 0, gain: .5));
          expect(hold.turned, const [
            SetInputLevel(input: 0, gain: .6),
            SetInputLevel(input: 0, gain: .7),
          ]);
          expect(hold.released, isTrue);
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'on a track turns the track',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..choose(const BoardPlace.track(3))
            ..turnLevel(2)
            ..turnPan(-1)
            ..releaseLevel();
          final [level, pan] = console.holds;
          expect(level.released, isTrue);
          // The other finger is still on it.
          expect(pan.released, isFalse);
        },
        verify: (_) {
          final [level, pan] = console.holds;
          expect(level.turned, const [SetTrackLevel(channel: 3, gain: 2)]);
          expect(pan.back, const SetTrackPan(channel: 3, pan: 0));
          expect(pan.turned, const [SetTrackPan(channel: 3, pan: -1)]);
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'on a knob turns it in the chain of its pedal',
        build: build,
        act: (cubit) async {
          await heard();
          final control = SoundsConsole.reverb.controls.last;
          cubit
            ..turnKnob(SoundsConsole.reverb, control, .8)
            ..releaseKnob(SoundsConsole.reverb, control);
        },
        verify: (_) {
          final hold = console.holds.single;
          SetKnob knob(double setting) =>
              SetKnob(chain: 'input:0', slot: 'r', index: 4, setting: setting);
          expect(hold.back, knob(.25));
          expect(hold.turned, [knob(.8)]);
          expect(hold.released, isTrue);
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'lets go when another board opens, and turns nothing of it until it '
        'lifted',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..turnPan(.5)
            ..choose(const BoardPlace.track(3))
            ..releasePan();
        },
        verify: (_) {
          expect(console.holds, hasLength(1));
          expect(console.holds.single.released, isTrue);
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'does nothing to a knob the console did not say yet',
        build: build,
        act: (cubit) async {
          await heard();
          cubit.turnKnob(
            SoundsConsole.plugin,
            const PedalControl(index: 0, label: 'A', rest: 0, face: false),
            .8,
          );
        },
        verify: (_) => expect(console.holds, isEmpty),
      );
    });

    group('a tap', () {
      blocTest<SoundsCubit, SoundsState>(
        'switches a pedal the other way',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..switchPedal(SoundsConsole.reverb)
            ..switchPedal(SoundsConsole.delay);
        },
        verify: (_) => expect(console.sent, const [
          SetPedalOn(chain: 'input:0', slot: 'r', on: false),
          SetPedalOn(chain: 'input:0', slot: 'd', on: true),
        ]),
      );

      blocTest<SoundsCubit, SoundsState>(
        'switches the effects off while one is on, and on when none is',
        build: build,
        act: (cubit) async {
          await heard();
          cubit.switchEffects();
          console.knobs('input:0', on: {'r': false, 'd': false});
          await heard();
          expect(cubit.state.areEffectsOff, isTrue);
          cubit.switchEffects();
        },
        verify: (_) => expect(console.sent, const [
          SetEffectsOn(spot: 'input:0', on: false),
          SetEffectsOn(spot: 'input:0', on: true),
        ]),
      );

      blocTest<SoundsCubit, SoundsState>(
        'mutes the input, and can be taken back',
        build: build,
        act: (cubit) async {
          await heard();
          cubit.switchMute();
        },
        verify: (_) => expect(console.edits, const [
          (
            to: SetInputMute(input: 0, muted: true),
            back: SetInputMute(input: 0, muted: false),
          ),
        ]),
      );

      blocTest<SoundsCubit, SoundsState>(
        'switches the mute of the track',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..choose(const BoardPlace.track(1))
            ..switchMute();
        },
        verify: (_) => expect(console.muteSwitches, [1]),
      );

      blocTest<SoundsCubit, SoundsState>(
        'has no solo for an input, whatever the track of its number has',
        setUp: () => console.listen(solo: {0}),
        build: build,
        act: (cubit) async {
          await heard();
          cubit.switchSolo();
        },
        verify: (cubit) {
          expect(cubit.state.spot, const BoardPlace.input(0));
          expect(cubit.state.isSolo, isNull);
          expect(console.sent, isEmpty);
          expect(console.edits, isEmpty);
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'lets the track play alone, and with the others again',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..switchSolo()
            ..choose(const BoardPlace.track(1))
            // The console did not say which play alone yet.
            ..switchSolo();
          expect(cubit.state.isSolo, isNull);
          expect(cubit.state.isSilenced(0), isFalse);

          console.listen();
          await heard();
          cubit.switchSolo();

          console.listen(solo: {1, 4});
          await heard();
          expect(cubit.state.isSolo, isTrue);
          expect(
            [for (var channel = 0; channel < 8; channel++) channel]
                .where(cubit.state.isSilenced),
            [0, 2, 3, 5, 6, 7],
          );
          cubit.switchSolo();
        },
        verify: (_) => expect(console.edits, const [
          (
            to: SetTrackSolo(channel: 1, solo: true),
            back: SetTrackSolo(channel: 1, solo: false),
          ),
          (
            to: SetTrackSolo(channel: 1, solo: false),
            back: SetTrackSolo(channel: 1, solo: true),
          ),
        ]),
      );

      blocTest<SoundsCubit, SoundsState>(
        'lets the input record to one more track, or to one less',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..switchRecords(input: 0, channel: 1)
            ..switchRecords(input: 0, channel: 2);
        },
        verify: (_) => expect(console.edits, const [
          (
            to: SetInputRecords(input: 0, channel: 1, on: true),
            back: SetInputRecords(input: 0, channel: 1, on: false),
          ),
          (
            to: SetInputRecords(input: 0, channel: 2, on: false),
            back: SetInputRecords(input: 0, channel: 2, on: true),
          ),
        ]),
      );
    });

    group('an output', () {
      setUp(() => console.sharedBoards());

      blocTest<SoundsCubit, SoundsState>(
        'comes after the tracks and the board of them all',
        build: build,
        act: (_) => heard(),
        verify: (cubit) => expect(cubit.state.spots.skip(2 + 8), const [
          BoardPlace.allTracks(),
          BoardPlace.output(0),
          BoardPlace.output(1),
        ]),
      );

      blocTest<SoundsCubit, SoundsState>(
        'has a board with its name, its level and its pan',
        setUp: () => console.output(1, gain: .5, pan: -.25),
        build: build,
        act: (cubit) async {
          await heard();
          cubit.choose(const BoardPlace.output(1));
          await heard();
        },
        verify: (cubit) {
          expect(console.shown.last, 'output:1');
          final SoundsState(:name, :gain, :pan, :board, :track) = cubit.state;
          expect((name, gain, pan), ('Monitor', .5, -.25));
          expect(board?.runs.single.chains, ['output:1']);
          // The second output is not the second track.
          expect(track, isNull);
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'is turned, muted and made mono, each to take back',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..choose(const BoardPlace.output(1))
            ..turnLevel(.5)
            ..releaseLevel()
            ..turnPan(1)
            ..releasePan()
            ..switchMute()
            ..setMono(mono: true)
            ..setMono(mono: false);
        },
        verify: (_) {
          expect(console.holds.map((hold) => (hold.back, hold.turned.single)), [
            const (
              SetOutputLevel(output: 1, gain: 1),
              SetOutputLevel(output: 1, gain: .5),
            ),
            const (
              SetOutputPan(output: 1, pan: 0),
              SetOutputPan(output: 1, pan: 1),
            ),
          ]);
          expect(console.holds.every((hold) => hold.released), isTrue);
          expect(console.edits, const [
            (
              to: SetOutputMute(output: 1, muted: true),
              back: SetOutputMute(output: 1, muted: false),
            ),
            // The second tap comes before the console answered the first.
            (
              to: SetOutputMono(output: 1, mono: true),
              back: SetOutputMono(output: 1, mono: false),
            ),
            (
              to: SetOutputMono(output: 1, mono: false),
              back: SetOutputMono(output: 1, mono: true),
            ),
          ]);
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'gives way to the first board when the interface has it no more',
        build: build,
        act: (cubit) async {
          await heard();
          cubit.choose(const BoardPlace.output(1));
          console.say(
            StateKeys.sharedBoards,
            const SharedBoardsInfo({'allTracks': [], 'output:0': []}),
          );
          await heard();
        },
        verify: (cubit) {
          expect(cubit.state.spot, const BoardPlace.input(0));
          expect(
            cubit.state.spots,
            isNot(contains(const BoardPlace.output(1))),
          );
        },
      );

      blocTest<SoundsCubit, SoundsState>(
        'stays chosen until the console says which ones there are',
        setUp: () => console = SoundsConsole(),
        build: build,
        act: (cubit) async {
          cubit.choose(const BoardPlace.output(1));
          await heard();
        },
        verify: (cubit) {
          expect(cubit.state.spot, const BoardPlace.output(1));
          expect(cubit.state.spots, hasLength(2 + 8));
        },
      );
    });

    blocTest<SoundsCubit, SoundsState>(
      'all tracks have pedals, and nothing else to turn',
      setUp: () => console.sharedBoards(),
      build: build,
      act: (cubit) async {
        await heard();
        cubit
          ..choose(const BoardPlace.allTracks())
          ..turnLevel(.5)
          ..releaseLevel()
          ..turnPan(1)
          ..releasePan()
          ..switchMute()
          ..switchSolo()
          ..setMono(mono: true)
          ..addPedal('Reverb');
      },
      verify: (_) {
        expect(console.shown.last, 'allTracks');
        expect(console.holds, isEmpty);
        expect(console.edits, isEmpty);
        expect(console.muteSwitches, isEmpty);
        expect(console.sent, const [
          AddPedal(chain: 'allTracks', index: 0, look: 'Reverb'),
        ]);
      },
    );

    group('before the console answers', () {
      late List<Completer<CommandAnswer>> answers;

      setUp(() {
        answers = [];
        console
          ..sharedBoards()
          ..answers = answers;
      });

      blocTest<SoundsCubit, SoundsState>(
        'a switch goes by its last tap, each on its own',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..choose(const BoardPlace.output(1))
            ..switchMute()
            ..switchMute()
            ..setMono(mono: true);
        },
        verify: (_) => expect(
          [for (final edit in console.edits) edit.to],
          const [
            SetOutputMute(output: 1, muted: true),
            SetOutputMute(output: 1, muted: false),
            SetOutputMono(output: 1, mono: true),
          ],
        ),
      );

      blocTest<SoundsCubit, SoundsState>(
        'a switch goes by its last tap until that one is answered, then by '
        'what the console says',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..choose(const BoardPlace.output(1))
            ..switchMute()
            ..switchMute();
          answers.first.complete(const CommandAnswer.ok());
          await heard();
          cubit.switchMute();
          // Refused, so it can still be heard.
          answers.last.complete(const CommandAnswer.failed());
          await heard();
          cubit.switchMute();
        },
        verify: (_) => expect(
          [for (final edit in console.edits) edit.to],
          const [
            SetOutputMute(output: 1, muted: true),
            SetOutputMute(output: 1, muted: false),
            SetOutputMute(output: 1, muted: true),
            SetOutputMute(output: 1, muted: true),
          ],
        ),
      );
    });

    group('a dialog', () {
      blocTest<SoundsCubit, SoundsState>(
        'has the shelf once the console says it',
        build: build,
        act: (cubit) async {
          await heard();
          expect(cubit.state.shelf, isNull);
          console.shelf();
          await heard();
        },
        verify: (cubit) => expect(cubit.state.shelf, SoundsConsole.shelfInfo),
      );

      blocTest<SoundsCubit, SoundsState>(
        'adds a pedal after the last one',
        build: build,
        act: (cubit) async {
          await heard();
          cubit.addPedal('Overdrive');
        },
        verify: (_) => expect(console.sent, const [
          AddPedal(chain: 'input:0', index: 2, look: 'Overdrive'),
        ]),
      );

      blocTest<SoundsCubit, SoundsState>(
        'adds a pedal to the chain at the end of the cable, and counts only '
        'the pedals there',
        setUp: () => console.board('track:0', [
          const BoardRun(
            chains: ['input:0', 'track:0'],
            pedals: [SoundsConsole.reverb, SoundsConsole.plugin],
          ),
        ]),
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..choose(const BoardPlace.track(0))
            ..addPedal('Overdrive');
        },
        verify: (_) => expect(console.sent, const [
          AddPedal(chain: 'track:0', index: 1, look: 'Overdrive'),
        ]),
      );

      blocTest<SoundsCubit, SoundsState>(
        'adds a pedal for all inputs of a track with several',
        setUp: () => console.twoCables(shared: []),
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..choose(const BoardPlace.track(0))
            ..addPedal('Overdrive');
        },
        verify: (_) => expect(console.sent, const [
          AddPedal(chain: 'track:0', index: 0, look: 'Overdrive'),
        ]),
      );

      blocTest<SoundsCubit, SoundsState>(
        'adds nothing to a board the console did not say yet',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..choose(const BoardPlace.track(5))
            ..addPedal('Overdrive');
        },
        verify: (_) => expect(console.sent, isEmpty),
      );

      blocTest<SoundsCubit, SoundsState>(
        'takes a pedal off its own chain, and loads a sound or none',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..removePedal(SoundsConsole.delay)
            ..loadSound('vocal-double')
            ..loadSound(null);
        },
        verify: (_) => expect(console.sent, const [
          RemovePedal(chain: 'input:0', slot: 'd'),
          LoadSound(spot: 'input:0', sound: 'vocal-double'),
          LoadSound(spot: 'input:0', sound: null),
        ]),
      );
    });

    test('lets go of everything when it closes', () async {
      final cubit = build();
      await heard();
      cubit.turnLevel(.6);
      await cubit.close();

      expect(console.holds.single.released, isTrue);
      // Nobody listens any more.
      console.rigTrack(0, gain: .5);
      await heard();
    });
  });
}
