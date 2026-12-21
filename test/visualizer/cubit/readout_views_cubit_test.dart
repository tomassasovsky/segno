import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/visualizer/cubit/readout_views_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

class _MockSettings extends Mock implements SettingsRepository;

void main() {
  late _MockSettings settings;
  final timed = ReadoutViewSetup.defaults.withView(
    ReadoutViewChoice.time,
    on: true,
  );

  setUpAll(() => registerFallbackValue(ReadoutViewSetup.defaults));

  setUp(() {
    settings = _MockSettings();
    when(() => settings.loadReadoutViews())
        .thenAnswer((_) async => ReadoutViewSetup.defaults);
    when(() => settings.saveReadoutViews(any())).thenAnswer((_) async {});
  });

  ReadoutViewsCubit build() => ReadoutViewsCubit(settings: settings);

  group(ReadoutViewsCubit, () {
    test('starts on the selected track alone', () {
      expect(build().state, ReadoutViewSetup.defaults);
    });

    blocTest<ReadoutViewsCubit, ReadoutViewSetup>(
      'load restores the saved setup, once',
      setUp: () =>
          when(() => settings.loadReadoutViews())
              .thenAnswer((_) async => timed),
      build: build,
      act: (cubit) async {
        await cubit.load();
        await cubit.load();
      },
      expect: () => [timed],
      verify: (_) => verify(() => settings.loadReadoutViews()).called(1),
    );

    blocTest<ReadoutViewsCubit, ReadoutViewSetup>(
      'a load that ends after an edit keeps the edit',
      setUp: () =>
          when(() => settings.loadReadoutViews())
              .thenAnswer((_) async => ReadoutViewSetup.defaults),
      build: build,
      act: (cubit) async {
        final loading = cubit.load();
        await cubit.setView(ReadoutViewChoice.time, on: true);
        await loading;
      },
      expect: () => [timed],
    );

    blocTest<ReadoutViewsCubit, ReadoutViewSetup>(
      'turns a view on, moves it and starts on it, saving each change',
      build: build,
      act: (cubit) async {
        await cubit.setView(ReadoutViewChoice.time, on: true);
        await cubit.move(2, 0);
        await cubit.startOn(ReadoutViewChoice.time);
      },
      expect: () => [
        timed,
        timed.moved(2, 0),
        timed.moved(2, 0).startingOn(ReadoutViewChoice.time),
      ],
      verify: (_) => verify(() => settings.saveReadoutViews(any())).called(3),
    );

    blocTest<ReadoutViewsCubit, ReadoutViewSetup>(
      'a change that changes nothing is not saved',
      build: build,
      act: (cubit) async {
        await cubit.setView(ReadoutViewChoice.selectedTrack, on: false);
        await cubit.startOn(ReadoutViewChoice.song);
      },
      expect: () => <ReadoutViewSetup>[],
      verify: (_) => verifyNever(() => settings.saveReadoutViews(any())),
    );
  });
}
