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

    test('a choice made after the stored ones failed to load saves only '
        'itself', () async {
      final store = FakeKeyValueStore();
      final stored = SettingsRepository(store: store);
      await stored.saveAppearance(
        const AppearanceSettings(
          trackView: TrackView.rings,
          motion: StageMotion.reduced,
        ),
      );
      final failing = _FailingLoad(store: store);
      final cubit = AppearanceCubit(settings: failing);
      addTearDown(cubit.close);
      await cubit.load();
      expect(cubit.state, const AppearanceSettings());

      await cubit.choose(
        cubit.state.copyWith(overdubColour: OverdubColour.red),
      );
      expect(
        await stored.loadAppearance(),
        const AppearanceSettings(
          trackView: TrackView.rings,
          motion: StageMotion.reduced,
          overdubColour: OverdubColour.red,
        ),
      );

      // A later read that works shows the stored choices with the new one.
      failing.fails = false;
      await cubit.load();
      expect(
        cubit.state,
        const AppearanceSettings(
          trackView: TrackView.rings,
          motion: StageMotion.reduced,
          overdubColour: OverdubColour.red,
        ),
      );
    });

    test('a choice made while the read is out survives it', () async {
      await settings.saveAppearance(
        const AppearanceSettings(trackView: TrackView.waves),
      );
      final cubit = AppearanceCubit(settings: settings);
      addTearDown(cubit.close);
      final loading = cubit.load();
      await cubit.choose(cubit.state.copyWith(motion: StageMotion.reduced));
      await loading;
      expect(
        cubit.state,
        const AppearanceSettings(
          trackView: TrackView.waves,
          motion: StageMotion.reduced,
        ),
      );
    });

    test('a reset while the read is out wins over it', () async {
      await settings.saveAppearance(
        const AppearanceSettings(
          trackView: TrackView.waves,
          motion: StageMotion.reduced,
        ),
      );
      final cubit = AppearanceCubit(settings: settings);
      addTearDown(cubit.close);
      final loading = cubit.load();
      await cubit.reset();
      await loading;
      expect(cubit.state, const AppearanceSettings());
      expect(await settings.loadAppearance(), const AppearanceSettings());
    });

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

/// A settings repository whose Appearance read fails while [fails] is set.
class _FailingLoad extends SettingsRepository {
  new({required super.store});

  bool fails = true;

  @override
  Future<AppearanceSettings> loadAppearance() async {
    if (fails) throw StateError('store unreadable');
    return await super.loadAppearance();
  }
}
