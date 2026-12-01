import 'package:flutter_test/flutter_test.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/cubit/fade_durations_cubit.dart';

import '../../helpers/test_fade_settings.dart';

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

  test('stops following the owner when closed', () async {
    final cubit = FadeDurationsCubit(settings: settings);
    await cubit.close();
    await settings.load();
    await pumpEventQueue();
    expect(cubit.state, isNull);
  });
}
