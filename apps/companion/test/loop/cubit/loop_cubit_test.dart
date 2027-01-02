import 'package:bloc_test/bloc_test.dart';
import 'package:companion/loop/loop.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../loop_console.dart';

void main() {
  group(LoopCubit, () {
    late LoopConsole console;

    setUp(() => console = LoopConsole());

    LoopCubit build() => LoopCubit(console: console);

    /// Waits for what the console says, and then lets [act] work on [channel].
    Future<void> Function(LoopCubit) on(
      int? channel,
      void Function(LoopCubit cubit) act,
    ) => (cubit) async {
      await pumpEventQueue();
      cubit.choose(channel);
      act(cubit);
    };

    group('choose', () {
      blocTest(
        'shows what the track has of its own, and otherwise what all have',
        setUp: () => console.recording(
          bars: 8,
          fade: 10,
          ownTimings: {3: RecordTiming.quarter},
          ownFades: {3: 50},
        ),
        build: build,
        act: on(3, (_) {}),
        verify: (cubit) {
          final state = cubit.state;
          expect(state.timing, RecordTiming.quarter);
          expect(state.fade, 50);
          expect(state.bars, 8);
          expect(state.ownCount(3), 2);
          expect(state.ownCount(2), 0);
        },
      );

      blocTest(
        'goes back to all tracks when the track is no longer there',
        build: build,
        act: (cubit) async {
          await on(3, (_) {})(cubit);
          console.say(
            StateKeys.rig,
            const RigInfo(
              running: true,
              starting: false,
              mode: LooperMode.sync,
              takeArmed: false,
              busy: false,
              trackCount: 2,
            ),
          );
          await pumpEventQueue();
        },
        verify: (cubit) {
          expect(cubit.state.channel, isNull);
          expect(cubit.state.tracks.keys, [0, 1]);
        },
      );
    });

    group('the changes', () {
      for (final (name, channel, act, to, back)
          in <(String, int?, void Function(LoopCubit), Command, Command)>[
            (
              'sets when takes start',
              null,
              (cubit) => cubit.setTiming(RecordTiming.bar),
              const SetRecordTiming(RecordTiming.bar),
              const SetRecordTiming(RecordTiming.loopStart),
            ),
            (
              'sets when takes of one track start, and back to the default',
              2,
              (cubit) => cubit.setTiming(RecordTiming.bar),
              const SetTrackTiming(channel: 2, timing: RecordTiming.bar),
              const SetTrackTiming(channel: 2, timing: null),
            ),
            (
              'starts on the first sound, which leaves out the count-in',
              null,
              (cubit) => cubit.setOnSound(onSound: true),
              const SetTakeStart(countIn: 0, onSound: true),
              const SetTakeStart(countIn: 2, onSound: false),
            ),
            (
              'counts more bars in',
              null,
              (cubit) => cubit.setCountIn(4),
              const SetTakeStart(countIn: 4, onSound: false),
              const SetTakeStart(countIn: 2, onSound: false),
            ),
            (
              'sets what the second press does',
              null,
              (cubit) => cubit.setOverdubs(overdubs: true),
              const SetSecondPress(overdubs: true),
              const SetSecondPress(overdubs: false),
            ),
            (
              'gives a first loop a length',
              null,
              (cubit) => cubit.setHasLength(hasLength: true),
              const SetLoopLength(bars: LoopState.firstBars),
              const SetLoopLength(bars: 0),
            ),
            (
              'gives one track a length',
              5,
              (cubit) => cubit.setHasLength(hasLength: true),
              const SetLoopLength(channel: 5, bars: LoopState.firstBars),
              const SetLoopLength(channel: 5, bars: null),
            ),
            (
              'sets when the click is heard',
              null,
              (cubit) => cubit.setClickMode(ClickMode.off),
              const SetClickMode(ClickMode.off),
              const SetClickMode(ClickMode.rec),
            ),
          ]) {
        blocTest(
          '$name, with a step back',
          setUp: () => console.recording(countIn: 2),
          build: build,
          act: on(channel, act),
          verify: (_) => expect(console.edited, [(to, back)]),
        );
      }

      blocTest(
        'sends nothing for what is set already',
        build: build,
        act: on(
          null,
          (cubit) => cubit
            ..setTiming(RecordTiming.loopStart)
            ..setOnSound(onSound: false)
            ..setCountIn(0)
            ..setOverdubs(overdubs: false)
            ..setHasLength(hasLength: false)
            ..setClickMode(ClickMode.rec),
        ),
        verify: (_) => expect(console.edited, isEmpty),
      );

      blocTest(
        'counting in starts recordings on the press again',
        setUp: () => console.recording(onSound: true),
        build: build,
        act: on(null, (cubit) => cubit.setCountIn(1)),
        verify: (_) => expect(
          console.edited.single.$1,
          const SetTakeStart(countIn: 1, onSound: false),
        ),
      );
    });

    group('the length', () {
      blocTest(
        'comes back as it was when it is set again',
        setUp: () => console.recording(bars: 8),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          console.recording();
          await pumpEventQueue();
          cubit.setHasLength(hasLength: true);
        },
        verify: (_) =>
            expect(console.edited.single.$1, const SetLoopLength(bars: 8)),
      );

      blocTest(
        'takes quick steps as one step to undo',
        setUp: () => console.recording(bars: 4),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.stepBars(1);
          console.recording(bars: 5);
          await pumpEventQueue();
          cubit.stepBars(1);
        },
        wait: const Duration(milliseconds: 350),
        verify: (_) {
          final hold = console.holds.single;
          expect(hold.isTaps, isTrue);
          expect(hold.back, const SetLoopLength(bars: 4));
          expect(hold.turned, const [
            SetLoopLength(bars: 5),
            SetLoopLength(bars: 6),
          ]);
          expect(hold.released, isTrue);
        },
      );

      blocTest(
        'begins a new step once the console ended the one before',
        setUp: () => console.recording(bars: 4),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.stepBars(1);
          console.holds.single.ended = true;
          cubit.stepBars(1);
        },
        verify: (_) {
          expect(console.holds, hasLength(2));
          expect(console.holds.first.released, isTrue);
          expect(console.holds.last.released, isTrue);
        },
      );

      blocTest(
        'is a step of its own before a choice that follows at once',
        setUp: () => console.recording(bars: 4),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit
            ..stepBars(1)
            ..setHasLength(hasLength: false);
          expect(console.holds.single.released, isTrue);
        },
        verify: (_) =>
            expect(console.edited.single.$1, const SetLoopLength(bars: 0)),
      );

      blocTest(
        'stays between 1 and 64 bars',
        setUp: () => console.recording(bars: 1, ownBars: {0: 64}),
        build: build,
        act: (cubit) async {
          await on(null, (cubit) => cubit.stepBars(-1))(cubit);
          cubit
            ..choose(0)
            ..stepBars(1);
        },
        verify: (_) => expect(console.holds, isEmpty),
      );

      blocTest(
        'of one track is the shared one in Multi, and does not change',
        setUp: () => console
          ..rig()
          ..recording(bars: 4, ownBars: {3: 8}),
        build: build,
        act: on(
          3,
          (cubit) => cubit
            ..stepBars(1)
            ..setHasLength(hasLength: false)
            ..useDefault(LoopSetting.length),
        ),
        verify: (cubit) {
          expect(cubit.state.bars, 4);
          expect(cubit.state.ownCount(3), 0);
          expect(console.holds, isEmpty);
          expect(console.edited, isEmpty);
        },
      );
    });

    blocTest(
      'has the inputs that are plugged in',
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        expect(cubit.state.inputs, const {0: 'Vocal mic', 1: 'Guitar'});
        console.plugIn(const [1]);
        await pumpEventQueue();
        // It no longer counts what this one is called.
        console.input(0, 'Keys');
        await pumpEventQueue();
      },
      verify: (cubit) => expect(cubit.state.inputs, const {1: 'Guitar'}),
    );

    group('useDefault', () {
      for (final (setting, to, back) in const <(LoopSetting, Command, Command)>[
        (
          LoopSetting.timing,
          SetTrackTiming(channel: 3, timing: null),
          SetTrackTiming(channel: 3, timing: RecordTiming.quarter),
        ),
        (
          LoopSetting.length,
          SetLoopLength(channel: 3, bars: null),
          SetLoopLength(channel: 3, bars: 8),
        ),
        (
          LoopSetting.layers,
          SetLayerFade(channel: 3, percent: null),
          SetLayerFade(channel: 3, percent: 50),
        ),
      ]) {
        blocTest(
          'takes away what the track has of its own: $setting',
          setUp: () => console.recording(
            ownTimings: {3: RecordTiming.quarter},
            ownBars: {3: 8},
            ownFades: {3: 50},
          ),
          build: build,
          act: on(3, (cubit) => cubit.useDefault(setting)),
          verify: (_) => expect(console.edited, [(to, back)]),
        );
      }

      blocTest(
        'sends nothing for a track without one',
        build: build,
        act: on(3, (cubit) => cubit.useDefault(LoopSetting.layers)),
        verify: (_) => expect(console.edited, isEmpty),
      );
    });

    group('the finger', () {
      blocTest(
        'turns the layers, the level and the pan of the click, each as one '
        'step to undo',
        build: build,
        act: on(
          3,
          (cubit) => cubit
            ..turnFade(5)
            ..turnFade(10)
            ..turnClickLevel(.5)
            ..turnClickPan(-1)
            ..released(),
        ),
        verify: (_) {
          final [fade, level, pan] = console.holds;
          expect(fade.back, const SetLayerFade(channel: 3, percent: null));
          expect(fade.turned, const [
            SetLayerFade(channel: 3, percent: 5),
            SetLayerFade(channel: 3, percent: 10),
          ]);
          expect(level.back, const SetClickLevel(1));
          expect(level.turned, const [SetClickLevel(.5)]);
          expect(pan.back, const SetClickPan(0));
          expect(pan.turned, const [SetClickPan(-1)]);
          expect(console.holds.every((hold) => hold.released), isTrue);
        },
      );

      blocTest(
        'leaves the slider when another track is chosen',
        build: build,
        act: on(
          3,
          (cubit) => cubit
            ..turnFade(5)
            ..choose(4),
        ),
        verify: (_) => expect(console.holds.single.released, isTrue),
      );
    });

    blocTest(
      'lets the chosen track record an input, and no track when none is chosen',
      build: build,
      act: (cubit) async {
        await on(null, (cubit) => cubit.switchRecords(1))(cubit);
        cubit
          ..choose(3)
          ..switchRecords(1);
        await pumpEventQueue();
      },
      verify: (_) => expect(
        [...console.sent, for (final (to, _) in console.edited) to],
        const [SetInputRecords(input: 1, channel: 3, on: true)],
      ),
    );

    blocTest(
      'does nothing before the console says how loops record',
      setUp: () => console = LoopConsole.silent(),
      build: build,
      act: on(
        null,
        (cubit) => cubit
          ..setTiming(RecordTiming.bar)
          ..setOnSound(onSound: true)
          ..setCountIn(1)
          ..setOverdubs(overdubs: true)
          ..setHasLength(hasLength: true)
          ..stepBars(1)
          ..turnFade(5)
          ..turnClickLevel(1)
          ..turnClickPan(0)
          ..setClickMode(ClickMode.off),
      ),
      verify: (cubit) {
        expect(cubit.state, const LoopState());
        expect(console.edited, isEmpty);
        expect(console.holds, isEmpty);
      },
    );
  });
}
