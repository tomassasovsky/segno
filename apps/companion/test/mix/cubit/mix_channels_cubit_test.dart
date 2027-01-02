import 'package:audio_values/audio_values.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../outputs/routing.dart';
import '../mix_console.dart';

void main() {
  group(MixChannelsCubit, () {
    late MixConsole console;

    setUp(() {
      console = MixConsole()
        ..nameInputs({0: 'Vocal mic', 1: 'Guitar'})
        ..route()
        ..mixBacking()
        ..mixClick()
        ..mixOutput(0)
        ..mixOutput(1);
    });

    MixChannelsCubit build() => MixChannelsCubit(console: console);

    List<(MixChannelKind, int, String?)> shown(MixChannelsCubit cubit) => [
      for (final MixChannel(:kind, :index, :name) in cubit.state.channels)
        (kind, index, name),
    ];

    MixChannel find(
      MixChannelsCubit cubit,
      MixChannelKind kind, [
      int index = 0,
    ]) => cubit.state.channels.firstWhere(
      (channel) => channel.kind == kind && channel.index == index,
    );

    blocTest(
      'has the inputs, the backing track, the click and the outputs in order',
      build: build,
      act: (_) => pumpEventQueue(),
      verify: (cubit) => expect(shown(cubit), [
        (MixChannelKind.input, 0, 'Vocal mic'),
        (MixChannelKind.input, 1, 'Guitar'),
        (MixChannelKind.backing, 0, null),
        (MixChannelKind.click, 0, null),
        (MixChannelKind.output, 0, 'Main'),
        (MixChannelKind.output, 1, 'Monitor'),
      ]),
    );

    blocTest(
      'leaves out what the console does not tell',
      setUp: () => console = MixConsole()..nameInputs({0: 'Vocal mic'}),
      build: build,
      act: (_) async {
        await pumpEventQueue();
        console.route();
        await pumpEventQueue();
      },
      verify: (cubit) =>
          expect(shown(cubit), [(MixChannelKind.input, 0, 'Vocal mic')]),
    );

    blocTest(
      'follows what comes, changes and goes',
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        console
          ..nameInputs({1: 'Bass'})
          ..mixInput(1, name: 'Bass', gain: .5, pan: -.5, muted: true)
          ..mixOutput(1, gain: .25, pan: .5, muted: true)
          ..mixBacking(gain: 2)
          ..route(outputs: [twoOutputs.last]);
        await pumpEventQueue();
      },
      verify: (cubit) => expect(cubit.state.channels, const [
        MixChannel(
          kind: MixChannelKind.input,
          index: 1,
          name: 'Bass',
          gain: .5,
          pan: -.5,
          isMuted: true,
        ),
        MixChannel(kind: MixChannelKind.backing, gain: 2),
        MixChannel(kind: MixChannelKind.click, gain: 1),
        MixChannel(
          kind: MixChannelKind.output,
          index: 1,
          name: 'Monitor',
          gain: .25,
          pan: .5,
          isMuted: true,
        ),
      ]),
    );

    for (final (kind, command, most)
        in <(MixChannelKind, Command Function(double gain), double)>[
          (
            MixChannelKind.input,
            (gain) => SetInputLevel(input: 0, gain: gain),
            1,
          ),
          (MixChannelKind.backing, SetBackingLevel.new, 2),
          (MixChannelKind.click, SetClickLevel.new, 2),
          (
            MixChannelKind.output,
            (gain) => SetOutputLevel(output: 0, gain: gain),
            1,
          ),
        ]) {
      blocTest(
        'turns the level of the $kind from silence up to what the console '
        'takes, and can take it back',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          final channel = find(cubit, kind);
          cubit
            ..holdLevel(channel)
            ..turnLevel(channel, 0)
            ..turnLevel(channel, 1)
            ..releaseLevel(channel);
        },
        verify: (_) {
          final hold = console.holds.single;
          expect(hold.back, command(1));
          expect(hold.turned, [command(0), command(most)]);
          expect(hold.released, isTrue);
        },
      );
    }

    for (final (kind, command)
        in <(MixChannelKind, Command Function(double pan))>[
          (MixChannelKind.input, (pan) => SetInputPan(input: 0, pan: pan)),
          (MixChannelKind.output, (pan) => SetOutputPan(output: 0, pan: pan)),
        ]) {
      blocTest(
        'moves the pan of the $kind, and can take it back',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          final channel = find(cubit, kind);
          cubit
            ..holdPan(channel)
            ..turnPan(channel, -.5)
            ..releasePan(channel);
        },
        verify: (_) {
          final hold = console.holds.single;
          expect(hold.back, command(0));
          expect(hold.turned, [command(-.5)]);
          expect(hold.released, isTrue);
        },
      );
    }

    for (final (kind, mute)
        in <(MixChannelKind, Command Function({required bool muted}))>[
          (
            MixChannelKind.input,
            ({required muted}) => SetInputMute(input: 1, muted: muted),
          ),
          (
            MixChannelKind.output,
            ({required muted}) => SetOutputMute(output: 1, muted: muted),
          ),
        ]) {
      blocTest(
        'mutes the $kind and brings it in, each as one step to undo',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.toggleMute(find(cubit, kind, 1));
          console
            ..mixInput(1, muted: true)
            ..mixOutput(1, muted: true);
          await pumpEventQueue();
          cubit.toggleMute(find(cubit, kind, 1));
        },
        verify: (_) => expect(console.edits, [
          (command: mute(muted: true), back: mute(muted: false)),
          (command: mute(muted: false), back: mute(muted: true)),
        ]),
      );
    }

    test('lets go of every finger when the page goes away', () async {
      final cubit = build();
      await pumpEventQueue();
      cubit
        ..holdLevel(find(cubit, MixChannelKind.backing))
        ..holdPan(find(cubit, MixChannelKind.output, 1));

      await cubit.close();

      expect(console.holds, hasLength(2));
      expect(console.holds.every((hold) => hold.released), isTrue);
    });
  });

  group(MixChannel, () {
    test('has its fader at the top at 0 dB when it cannot be louder', () {
      const input = MixChannel(kind: MixChannelKind.input, gain: 1);

      expect(input.travel, 1);
      expect(input.unityTravel, 1);
      expect(input.gainAt(1), 1);
    });

    test('leaves room over 0 dB when it can be louder', () {
      const click = MixChannel(kind: MixChannelKind.click, gain: 1);

      expect(click.travel, mixerTravelFor(1));
      expect(click.unityTravel, lessThan(1));
      expect(click.gainAt(click.unityTravel), closeTo(1, 1e-9));
    });
  });
}
