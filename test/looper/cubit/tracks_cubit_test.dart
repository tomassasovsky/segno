import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/model/track_rename_result.dart';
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
      // The stored names, read first.
      skip: 1,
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
        'the track keeps its old name, and a later save cannot write the '
        'refused one (SEG-152)',
        build: () => TracksCubit(settings: settings),
        act: (cubit) async {
          final results = <TrackRenameResult>[];
          await cubit.rename(1, 'Guitar', onResult: results.add);
          expect(results, [TrackRenameResult.failed]);
          expect(cubit.state.given, isEmpty);

          store.full = false;
          await cubit.save();
          expect(await settings.loadTrackNames(), isEmpty);
          await cubit.rename(1, 'Bass', onResult: results.add);
          expect(results.last, TrackRenameResult.saved);
        },
        // The stored names, read first.
        skip: 1,
        expect: () => [
          isA<TracksState>().having((s) => s.given, 'names', {1: 'Bass'}),
        ],
        errors: () => [isStateError],
        verify: (_) async =>
            expect(await settings.loadTrackNames(), {1: 'Bass'}),
      );
    });

    test('a rename cancelled while a session operation holds it is dropped '
        '(SEG-152)', () async {
      final cubit = TracksCubit(settings: settings);
      addTearDown(cubit.close);
      final end = Completer<void>();
      cubit.holdRenames(end.future);
      final results = <TrackRenameResult>[];
      final rename = cubit.rename(0, 'Bass', onResult: results.add);
      await pumpEventQueue();
      cubit.cancelRename();
      end.complete();
      await rename;
      expect(results, [TrackRenameResult.dropped]);
      expect(cubit.state.given, isEmpty);
      expect(await settings.loadTrackNames(), isNull);
    });

    group('while a name is being written', () {
      late _FailingSettings slow;
      late Completer<void> write;
      late List<Map<int, String>> written;

      setUp(() {
        slow = _FailingSettings();
        write = Completer<void>();
        written = [];
        when(() => slow.loadConsoleTrackNames(any()))
            .thenAnswer((_) async => {});
        when(slow.loadTrackNames).thenAnswer((_) async => {0: 'Vox'});
        Future<void> save(Invocation call) async {
          written.add(call.positionalArguments.single as Map<int, String>);
          if (written.length == 1) await write.future;
        }

        when(() => slow.saveTrackRename(any())).thenAnswer(save);
        when(() => slow.saveTrackNames(any())).thenAnswer(save);
      });

      test(
        'Cancel no longer drops it: it is stored and shown (SEG-152)',
        () async {
          final cubit = TracksCubit(settings: slow);
          addTearDown(cubit.close);
          final results = <TrackRenameResult>[];
          final rename = cubit.rename(0, 'Bass', onResult: results.add);
          await pumpEventQueue();
          cubit.cancelRename();
          write.complete();
          await rename;
          expect(results, [TrackRenameResult.saved]);
          expect(cubit.state.given, {0: 'Bass'});
          expect(written, [
            {0: 'Bass'},
          ]);
        },
      );

      test('a save of every name waits for it and writes the new name '
          '(SEG-152)', () async {
        final cubit = TracksCubit(settings: slow);
        addTearDown(cubit.close);
        final rename = cubit.rename(0, 'Bass');
        await pumpEventQueue();
        final save = cubit.save();
        await pumpEventQueue();
        expect(written, hasLength(1));
        write.complete();
        await rename;
        await save;
        expect(written, [
          {0: 'Bass'},
          {0: 'Bass'},
        ]);
      });

      test(
        "a session's names are written after it, and stay (SEG-152)",
        () async {
          final cubit = TracksCubit(settings: slow);
          addTearDown(cubit.close);
          final results = <TrackRenameResult>[];
          final rename = cubit.rename(0, 'Bass', onResult: results.add);
          await pumpEventQueue();
          final install = cubit.install({0: 'Keys'});
          await pumpEventQueue();
          expect(written, hasLength(1));
          write.complete();
          await rename;
          await install;
          expect(results, [TrackRenameResult.dropped]);
          expect(cubit.state.given, {0: 'Keys'});
          expect(written.last, {0: 'Keys'});
        },
      );

      test('a session waits for it, so it saves the new name', () async {
        final cubit = TracksCubit(settings: slow);
        addTearDown(cubit.close);
        final rename = cubit.rename(0, 'Bass');
        await pumpEventQueue();
        var settled = false;
        final settle = cubit.settle().then((_) => settled = true);
        await pumpEventQueue();
        expect(settled, isFalse);
        write.complete();
        await rename;
        await settle;
        expect(cubit.state.given, {0: 'Bass'});
      });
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
      final results = <TrackRenameResult>[];
      final dropped = cubit.rename(0, 'Late', onResult: results.add);
      await cubit.install({0: 'Vox', 1: 'Keys'});
      open.complete();
      await dropped;
      expect(results, [TrackRenameResult.dropped]);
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
        'a rename fails and is not written over them, and a session does not '
        'settle',
        setUp: () => when(failing.loadTrackNames).thenThrow(StateError('io')),
        build: () => TracksCubit(settings: failing),
        act: (cubit) async {
          final results = <TrackRenameResult>[];
          await cubit.rename(0, 'Bass', onResult: results.add);
          expect(results, [TrackRenameResult.failed]);
          await expectLater(cubit.settle(), throwsStateError);
        },
        expect: () => <TracksState>[],
        errors: () => [isStateError, isStateError],
        verify: (_) => verifyNever(() => failing.saveTrackRename(any())),
      );

      blocTest<TracksCubit, TracksState>(
        'once they can be, the rename goes over them and is written',
        setUp: () {
          var reads = 0;
          when(failing.loadTrackNames).thenAnswer(
            (_) async =>
                reads++ == 0 ? throw StateError('io') : {0: 'Vox', 3: 'Keys'},
          );
          when(() => failing.saveTrackRename(any())).thenAnswer((_) async {});
        },
        build: () => TracksCubit(settings: failing),
        act: (cubit) async {
          await cubit.rename(0, 'Bass');
          await cubit.rename(0, 'Bass');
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
            verify(() => failing.saveTrackRename({0: 'Bass', 3: 'Keys'}))
                .called(1),
      );
    });
  });
}

/// Refuses every save the caller waits for while [full]. The ordinary writes
/// hold, as on the console.
class _RefusingStore extends FakeKeyValueStore {
  bool full = true;

  @override
  Future<void> save(Map<String, Object?> values) async {
    if (full) throw StateError('disk full');
    await super.save(values);
  }
}

class _FailingSettings extends Mock implements SettingsRepository;
