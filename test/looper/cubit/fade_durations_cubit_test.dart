import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/cubit/fade_durations_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/test_fade_settings.dart';

/// A store whose writes land and then throw, and whose repair is refused
/// while [refuse] holds: the owner then owes the value.
class _FailingStore extends FakeKeyValueStore {
  bool refuse = false;

  @override
  Future<void> setString(String key, String value) async {
    await super.setString(key, value);
    if (refuse) throw StateError('wrote before reporting failure');
  }

  @override
  Future<void> remove(String key) async {
    if (refuse) throw StateError('remove refused');
    await super.remove(key);
  }
}

/// The durations at [defaultMs].
Matcher _durations(int defaultMs) =>
    isA<FadeDurations>().having((d) => d.defaultMs, 'defaultMs', defaultMs);

void main() {
  late FadeSettings settings;

  setUp(() => settings = testFadeSettings());
  tearDown(() => settings.close());

  blocTest<FadeDurationsCubit, FadeDurations?>(
    'is empty while the saved durations need recovery',
    build: () => FadeDurationsCubit(settings: settings),
    expect: () => <FadeDurations?>[],
    verify: (cubit) {
      expect(settings.needsRecovery, isTrue);
      expect(cubit.state, isNull);
    },
  );

  blocTest<FadeDurationsCubit, FadeDurations?>(
    'holds the live durations once loaded, and follows a change',
    build: () => FadeDurationsCubit(settings: settings),
    act: (cubit) async {
      await settings.load();
      cubit.setUnit(FadeUnit.seconds);
      await pumpEventQueue();
      await settings.setDefault(2500);
    },
    expect: () => [
      FadeDurations.defaults,
      FadeDurations(unit: FadeUnit.seconds),
      _durations(2500),
    ],
    verify: (cubit) => expect(cubit.state, same(settings.live)),
  );

  blocTest<FadeDurationsCubit, FadeDurations?>(
    'a track that is reset takes the time every track starts with',
    build: () => FadeDurationsCubit(settings: settings),
    act: (cubit) async {
      await settings.load();
      cubit.setUnit(FadeUnit.seconds);
      await pumpEventQueue();
      await settings.setOverride(2, 9000);
      expect(cubit.state!.valueOf(2), 9000);
      cubit.reset(2);
      await pumpEventQueue();
    },
    verify: (cubit) {
      expect(cubit.state!.valueOf(2), 4000);
      expect(cubit.state!.overrides, isEmpty);
    },
  );

  group('an owner that needs recovery again', () {
    late _FailingStore store;
    late FadeSettings owing;

    setUp(() {
      store = _FailingStore();
      owing = testFadeSettings(settings: SettingsRepository(store: store));
    });
    tearDown(() => owing.close());

    blocTest<FadeDurationsCubit, FadeDurations?>(
      'goes back to empty, and comes back once it recovers',
      build: () => FadeDurationsCubit(settings: owing),
      act: (cubit) async {
        await owing.load();
        store.refuse = true;
        await expectLater(owing.setDefault(8), throwsStateError);
        expect(owing.needsRecovery, isTrue);
        store.refuse = false;
        expect(await owing.recover(), isTrue);
      },
      expect: () => [_durations(4000), isNull, _durations(4000)],
      verify: (cubit) => expect(cubit.state, same(owing.live)),
    );
  });

  group('an edit that is refused', () {
    late _FailingStore store;
    late FadeSettings refusing;
    var locked = false;
    var inSession = false;

    setUp(() {
      locked = inSession = false;
      store = _FailingStore();
      refusing = testFadeSettings(
        settings: SettingsRepository(store: store),
        blocked: () => locked,
        sessionBlocked: () => inSession,
      );
    });
    tearDown(() => refusing.close());

    final edits = <String, void Function(FadeDurationsCubit)>{
      'the unit': (cubit) => cubit.setUnit(FadeUnit.seconds),
      'a step': (cubit) => cubit.step(1, 1),
      'a reset': (cubit) => cubit.reset(1),
    };
    for (final MapEntry(key: name, value: edit) in edits.entries) {
      for (final (why, lock) in [
        ('takes are locked', () => locked = true),
        ('a session is changing', () => inSession = true),
      ]) {
        blocTest<FadeDurationsCubit, FadeDurations?>(
          '$name does nothing while $why',
          build: () => FadeDurationsCubit(settings: refusing),
          act: (cubit) async {
            await refusing.load();
            await refusing.setOverride(1, 2);
            lock();
            edit(cubit);
            await pumpEventQueue();
          },
          verify: (_) =>
              expect(refusing.live, FadeDurations(passOverrides: const {1: 2})),
        );
      }

      // An error nobody catches restarts the app.
      blocTest<FadeDurationsCubit, FadeDurations?>(
        '$name reports a write that fails on the cubit',
        build: () => FadeDurationsCubit(settings: refusing),
        act: (cubit) async {
          await refusing.load();
          await refusing.setOverride(1, 2);
          store.refuse = true;
          edit(cubit);
          await pumpEventQueue();
          store.refuse = false;
        },
        errors: () => [isStateError],
      );
    }
  });

  blocTest<FadeDurationsCubit, FadeDurations?>(
    'stops following the owner when closed',
    build: () => FadeDurationsCubit(settings: settings),
    act: (cubit) async {
      await cubit.close();
      await settings.load();
      cubit.setUnit(FadeUnit.seconds);
      await pumpEventQueue();
    },
    expect: () => <FadeDurations?>[],
    verify: (cubit) => expect(cubit.state, isNull),
  );
}
