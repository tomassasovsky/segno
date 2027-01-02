import 'package:bloc_test/bloc_test.dart';
import 'package:companion/sounds/cubit/spot_settings_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../sounds_console.dart';

void main() {
  group(SpotSettingsCubit, () {
    late SoundsConsole console;

    setUp(
      () => console = SoundsConsole()
        ..spotSettings(
          own: {1: 2},
          reversed: {1},
          trails: {'input:0': Trails.on, 'track:1': Trails.mixed},
        ),
    );

    SpotSettingsCubit build([BoardPlace spot = const BoardPlace.track(1)]) =>
        SpotSettingsCubit(console: console, spot: spot);

    test('has all of a track from the start', () async {
      final cubit = build();
      addTearDown(cubit.close);

      expect(
        cubit.state,
        const SpotSettingsState(
          fade: (unit: FadeUnit.loops, time: 2, rest: 1),
          direction: TrackDirection(reversed: true, canTurn: true),
          trails: Trails.mixed,
        ),
      );
    });

    test('has only the trails of an input, whatever the track of its number '
        'has', () async {
      final cubit = build(const BoardPlace.input(0));
      addTearDown(cubit.close);

      cubit
        ..turnFade(4)
        ..releaseFade()
        ..setFadeUnit(FadeUnit.seconds)
        ..setReversed(reversed: true);

      expect(cubit.state, const SpotSettingsState(trails: Trails.on));
      expect(console.holds, isEmpty);
      expect(console.edits, isEmpty);
    });

    blocTest<SpotSettingsCubit, SpotSettingsState>(
      'follows the console',
      build: build,
      act: (_) async {
        console.spotSettings(unit: FadeUnit.seconds, time: 4000);
        await Future<void>.delayed(Duration.zero);
      },
      expect: () => const [
        SpotSettingsState(
          fade: (unit: FadeUnit.seconds, time: 4000, rest: 4000),
          direction: TrackDirection(reversed: false, canTurn: true),
        ),
      ],
    );

    for (final (channel, own) in const [(1, 2.0), (0, null)]) {
      blocTest<SpotSettingsCubit, SpotSettingsState>(
        'turns the fade of a track whose own is $own as one step to undo',
        build: () => build(BoardPlace.track(channel)),
        act: (cubit) => cubit
          ..turnFade(4)
          ..turnFade(8)
          ..releaseFade(),
        verify: (_) {
          final hold = console.holds.single;
          expect(hold.back, SetFadeTime(channel: channel, time: own));
          expect(hold.turned, [
            SetFadeTime(channel: channel, time: 4),
            SetFadeTime(channel: channel, time: 8),
          ]);
          expect(hold.released, isTrue);
        },
      );
    }

    test('lets go of the fade when it closes', () async {
      final cubit = build()..turnFade(4);
      expect(console.holds.single.released, isFalse);
      await cubit.close();
      expect(console.holds.single.released, isTrue);
    });

    blocTest<SpotSettingsCubit, SpotSettingsState>(
      'turns the track around and back, however quick',
      build: build,
      setUp: () => console.answers = [],
      act: (cubit) => cubit
        ..setReversed(reversed: false)
        ..setReversed(reversed: true)
        ..setReversed(reversed: true),
      verify: (_) => expect(console.edits, const [
        (
          to: SetTrackReversed(channel: 1, reversed: false),
          back: SetTrackReversed(channel: 1, reversed: true),
        ),
        (
          to: SetTrackReversed(channel: 1, reversed: true),
          back: SetTrackReversed(channel: 1, reversed: false),
        ),
      ]),
    );

    blocTest<SpotSettingsCubit, SpotSettingsState>(
      'counts the fades in another unit',
      build: build,
      act: (cubit) => cubit
        ..setFadeUnit(FadeUnit.loops)
        ..setFadeUnit(FadeUnit.seconds),
      verify: (_) => expect(console.edits, const [
        (to: SetFadeUnit(FadeUnit.seconds), back: SetFadeUnit(FadeUnit.loops)),
      ]),
    );

    blocTest<SpotSettingsCubit, SpotSettingsState>(
      'sends the name and the trails, which the console takes back itself',
      build: build,
      act: (cubit) async {
        final refused = <String>[];
        cubit.setTrails(on: false);
        await cubit.rename('Lead', onRefused: () => refused.add('Lead'));
        console.answer = (_) =>
            const CommandAnswer.failed(CommandReason.notSaved);
        await cubit.rename('Low', onRefused: () => refused.add('Low'));
        expect(refused, ['Low']);
      },
      verify: (_) => expect(console.sent, const [
        SetTrails(spot: 'track:1', on: false),
        RenameSpot(spot: 'track:1', name: 'Lead'),
        RenameSpot(spot: 'track:1', name: 'Low'),
      ]),
    );
  });
}
