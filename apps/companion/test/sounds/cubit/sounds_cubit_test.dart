import 'package:bloc_test/bloc_test.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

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
          expect(cubit.state.pedals, [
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
          expect(cubit.state.pedals, [SoundsConsole.plugin]);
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
          expect(cubit.state.runInputs, [0, 1]);
          expect(cubit.state.shownInput, 0);
          expect(cubit.state.pedals, [
            SoundsConsole.reverb,
            SoundsConsole.plugin,
          ]);
          expect(cubit.state.joining, ['Guitar']);
          expect(cubit.state.joinedPedal, SoundsConsole.plugin);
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
          expect(cubit.state.pedals, [SoundsConsole.delay]);
          expect(cubit.state.joining, ['Vocal mic']);
          expect(cubit.state.joinedPedal, isNull);
        },
      );
    });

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
        'lets the input record to one more track, or to one less',
        build: build,
        act: (cubit) async {
          await heard();
          cubit
            ..switchRecords(1)
            ..switchRecords(2);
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
