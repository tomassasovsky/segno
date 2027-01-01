import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../sounds/sounds_console.dart';
import '../routing.dart';

void main() {
  group(OutputsCubit, () {
    late SoundsConsole console;

    setUp(() => console = SoundsConsole());

    OutputsCubit build() => OutputsCubit(console: console);

    test('has nothing while the console says nothing of its outputs', () {
      final cubit = build();
      addTearDown(cubit.close);

      expect(cubit.state, const OutputsState());
    });

    test('has every source with its name and the track of its colour', () {
      console.route(
        plays: const {
          'input:0': [0, 1],
          'click': [],
        },
      );
      final cubit = build();
      addTearDown(cubit.close);

      final OutputsState(:outputs, :sources) = cubit.state;
      expect(outputs, twoOutputs);
      expect(sources, hasLength(12));
      expect(
        sources.first,
        // It records to the third track.
        const OutputSource(
          source: PlaySource.input(0),
          plays: [0, 1],
          name: 'Vocal mic',
          plugged: InputSource.mic,
          track: 2,
        ),
      );
      expect(
        sources[1],
        const OutputSource(
          source: PlaySource.input(1),
          plays: [0],
          name: 'Guitar',
          plugged: InputSource.guitar,
        ),
      );
      expect(
        cubit.state.find(const PlaySource.track(3)),
        const OutputSource(
          source: PlaySource.track(3),
          plays: [0],
          name: 'Track 4',
          track: 3,
        ),
      );
      expect(
        sources.last,
        const OutputSource(source: PlaySource.click(), plays: []),
      );
    });

    for (final (what, say, expected)
        in <(String, void Function(SoundsConsole), Matcher)>[
          (
            'a route',
            (console) => console.route(
              plays: const {
                'input:1': [1],
              },
            ),
            isA<OutputSource>().having((it) => it.plays, 'plays', [1]),
          ),
          (
            'a name',
            (console) => console.input(1, name: 'Bass'),
            isA<OutputSource>().having((it) => it.name, 'name', 'Bass'),
          ),
          (
            'a track that an input records to',
            (console) => console.rigTrack(5, inputs: [1]),
            isA<OutputSource>().having((it) => it.track, 'track', 5),
          ),
        ]) {
      blocTest<OutputsCubit, OutputsState>(
        'follows $what',
        setUp: () => console.route(),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          say(console);
        },
        verify: (cubit) =>
            expect(cubit.state.find(const PlaySource.input(1)), expected),
      );
    }

    blocTest<OutputsCubit, OutputsState>(
      'forgets what the console no longer has',
      setUp: () => console.route(),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        console.say(
          StateKeys.routing,
          const RoutingInfo(outputs: [], plays: {'track:0': []}),
        );
      },
      verify: (cubit) {
        expect(cubit.state.outputs, isEmpty);
        expect(cubit.state.sources.single.source, const PlaySource.track(0));
      },
    );

    blocTest<OutputsCubit, OutputsState>(
      'leaves out a source that it does not know or that has no name yet',
      setUp: () => console.say(
        StateKeys.routing,
        const RoutingInfo(
          outputs: twoOutputs,
          plays: {
            'input:9': [0],
            'hologram': [0],
            'click': [0],
          },
        ),
      ),
      build: build,
      verify: (cubit) =>
          expect(cubit.state.sources.single.source, const PlaySource.click()),
    );

    blocTest<OutputsCubit, OutputsState>(
      'lets a source play in an output or no longer',
      setUp: () => console.route(),
      build: build,
      act: (cubit) async {
        await cubit.switchPlays(const PlaySource.track(2), twoOutputs.last);
        await cubit.switchPlays(const PlaySource.backing(), twoOutputs.first);
      },
      verify: (_) {
        expect(console.sent, const [
          SetPlaysIn(source: 'track:2', output: 1, on: true),
          SetPlaysIn(source: 'backing', output: 0, on: false),
        ]);
        // The console gives the way back of what it changed.
        expect(console.edits, isEmpty);
      },
    );

    group('before the console answers', () {
      late List<Completer<CommandAnswer>> answers;

      setUp(() {
        answers = [];
        console.route();
        when(() => console.send(any())).thenAnswer((call) {
          console.sent.add(call.positionalArguments.single as Command);
          answers.add(Completer());
          return answers.last.future;
        });
      });

      blocTest<OutputsCubit, OutputsState>(
        'turns the tap before around, on the same square alone',
        build: build,
        act: (cubit) {
          for (final output in [
            twoOutputs.last,
            twoOutputs.last,
            twoOutputs.first,
            twoOutputs.last,
          ]) {
            unawaited(cubit.switchPlays(const PlaySource.track(2), output));
          }
        },
        verify: (_) => expect(console.sent, const [
          SetPlaysIn(source: 'track:2', output: 1, on: true),
          SetPlaysIn(source: 'track:2', output: 1, on: false),
          SetPlaysIn(source: 'track:2', output: 0, on: false),
          SetPlaysIn(source: 'track:2', output: 1, on: true),
        ]),
      );

      blocTest<OutputsCubit, OutputsState>(
        'goes by the last tap until that one is answered, then by what the '
        'console says',
        build: build,
        act: (cubit) async {
          void tap() => unawaited(
            cubit.switchPlays(const PlaySource.track(2), twoOutputs.last),
          );
          tap();
          tap();
          answers.first.complete(const CommandAnswer.ok());
          await pumpEventQueue();
          tap();
          // Refused, so it still does not play there.
          answers.last.complete(const CommandAnswer.failed());
          await pumpEventQueue();
          tap();
        },
        verify: (_) => expect(
          [for (final command in console.sent) (command as SetPlaysIn).on],
          [true, false, true, true],
        ),
      );
    });

    blocTest<OutputsCubit, OutputsState>(
      'sends nothing for a source that is gone',
      setUp: () => console.route(),
      build: build,
      act: (cubit) =>
          cubit.switchPlays(const PlaySource.input(7), twoOutputs.first),
      verify: (_) => expect(console.sent, isEmpty),
    );

    group('hearing it live', () {
      test('is known once the console says how it listens', () async {
        console.route();
        final cubit = build();
        addTearDown(cubit.close);
        expect(cubit.state.find(const PlaySource.input(0))?.heard, isNull);
        expect(cubit.state.find(const PlaySource.track(1))?.through, isNull);

        console
          ..input(0, name: 'Vocal mic', heard: InputHeard.auto)
          ..listen(through: {1: MonitorThrough.armed});
        await pumpEventQueue();

        expect(
          cubit.state.find(const PlaySource.input(0))?.heard,
          InputHeard.auto,
        );
        expect(
          cubit.state.find(const PlaySource.track(1))?.through,
          MonitorThrough.armed,
        );
        expect(
          cubit.state.find(const PlaySource.track(2))?.through,
          MonitorThrough.off,
        );
      });

      blocTest<OutputsCubit, OutputsState>(
        'changes as one step to undo, and only when it is another',
        setUp: () => console
          ..route()
          ..listen(through: {3: MonitorThrough.recording}),
        build: build,
        act: (cubit) async {
          await cubit.hear(0, InputHeard.off);
          await cubit.monitorThrough(3, MonitorThrough.recording);
          await cubit.monitorThrough(3, MonitorThrough.armed);
          await cubit.monitorThrough(9, MonitorThrough.armed);
        },
        verify: (_) {
          // The console knows the way back of the first.
          expect(console.sent, const [
            SetInputHeard(input: 0, heard: InputHeard.off),
          ]);
          expect(console.edits, const [
            (
              to: SetMonitorThrough(channel: 3, mode: MonitorThrough.armed),
              back: SetMonitorThrough(
                channel: 3,
                mode: MonitorThrough.recording,
              ),
            ),
          ]);
        },
      );

      blocTest<OutputsCubit, OutputsState>(
        'keeps a quick second choice, before the console told of the first',
        setUp: () => console
          ..route()
          ..listen(),
        build: build,
        act: (cubit) async {
          await Future.wait([
            cubit.hear(0, InputHeard.off),
            cubit.hear(0, InputHeard.on),
            cubit.monitorThrough(3, MonitorThrough.armed),
            cubit.monitorThrough(3, MonitorThrough.off),
          ]);
        },
        verify: (_) {
          expect(console.sent, const [
            SetInputHeard(input: 0, heard: InputHeard.off),
            SetInputHeard(input: 0, heard: InputHeard.on),
          ]);
          expect(console.edits, const [
            (
              to: SetMonitorThrough(channel: 3, mode: MonitorThrough.armed),
              back: SetMonitorThrough(channel: 3, mode: MonitorThrough.off),
            ),
            (
              to: SetMonitorThrough(channel: 3, mode: MonitorThrough.off),
              back: SetMonitorThrough(channel: 3, mode: MonitorThrough.armed),
            ),
          ]);
        },
      );
    });
  });
}
