import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/looper/looper.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';

void main() {
  late SettingsRepository settings;

  setUp(() => settings = SettingsRepository(store: FakeKeyValueStore()));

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
      verify: (_) async => expect(await settings.loadTrackName(1), 'Guitar'),
    );

    blocTest<TracksCubit, TracksState>(
      'rename ignores blank input',
      build: () => TracksCubit(settings: settings),
      act: (cubit) => cubit.rename(0, '   '),
      expect: () => <TracksState>[],
    );

    blocTest<TracksCubit, TracksState>(
      'load restores persisted names',
      setUp: () => settings.saveTrackName(0, 'VOX'),
      build: () => TracksCubit(settings: settings),
      act: (cubit) => cubit.load(),
      expect: () => [
        isA<TracksState>().having((s) => s.names[0], 'name', 'VOX'),
      ],
    );

    blocTest<TracksCubit, TracksState>(
      'rename during load keeps the renamed value',
      build: () => TracksCubit(settings: settings),
      act: (cubit) async {
        final loadFuture = cubit.load();
        await cubit.rename(0, 'BASS');
        await loadFuture;
      },
      expect: () => [
        isA<TracksState>().having((s) => s.names[0], 'name', 'BASS'),
      ],
      verify: (_) async => expect(await settings.loadTrackName(0), 'BASS'),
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

      test('renameAll tries every name and throws the first failure', () async {
        final cubit = TracksCubit(settings: settings);
        addTearDown(cubit.close);
        await expectLater(
          cubit.renameAll({0: 'VOX', 1: 'BASS'}),
          throwsA(
            isA<StateError>().having((e) => e.message, 'message', 'write 1'),
          ),
        );
        expect(cubit.state.names.take(2), ['VOX', 'BASS']);
        expect(store.writes, 2);
      });
    });
  });
}

class _RefusingStore extends FakeKeyValueStore {
  int writes = 0;

  @override
  Future<void> setString(String key, String value) async {
    writes++;
    throw StateError('write $writes');
  }
}
