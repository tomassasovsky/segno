import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../../helpers/helpers.dart';

void main() {
  late SettingsRepository settings;

  setUp(() => settings = SettingsRepository(store: FakeKeyValueStore()));

  group(AppearanceCubit, () {
    test('starts on the board defaults', () {
      expect(
        AppearanceCubit(settings: settings).state,
        const AppearanceSettings(),
      );
    });

    blocTest<AppearanceCubit, AppearanceSettings>(
      'load restores the saved choices',
      setUp: () => settings.saveAppearance(
        const AppearanceSettings(trackView: TrackView.waves),
      ),
      build: () => AppearanceCubit(settings: settings),
      act: (cubit) => cubit.load(),
      expect: () => [const AppearanceSettings(trackView: TrackView.waves)],
    );

    blocTest<AppearanceCubit, AppearanceSettings>(
      'choose emits and saves the new choices',
      build: () => AppearanceCubit(settings: settings),
      act: (cubit) => cubit.choose(
        const AppearanceSettings(overdubColour: OverdubColour.red),
      ),
      expect: () => [
        const AppearanceSettings(overdubColour: OverdubColour.red),
      ],
      verify: (_) async => expect(
        (await settings.loadAppearance()).overdubColour,
        OverdubColour.red,
      ),
    );

    blocTest<AppearanceCubit, AppearanceSettings>(
      'choosing the current choices emits nothing',
      build: () => AppearanceCubit(settings: settings),
      act: (cubit) => cubit.choose(const AppearanceSettings()),
      expect: () => <AppearanceSettings>[],
    );

    blocTest<AppearanceCubit, AppearanceSettings>(
      'reset puts every choice back to its default',
      build: () => AppearanceCubit(settings: settings),
      seed: () => const AppearanceSettings(
        trackView: TrackView.rings,
        motion: StageMotion.reduced,
      ),
      act: (cubit) => cubit.reset(),
      expect: () => [const AppearanceSettings()],
      verify: (_) async =>
          expect(await settings.loadAppearance(), const AppearanceSettings()),
    );
  });
}
