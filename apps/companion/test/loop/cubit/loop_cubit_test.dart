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

    group('setMode', () {
      const agreed = ModeSwitch(stops: true, clears: {3});

      blocTest(
        'sends what the player agreed to, and says what was done until the '
        'next change',
        setUp: () {
          console
            ..name(['Drums', 'Bass', 'Guitar', 'Keys'])
            ..answer = (_) => const CommandAnswer.ok(undo: 'change-1');
        },
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          await cubit.setMode(LooperMode.multi, agreed: agreed);
          await pumpEventQueue();
          console.steps(2);
        },
        skip: 1,
        verify: (cubit) {
          expect(console.edited, const [
            (
              SetLoopMode(LooperMode.multi, agreed: agreed),
              SetLoopMode(LooperMode.sync),
            ),
          ]);
          expect(cubit.state.changed, isNull);
        },
      );

      test('knows the names of what was cleared', () async {
        console
          ..name(['Drums', 'Bass', 'Guitar', 'Keys'])
          ..answer = (_) => const CommandAnswer.ok(undo: 'change-1');
        final cubit = build();
        addTearDown(cubit.close);
        await pumpEventQueue();

        await cubit.setMode(LooperMode.multi, agreed: agreed);

        final changed = cubit.state.changed!;
        expect(changed.mode, LooperMode.multi);
        expect(changed.cleared, ['Keys']);
        expect(changed.stopped, isTrue);
        expect(changed.canUndo, isTrue);
      });

      blocTest(
        'says nothing when the console refuses, or the mode is on already',
        setUp: () =>
            console.answer = (_) =>
                const CommandAnswer.refused(CommandReason.wouldInterrupt),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          await cubit.setMode(LooperMode.song);
          await cubit.setMode(LooperMode.sync);
        },
        verify: (cubit) {
          expect(console.edited, hasLength(1));
          expect(cubit.state.changed, isNull);
        },
      );
    });

    group('the changes', () {
      blocTest(
        'do nothing for the track that gives the timing already, or before '
        'the console says which one does',
        build: build,
        act: (cubit) async {
          cubit.setSource(1);
          await pumpEventQueue();
          cubit.setSource(0);
        },
        verify: (_) => expect(console.edited, isEmpty),
      );

      blocTest(
        'take the timing from a track while the one before is empty, with '
        'nothing to go back to',
        setUp: () => console.modes(source: null),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.setSource(1);
        },
        verify: (_) {
          expect(console.sent, [const SetTimingSource(1)]);
          expect(console.edited, isEmpty);
        },
      );

      for (final (name, channel, act, to, back)
          in <(String, int?, void Function(LoopCubit), Command, Command)>[
            (
              'moves the timing to another track',
              null,
              (cubit) => cubit.setSource(2, stops: true),
              const SetTimingSource(2, stops: true),
              const SetTimingSource(0),
            ),
            (
              'lets a track always play',
              null,
              (cubit) => cubit.switchRhythm(2),
              const SetRhythmTrack(channel: 2, rhythm: true),
              const SetRhythmTrack(channel: 2, rhythm: false),
            ),
            (
              'lets a track take turns',
              null,
              (cubit) => cubit.switchRhythm(0),
              const SetRhythmTrack(channel: 0, rhythm: false),
              const SetRhythmTrack(channel: 0, rhythm: true),
            ),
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
            (
              'sets how a stopped track starts again',
              null,
              (cubit) => cubit.setTrackStart(TrackStart.aligned),
              const SetTrackStart(TrackStart.aligned),
              const SetTrackStart(TrackStart.immediate),
            ),
            (
              'sets when a stopped track falls silent',
              null,
              (cubit) => cubit.setTrackStop(TrackStop.fade),
              const SetTrackStop(TrackStop.fade),
              const SetTrackStop(TrackStop.now),
            ),
            (
              'sets what STOP does in Tracks mode',
              null,
              (cubit) => cubit.setStopInTracks(StopInTracks.stop),
              const SetStopInTracks(StopInTracks.stop),
              const SetStopInTracks(StopInTracks.mute),
            ),
            (
              'plays loops once',
              null,
              (cubit) => cubit.setOnce(once: true),
              const SetPlaysOnce(once: true),
              const SetPlaysOnce(once: false),
            ),
            (
              'plays the loops of one track once',
              2,
              (cubit) => cubit.setOnce(once: true),
              const SetPlaysOnce(channel: 2, once: true),
              const SetPlaysOnce(channel: 2, once: null),
            ),
            (
              'keeps the speed of one track',
              2,
              (cubit) => cubit.setFollows(follows: false),
              const SetFollowsTempo(channel: 2, follows: false),
              const SetFollowsTempo(channel: 2, follows: null),
            ),
            (
              'lets the pitch follow the speed',
              null,
              (cubit) => cubit.setPitch(PitchMode.followsSpeed),
              const SetPitchMode(pitch: PitchMode.followsSpeed),
              const SetPitchMode(pitch: PitchMode.unchanged),
            ),
            (
              'moves notes as far as before',
              2,
              (cubit) => cubit.setQuantizeNote(LoopQuantizeNote.eighth),
              const SetQuantize(
                channel: 2,
                quantize: LoopQuantize(LoopQuantizeNote.eighth, amount: 60),
              ),
              const SetQuantize(channel: 2, quantize: null),
            ),
          ]) {
        blocTest(
          '$name, with a step back',
          setUp: () => console
            ..recording(countIn: 2)
            ..playback(
              quantize: const LoopQuantize(LoopQuantizeNote.off, amount: 60),
            ),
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
            ..setClickMode(ClickMode.rec)
            ..setTrackStart(TrackStart.immediate)
            ..setTrackStop(TrackStop.now)
            ..setStopInTracks(StopInTracks.mute)
            ..setOnce(once: false)
            ..setFollows(follows: true)
            ..setPitch(PitchMode.unchanged)
            ..setQuantizeNote(LoopQuantizeNote.off),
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

    blocTest(
      'the pitch stays as it is while loops keep their speed',
      setUp: () => console.playback(
        pitch: PitchMode.followsSpeed,
        ownFollows: {3: false},
      ),
      build: build,
      act: on(3, (cubit) => cubit.setPitch(PitchMode.followsSpeed)),
      verify: (cubit) {
        expect(cubit.state.pitch, PitchMode.unchanged);
        expect(console.edited, isEmpty);
      },
    );

    blocTest(
      'moves no notes while there is no beat for them',
      setUp: () => console.playback(
        quantize: const LoopQuantize(LoopQuantizeNote.eighth),
        missingBeat: MissingBeat.song,
      ),
      build: build,
      act: on(
        null,
        (cubit) => cubit
          ..setQuantizeNote(LoopQuantizeNote.quarter)
          ..turnQuantize(50),
      ),
      verify: (_) {
        expect(console.edited, isEmpty);
        expect(console.holds, isEmpty);
      },
    );

    blocTest(
      'turns how far notes move to the note that was just chosen, also before '
      'the console answers',
      setUp: () => console.playback(
        quantize: const LoopQuantize(LoopQuantizeNote.quarter),
      ),
      build: build,
      act: on(
        2,
        (cubit) => cubit
          ..setQuantizeNote(LoopQuantizeNote.eighth)
          ..turnQuantize(80)
          ..released(),
      ),
      verify: (_) {
        final [hold] = console.holds;
        expect(hold.turned, const [
          SetQuantize(
            channel: 2,
            quantize: LoopQuantize(LoopQuantizeNote.eighth, amount: 80),
          ),
        ]);
        expect(
          hold.back,
          const SetQuantize(
            channel: 2,
            quantize: LoopQuantize(LoopQuantizeNote.eighth),
          ),
        );
      },
    );

    blocTest(
      'turns how far notes move to the note of the console once it answered, '
      'and to that of another track',
      setUp: () => console
        ..answer = ((_) => const CommandAnswer.refused(CommandReason.notReady))
        ..playback(quantize: const LoopQuantize(LoopQuantizeNote.quarter)),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        cubit
          ..setQuantizeNote(LoopQuantizeNote.eighth)
          ..choose(2)
          ..turnQuantize(80)
          ..choose(null);
        await pumpEventQueue();
        cubit
          ..turnQuantize(80)
          ..released();
      },
      verify: (_) => expect(
        [for (final hold in console.holds) ...hold.turned],
        const [
          SetQuantize(
            channel: 2,
            quantize: LoopQuantize(LoopQuantizeNote.quarter, amount: 80),
          ),
          SetQuantize(
            quantize: LoopQuantize(LoopQuantizeNote.quarter, amount: 80),
          ),
        ],
      ),
    );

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
        (
          LoopSetting.once,
          SetPlaysOnce(channel: 3, once: null),
          SetPlaysOnce(channel: 3, once: true),
        ),
        (
          LoopSetting.tempo,
          SetFollowsTempo(channel: 3, follows: null),
          SetFollowsTempo(channel: 3, follows: true),
        ),
        (
          LoopSetting.pitch,
          SetPitchMode(channel: 3, pitch: null),
          SetPitchMode(channel: 3, pitch: PitchMode.unchanged),
        ),
        (
          LoopSetting.quantize,
          SetQuantize(channel: 3, quantize: null),
          SetQuantize(channel: 3, quantize: LoopQuantize.off),
        ),
      ]) {
        blocTest(
          'takes away what the track has of its own: $setting',
          setUp: () => console
            ..recording(
              ownTimings: {3: RecordTiming.quarter},
              ownBars: {3: 8},
              ownFades: {3: 50},
            )
            ..playback(
              ownOnce: {3: true},
              ownFollows: {3: true},
              ownPitches: {3: PitchMode.unchanged},
              ownQuantizes: {3: LoopQuantize.off},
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
        'turns the layers, the level and the pan of the click, and how far '
        'notes move, each as one step to undo',
        setUp: () => console.playback(
          quantize: const LoopQuantize(LoopQuantizeNote.eighth),
        ),
        build: build,
        act: on(
          3,
          (cubit) => cubit
            ..turnFade(5)
            ..turnFade(10)
            ..turnClickLevel(.5)
            ..turnClickPan(-1)
            ..turnQuantize(50)
            ..released(),
        ),
        verify: (_) {
          final [fade, level, pan, quantize] = console.holds;
          expect(fade.back, const SetLayerFade(channel: 3, percent: null));
          expect(fade.turned, const [
            SetLayerFade(channel: 3, percent: 5),
            SetLayerFade(channel: 3, percent: 10),
          ]);
          expect(level.back, const SetClickLevel(1));
          expect(level.turned, const [SetClickLevel(.5)]);
          expect(pan.back, const SetClickPan(0));
          expect(pan.turned, const [SetClickPan(-1)]);
          expect(quantize.back, const SetQuantize(channel: 3, quantize: null));
          expect(quantize.turned, const [
            SetQuantize(
              channel: 3,
              quantize: LoopQuantize(LoopQuantizeNote.eighth, amount: 50),
            ),
          ]);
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
          ..setClickMode(ClickMode.off)
          ..setTrackStart(TrackStart.aligned)
          ..setOnce(once: true)
          ..setFollows(follows: false)
          ..setPitch(PitchMode.followsSpeed)
          ..setQuantizeNote(LoopQuantizeNote.eighth)
          ..turnQuantize(50),
      ),
      verify: (cubit) {
        expect(cubit.state, const LoopState());
        expect(console.edited, isEmpty);
        expect(console.holds, isEmpty);
      },
    );
  });
}
