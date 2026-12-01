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

void main() {
  late FadeSettings settings;

  setUp(() => settings = testFadeSettings());
  tearDown(() => settings.close());

  test('is empty while the saved durations need recovery', () {
    final cubit = FadeDurationsCubit(settings: settings);
    addTearDown(cubit.close);
    expect(settings.needsRecovery, isTrue);
    expect(cubit.state, isNull);
  });

  test('holds the live durations once loaded, and follows a change', () async {
    final cubit = FadeDurationsCubit(settings: settings);
    addTearDown(cubit.close);
    await settings.load();
    await pumpEventQueue();
    expect(cubit.state, same(settings.live));

    await settings.setDefault(2500);
    await pumpEventQueue();
    expect(cubit.state, same(settings.live));
    expect(cubit.state!.defaultMs, 2500);
  });

  test('goes back to empty when the owner needs recovery again, and comes '
      'back once it recovers', () async {
    final store = _FailingStore();
    final owing = testFadeSettings(settings: SettingsRepository(store: store));
    addTearDown(owing.close);
    final cubit = FadeDurationsCubit(settings: owing);
    addTearDown(cubit.close);
    await owing.load();
    await pumpEventQueue();
    expect(cubit.state, isNotNull);

    store.refuse = true;
    await expectLater(owing.setDefault(8000), throwsStateError);
    await pumpEventQueue();
    expect(owing.needsRecovery, isTrue);
    expect(cubit.state, isNull);

    store.refuse = false;
    expect(await owing.recover(), isTrue);
    await pumpEventQueue();
    expect(cubit.state, same(owing.live));
  });

  test('stops following the owner when closed', () async {
    final cubit = FadeDurationsCubit(settings: settings);
    await cubit.close();
    await settings.load();
    await pumpEventQueue();
    expect(cubit.state, isNull);
  });
}
