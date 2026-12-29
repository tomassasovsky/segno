import 'dart:convert';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/cubit/library_sounds_cubit.dart';
import 'package:segno/library/view/library_sounds_card.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/helpers.dart';

class _MockLibraryCubit extends MockCubit<LibraryState> implements LibraryCubit;

FxUserPreset _sound(String name, TrackEffectType type) => FxUserPreset(
  id: 'p-$name',
  name: name,
  entries: [BuiltInEffect(type: type)],
  isRack: false,
);

void main() {
  late Directory temp;
  late FakeDrive drive;
  late FxPresetsCubit presets;
  late LibrarySoundsCubit sounds;
  late AppLocalizations l10n;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('segno_sounds_card');
    drive = FakeDrive(temp.path, storageIo: FakeStorageIo());
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  tearDown(() async {
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  void onDrive(FxUserPreset sound) =>
      File('${drive.mount}/Segno/Sounds/${sound.name}.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(sound.toJson()));

  Future<void> pump(
    WidgetTester tester, {
    List<String> alsoSaved = const [],
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // Made in the test's own zone, so its writes run on the test's clock.
    presets = FxPresetsCubit(
      settings: SettingsRepository(store: FakeKeyValueStore()),
    );
    addTearDown(presets.close);
    for (final name in ['Warm', ...alsoSaved]) {
      await presets.save(
        name: name,
        entries: [BuiltInEffect(type: TrackEffectType.drive)],
      );
    }
    final library = _MockLibraryCubit();
    when(() => library.state).thenReturn(LibraryState(volumes: drive.current));
    sounds = LibrarySoundsCubit(storage: drive)..watchDrives();
    addTearDown(sounds.close);
    // Real files: they are read outside the fake clock.
    await tester.runAsync(sounds.readDrive);
    await tester.pumpApp(
      MultiBlocProvider(
        providers: [
          BlocProvider<LibraryCubit>.value(value: library),
          BlocProvider.value(value: sounds),
          BlocProvider.value(value: presets),
        ],
        child: const Scaffold(body: LibrarySoundsCard()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('counts the saved sounds and the drive’s', (tester) async {
    onDrive(_sound('Bright', TrackEffectType.delay));
    onDrive(_sound('Hall', TrackEffectType.reverb));
    await pump(tester);
    expect(
      find.text(l10n.libraryMySounds(1, 2, drive.volume.label)),
      findsOneWidget,
    );
    expect(find.text(l10n.libraryAddFromUsb(2)), findsOneWidget);
    expect(find.text(l10n.libraryCopyToUsb(1)), findsOneWidget);
  });

  testWidgets('Copy N to USB writes each saved sound as its name in '
      'Segno/Sounds', (tester) async {
    await pump(tester);
    // The copy writes real files: it runs outside the fake clock.
    await tester.runAsync(() async {
      final copied = sounds.stream.firstWhere(
        (s) => s.copy == LibrarySoundsCopy.copied && s.onDrive.isNotEmpty,
      );
      await tester.tap(find.byKey(const Key('library_sounds_copy')));
      await copied.timeout(const Duration(seconds: 10));
    });
    await tester.pumpAndSettle();
    final written = FxUserPreset.fromJson(
      jsonDecode(
        File('${drive.mount}/Segno/Sounds/Warm.json').readAsStringSync(),
      ),
    );
    expect(written?.name, 'Warm');
    expect(find.text(l10n.libraryCopiedToUsb(1)), findsOneWidget);
    expect(find.text(l10n.libraryAddFromUsb(1)), findsOneWidget);
  });

  testWidgets('names the drive cannot tell apart are each written', (
    tester,
  ) async {
    await pump(tester, alsoSaved: ['A:B', 'A/B']);
    await tester.runAsync(() async {
      final copied = sounds.stream.firstWhere(
        (s) => s.copy == LibrarySoundsCopy.copied,
      );
      await sounds.copyToDrive(presets.state);
      await copied.timeout(const Duration(seconds: 10));
    });
    await tester.pumpAndSettle();
    expect(sounds.state.onDrive.map((s) => s.name).toSet(), {
      'Warm',
      'A:B',
      'A/B',
    });
  });

  testWidgets('Add N from USB adds new names without asking', (tester) async {
    onDrive(_sound('Bright', TrackEffectType.delay));
    await pump(tester);
    await tester.tap(find.byKey(const Key('library_sounds_add')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('library_sounds_clash')), findsNothing);
    expect(presets.state.map((p) => p.name), ['Warm', 'Bright']);
    expect(find.text(l10n.libraryAddedFromUsb(1)), findsOneWidget);
  });

  group('a name already there asks first', () {
    setUp(() {
      onDrive(_sound('warm', TrackEffectType.reverb));
      onDrive(_sound('Bright', TrackEffectType.delay));
    });

    Future<void> answer(WidgetTester tester, String key) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('library_sounds_add')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.librarySoundsClashTitle(1)), findsOneWidget);
      expect(find.text('warm'), findsOneWidget);
      // One add at a time: Add waits while the question is up.
      final add = tester.widget<LibraryButton>(
        find.byKey(const Key('library_sounds_add')),
      );
      expect(add.onTap, isNull);
      expect(
        find.text(
          '${l10n.librarySoundsClashReplaceLine} '
          '${l10n.librarySoundsClashKeepLine(1)}',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    testWidgets('Keep mine adds only the new name', (tester) async {
      await answer(tester, 'library_sounds_clash_keep');
      expect(presets.state.map((p) => p.name), ['Warm', 'Bright']);
      final warm = presets.state.first.entries.single as BuiltInEffect;
      expect(warm.type, TrackEffectType.drive);
      expect(find.text(l10n.libraryAddedFromUsb(1)), findsOneWidget);
    });

    testWidgets('Replace takes the drive’s sound under the saved name', (
      tester,
    ) async {
      await answer(tester, 'library_sounds_clash_replace');
      expect(presets.state.map((p) => p.name), ['Warm', 'Bright']);
      final warm = presets.state.first.entries.single as BuiltInEffect;
      expect(warm.type, TrackEffectType.reverb);
      // The replaced sound is not counted as added.
      expect(find.text(l10n.libraryAddedReplacedFromUsb(1, 1)), findsOneWidget);
    });

    testWidgets('Cancel adds nothing', (tester) async {
      await answer(tester, 'library_sounds_clash_cancel');
      expect(presets.state.map((p) => p.name), ['Warm']);
    });
  });

  testWidgets('past three names it lists two and "and N more", and with '
      'nothing new it says only what Replace does', (tester) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      const Scaffold(
        body: Center(
          child: LibrarySoundsClashSheet(
            names: ['A', 'B', 'C', 'D', 'E'],
            others: 0,
          ),
        ),
      ),
    );
    expect(find.text('A'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
    expect(find.text('C'), findsNothing);
    expect(find.text(l10n.librarySoundsClashMore(3)), findsOneWidget);
    expect(find.text(l10n.librarySoundsClashReplaceLine), findsOneWidget);
    final height = tester.getSize(find.byType(LibrarySoundsClashSheet)).height;
    await tester.pumpApp(
      const Scaffold(
        body: Center(child: LibrarySoundsClashSheet(names: ['A'], others: 2)),
      ),
    );
    expect(
      tester.getSize(find.byType(LibrarySoundsClashSheet)).height,
      height,
      reason: 'one size whatever the drive holds',
    );
  });
}
