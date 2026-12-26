import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/looper/looper.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';

void main() {
  late SettingsRepository settings;

  setUpAll(() => registerFallbackValue(<int, String>{}));

  late FakeKeyValueStore store;

  setUp(() {
    store = FakeKeyValueStore();
    settings = SettingsRepository(store: store);
  });

  group('TracksCubit', () {
    test('defaults to generated names', () {
      final cubit = TracksCubit(settings: settings);
      expect(cubit.state.names, [
        'TRACK 1',
        'TRACK 2',
        'TRACK 3',
        'TRACK 4',
        'TRACK 5',
        'TRACK 6',
        'TRACK 7',
        'TRACK 8',
      ]);
      expect(cubit.state.nameOf(2), 'TRACK 3');
    });

    blocTest<TracksCubit, TracksState>(
      'rename updates and persists the name',
      build: () => TracksCubit(settings: settings),
      act: (cubit) => cubit.rename(1, ' Guitar '),
      expect: () => [
        isA<TracksState>().having((s) => s.names[1], 'name', 'Guitar'),
      ],
      verify: (_) async =>
          expect(await settings.loadTrackNames(), {1: 'Guitar'}),
    );

    blocTest<TracksCubit, TracksState>(
      'rename ignores blank input',
      build: () => TracksCubit(settings: settings),
      act: (cubit) => cubit.rename(0, '   '),
      expect: () => <TracksState>[],
    );

    blocTest<TracksCubit, TracksState>(
      'load restores persisted names',
      setUp: () => settings.saveTrackNames({0: 'VOX'}),
      build: () => TracksCubit(settings: settings),
      act: (cubit) => cubit.load(),
      expect: () => [
        isA<TracksState>().having((s) => s.names[0], 'name', 'VOX'),
      ],
    );

    blocTest<TracksCubit, TracksState>(
      'rename during load keeps the renamed value and the stored others',
      setUp: () => settings.saveTrackNames({0: 'VOX', 3: 'KEYS'}),
      build: () => TracksCubit(settings: settings),
      act: (cubit) async {
        final loadFuture = cubit.load();
        await cubit.rename(0, 'BASS');
        await loadFuture;
      },
      skip: 1,
      expect: () => [
        isA<TracksState>().having((s) => s.given, 'names', {
          0: 'BASS',
          3: 'KEYS',
        }),
      ],
      verify: (_) async =>
          expect(await settings.loadTrackNames(), {0: 'BASS', 3: 'KEYS'}),
    );

    group('when a name cannot be saved', () {
      late _RefusingStore store;

      setUp(() {
        store = _RefusingStore();
        settings = SettingsRepository(store: store);
      });

      blocTest<TracksCubit, TracksState>(
        'rename keeps the name and reports the error',
        build: () => TracksCubit(settings: settings),
        act: (cubit) => cubit.rename(1, 'Guitar'),
        expect: () => [
          isA<TracksState>().having((s) => s.names[1], 'name', 'Guitar'),
        ],
        errors: () => [isA<StateError>()],
      );

      test('rename says the name was not saved, before the names were read '
          'and after (SEG-152)', () async {
        final cubit = TracksCubit(settings: settings);
        addTearDown(cubit.close);
        var refused = 0;
        await cubit.rename(1, 'Guitar', onNotSaved: () => refused++);
        expect(refused, 1);
        await cubit.rename(1, 'Bass', onNotSaved: () => refused++);
        expect(refused, 2);
      });
    });

    test('a saved rename does not say otherwise', () async {
      final cubit = TracksCubit(settings: settings);
      addTearDown(cubit.close);
      var refused = 0;
      await cubit.rename(1, 'Guitar', onNotSaved: () => refused++);
      await cubit.rename(1, 'Bass', onNotSaved: () => refused++);
      expect(refused, 0);
      expect(await settings.loadTrackNames(), {1: 'Bass'});
    });

    blocTest<TracksCubit, TracksState>(
      "with no names of its own yet, load takes the console's (SEG-252)",
      setUp: () => store.setString('track_name.2', 'GUITAR'),
      build: () => TracksCubit(settings: settings),
      act: (cubit) => cubit.load(),
      expect: () => [
        isA<TracksState>().having((s) => s.given, 'names', {2: 'GUITAR'}),
      ],
    );

    blocTest<TracksCubit, TracksState>(
      "install replaces every name and leaves the console's old ones stored "
      '(SEG-252)',
      setUp: () => store.setString('track_name.0', 'VOX'),
      build: () => TracksCubit(settings: settings),
      act: (cubit) async {
        await cubit.load();
        await cubit.install({1: ' Bass ', 2: ' '});
      },
      skip: 1,
      expect: () => [
        isA<TracksState>().having((s) => s.given, 'names', {1: 'Bass'}),
      ],
      verify: (_) async {
        expect(await settings.loadTrackNames(), {1: 'Bass'});
        expect(await settings.loadConsoleTrackNames(8), {0: 'VOX'});
      },
    );

    test('a rename waits for the session operation to end, and is dropped '
        "when it brought another session's names (SEG-252)", () async {
      final cubit = TracksCubit(settings: settings);
      addTearDown(cubit.close);
      await cubit.load();

      final save = Completer<void>();
      cubit.holdRenames(save.future);
      final kept = cubit.rename(0, 'Bass');
      await pumpEventQueue();
      expect(cubit.state.given, isEmpty);
      save.complete();
      await kept;
      expect(cubit.state.given, {0: 'Bass'});

      final open = Completer<void>();
      cubit.holdRenames(open.future);
      final dropped = cubit.rename(0, 'Late');
      await cubit.install({0: 'Vox', 1: 'Keys'});
      open.complete();
      await dropped;
      expect(cubit.state.given, {0: 'Vox', 1: 'Keys'});
      expect(await settings.loadTrackNames(), {0: 'Vox', 1: 'Keys'});
    });

    group('when the stored names cannot be read', () {
      late _FailingSettings failing;

      setUp(() {
        failing = _FailingSettings();
        when(() => failing.loadConsoleTrackNames(any()))
            .thenAnswer((_) async => {});
      });

      blocTest<TracksCubit, TracksState>(
        'a rename shows and is not written over them, and a session does not '
        'settle',
        setUp: () => when(failing.loadTrackNames).thenThrow(StateError('io')),
        build: () => TracksCubit(settings: failing),
        act: (cubit) async {
          var refused = 0;
          await cubit.rename(0, 'Bass', onNotSaved: () => refused++);
          expect(refused, 1);
          await expectLater(cubit.settle(), throwsStateError);
        },
        expect: () => [
          isA<TracksState>().having((s) => s.given, 'names', {0: 'Bass'}),
        ],
        errors: () => [isStateError, isStateError],
        verify: (_) => verifyNever(() => failing.saveTrackNames(any())),
      );

      blocTest<TracksCubit, TracksState>(
        'once they can be, the rename goes over them and is written',
        setUp: () {
          var reads = 0;
          when(failing.loadTrackNames).thenAnswer(
            (_) async =>
                reads++ == 0 ? throw StateError('io') : {0: 'Vox', 3: 'Keys'},
          );
          when(() => failing.saveTrackNames(any())).thenAnswer((_) async {});
        },
        build: () => TracksCubit(settings: failing),
        act: (cubit) async {
          await cubit.rename(0, 'Bass');
          await cubit.settle();
        },
        skip: 1,
        expect: () => [
          isA<TracksState>().having((s) => s.given, 'names', {
            0: 'Bass',
            3: 'Keys',
          }),
        ],
        errors: () => [isStateError],
        verify: (_) =>
            verify(() => failing.saveTrackNames({0: 'Bass', 3: 'Keys'}))
                .called(1),
      );
    });
  });
}

class _RefusingStore extends FakeKeyValueStore {
  @override
  Future<void> setString(String key, String value) async {
    throw StateError('disk full');
  }
}

class _FailingSettings extends Mock implements SettingsRepository;
