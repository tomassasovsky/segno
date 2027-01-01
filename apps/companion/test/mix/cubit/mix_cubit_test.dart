import 'dart:typed_data';

import 'package:audio_values/audio_values.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../mix_console.dart';

void main() {
  group(MixCubit, () {
    late MixConsole console;

    setUp(() {
      console = MixConsole()..rig();
      for (var channel = 0; channel < 8; channel++) {
        console.mixTrack(channel);
      }
    });

    MixCubit build() => MixCubit(console: console);

    MixTrack first(MixCubit cubit) => cubit.state.tracks.first;

    test('has every track at once, before anything is heard', () async {
      final cubit = build();

      expect(cubit.state.tracks, hasLength(8));
      await cubit.close();
    });

    blocTest(
      'is empty until the console said what it has',
      setUp: () => console = MixConsole(),
      build: build,
      act: (cubit) async {
        expect(cubit.state.tracks, isEmpty);
        expect(cubit.state.hasNoLoops, isFalse);
        await pumpEventQueue();
        console
          ..rig()
          ..mixTrack(0, name: 'Drums');
        await pumpEventQueue();
      },
      verify: (cubit) => expect(first(cubit).name, 'Drums'),
    );

    for (final (name, status, say)
        in <(String, MixTrackStatus, void Function())>[
          (
            'an empty track',
            MixTrackStatus.empty,
            () => console.mixTrack(0, state: TrackState.empty),
          ),
          (
            'a track that records',
            MixTrackStatus.recording,
            () => console.mixTrack(0, state: TrackState.recording),
          ),
          (
            'a track that overdubs, though it is muted',
            MixTrackStatus.recording,
            () =>
                console.mixTrack(0, state: TrackState.overdubbing, muted: true),
          ),
          (
            'a track that stands still',
            MixTrackStatus.on,
            () => console.mixTrack(0, state: TrackState.stopped),
          ),
          (
            'a track that the player muted',
            MixTrackStatus.muted,
            () => console.mixTrack(0, muted: true),
          ),
          (
            'a track that Stop silenced',
            MixTrackStatus.on,
            () => console.mixTrack(0, muted: true, parked: true),
          ),
        ]) {
      blocTest(
        'shows $name as $status',
        build: build,
        act: (_) async {
          await pumpEventQueue();
          say();
          await pumpEventQueue();
        },
        verify: (cubit) => expect(first(cubit).status, status),
      );
    }

    blocTest(
      'moves no loop that is not heard, also not one that Stop silenced',
      setUp: () {
        for (var channel = 0; channel < 3; channel++) {
          console.clock.loops[channel] = const LoopAnchor(
            at: 0,
            position: 0,
            lapMicros: 1000000,
          );
        }
        console
          ..mixTrack(1, muted: true)
          ..mixTrack(2, muted: true, parked: true);
      },
      build: build,
      verify: (cubit) => expect(
        [for (final track in cubit.state.tracks.take(3)) !track.isSilent],
        [true, false, false],
      ),
    );

    blocTest(
      'says which tracks are out because others play alone',
      build: build,
      act: (_) async {
        await pumpEventQueue();
        console
          ..mixTrack(2, muted: true)
          ..listen(solo: {1, 2});
      },
      verify: (cubit) {
        final [silenced, alone, muted, ...] = cubit.state.tracks;
        expect((silenced.isSilent, silenced.isOut), (true, true));
        // It is still on: the player did not mute it.
        expect(silenced.status, MixTrackStatus.on);
        expect((alone.isSilent, alone.isOut), (false, false));
        expect((muted.isSilenced, muted.isOut), (false, true));
      },
    );

    blocTest(
      'has no loops when every track is empty',
      setUp: () {
        for (var channel = 0; channel < 8; channel++) {
          console.mixTrack(channel, state: TrackState.empty);
        }
      },
      build: build,
      act: (cubit) async {
        expect(cubit.state.hasNoLoops, isTrue);
        await pumpEventQueue();
        console.mixTrack(4, state: TrackState.recording);
        await pumpEventQueue();
      },
      verify: (cubit) => expect(cubit.state.hasNoLoops, isFalse),
    );

    blocTest(
      'names the inputs of a track, as they come, change and go',
      setUp: () => console
        ..nameInputs({0: 'Vocal mic', 1: 'Guitar'})
        ..mixTrack(0, state: TrackState.empty, inputs: [0, 1, 2]),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        expect(first(cubit).inputs, ['Vocal mic', 'Guitar']);
        console.nameInputs({0: 'Vocal mic', 1: 'Bass', 2: 'Keys'});
        await pumpEventQueue();
        expect(first(cubit).inputs, ['Vocal mic', 'Bass', 'Keys']);
        console.nameInputs({1: 'Bass'});
        await pumpEventQueue();
      },
      verify: (cubit) => expect(first(cubit).inputs, contains('Bass')),
    );

    blocTest(
      'shows the picture of a loop when it comes',
      build: build,
      act: (_) async {
        await pumpEventQueue();
        console.clock.pictures[0] = Uint8List.fromList([1, 2, 3]);
        console.clock.tell();
        await pumpEventQueue();
      },
      verify: (cubit) => expect(first(cubit).picture, [1, 2, 3]),
    );

    group('a finger on a fader', () {
      blocTest(
        'sends decibels as the console draws them, and can take them back',
        setUp: () => console.mixTrack(3, gain: .5),
        build: build,
        act: (cubit) => cubit
          ..holdLevel(3)
          ..turnLevel(3, .6)
          ..turnLevel(3, .8)
          ..releaseLevel(3),
        verify: (_) {
          final hold = console.holds.single;
          expect(hold.back, const SetTrackLevel(channel: 3, gain: .5));
          expect(hold.turned, [
            SetTrackLevel(channel: 3, gain: mixerGainAt(.6)),
            SetTrackLevel(channel: 3, gain: mixerGainAt(.8)),
          ]);
          expect(hold.released, isTrue);
        },
      );

      blocTest(
        'is its own beside one on another fader and one on the pan',
        setUp: () => console.mixTrack(0, pan: -.5),
        build: build,
        act: (cubit) {
          cubit
            ..holdLevel(0)
            ..holdLevel(1)
            ..holdPan(0)
            ..turnPan(0, .3)
            ..turnLevel(1, 0)
            ..releasePan(0);
          expect(
            [for (final hold in console.holds) hold.released],
            [false, false, true],
          );
        },
        verify: (_) {
          final [level, other, pan] = console.holds;
          expect(level.turned, isEmpty);
          expect(other.turned, const [SetTrackLevel(channel: 1, gain: 0)]);
          expect(pan.back, const SetTrackPan(channel: 0, pan: -.5));
          expect(pan.turned, const [SetTrackPan(channel: 0, pan: .3)]);
        },
      );

      test('is let go when the page goes away', () async {
        final cubit = build()..holdLevel(0);

        await cubit.close();

        expect(console.holds.single.released, isTrue);
      });

      blocTest(
        'does nothing on a track that is gone',
        setUp: () => console = MixConsole(),
        build: build,
        act: (cubit) => cubit
          ..holdLevel(0)
          ..turnLevel(0, 1)
          ..releaseLevel(0)
          ..holdPan(0)
          ..turnPan(0, 1)
          ..releasePan(0)
          ..toggleMute(0),
        verify: (_) {
          expect(console.holds, isEmpty);
          expect(console.sent, isEmpty);
        },
      );
    });

    group('toggleMute', () {
      const mute = SetTrackMute(channel: 0, muted: true);
      const unmute = SetTrackMute(channel: 0, muted: false);

      blocTest(
        'mutes a track, as one step to undo',
        build: build,
        act: (cubit) => cubit.toggleMute(0),
        verify: (_) => expect(console.edits, [(command: mute, back: unmute)]),
      );

      blocTest(
        'brings a muted track in, as one step to undo',
        setUp: () => console.mixTrack(0, muted: true),
        build: build,
        act: (cubit) => cubit.toggleMute(0),
        verify: (_) => expect(console.edits, [(command: unmute, back: mute)]),
      );

      blocTest(
        'mutes a track that Stop silenced, with no step to undo',
        setUp: () => console.mixTrack(0, muted: true, parked: true),
        build: build,
        act: (cubit) => cubit.toggleMute(0),
        verify: (_) {
          expect(console.sent, [mute]);
          expect(console.edits, isEmpty);
        },
      );

      for (final state in [
        TrackState.empty,
        TrackState.recording,
        TrackState.overdubbing,
      ]) {
        blocTest(
          'sends nothing for a track that is ${state.name}',
          setUp: () => console.mixTrack(0, state: state),
          build: build,
          act: (cubit) => cubit.toggleMute(0),
          verify: (_) => expect(console.sent, isEmpty),
        );
      }
    });
  });
}
