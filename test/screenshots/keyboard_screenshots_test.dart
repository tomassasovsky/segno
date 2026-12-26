@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/loop_settings/tempo_entry_sheet.dart';
import 'package:segno/looper/view/rename_track_dialog.dart';
import 'package:segno/wifi/view/network_password_sheet.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';

class _FullStore extends FakeKeyValueStore {
  @override
  Future<void> setString(String key, String value) =>
      throw StateError('disk full');
}

/// The Keyboard boards: renaming a track with caps locked, a Wi-Fi
/// password, and the number pad for a tempo.
/// Renders only with `--update-goldens`, like the other suites here.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  Future<void> show(
    WidgetTester tester,
    void Function(BuildContext context) open, {
    Locale? locale,
    bool largeText = false,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      Builder(
        builder: (context) => Center(
          child: TextButton(
            key: const Key('open'),
            onPressed: () => open(context),
            child: const Text('open'),
          ),
        ),
      ),
      locale: locale,
      largeText: largeText,
    );
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
  }

  testWidgets('rename', (tester) async {
    await show(
      tester,
      (context) => unawaited(
        showConsoleRenameSheet(
          context,
          title: 'Rename track 3',
          hint: "The track's colour and pedal stay the same.",
          actionLabel: 'Rename',
          capsLock: true,
          current: 'RC20 LOO',
          fieldLabel: 'Track name',
        ),
      ),
    );
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/keyboard_rename.png'),
    );
    await tester.tap(find.byKey(const Key('keyboard_layer')));
    await tester.pump();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/keyboard_rename_symbols.png'),
    );
  }, skip: !rendersScreenshots);

  // A track name that could not be saved (SEG-152).
  for (final (suffix, language, large) in const [
    ('', 'en', false),
    ('_es', 'es', false),
    ('_es_large', 'es', true),
  ]) {
    testWidgets('rename, not saved$suffix', (tester) async {
      final cubit = TracksCubit(
        settings: SettingsRepository(store: _FullStore()),
      );
      addTearDown(cubit.close);
      await show(
        tester,
        (context) => unawaited(
          showRenameTrackDialog(
            context: context,
            cubit: cubit,
            channel: 2,
            current: 'RC20 LOOP',
          ),
        ),
        locale: Locale(language),
        largeText: large,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/keyboard_rename_not_saved$suffix.png'),
      );
    }, skip: !rendersScreenshots);
  }

  testWidgets('password', (tester) async {
    await show(
      tester,
      (context) =>
          unawaited(showNetworkPasswordSheet(context, ssid: 'HomeNet')),
    );
    for (final key in 'tidepool7'.split('')) {
      await tester.tap(find.widgetWithText(GestureDetector, key).first);
      await tester.pump();
    }
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/keyboard_password.png'),
    );
    await tester.tap(find.byKey(const Key('keyboard_layer')));
    await tester.pump();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/keyboard_password_symbols.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('numbers', (tester) async {
    await show(
      tester,
      (context) => unawaited(showTempoEntrySheet(context, current: 84)),
    );
    for (final key in ['9', '2']) {
      await tester.tap(find.widgetWithText(GestureDetector, key).first);
      await tester.pump();
    }
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/keyboard_numbers.png'),
    );
  }, skip: !rendersScreenshots);
}
