@Tags(['screenshots'])
library;

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:session_repository/session_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/setlists_library.dart';
import '../helpers/text_fit.dart';

/// Images of the Library's Setlists section to compare with its drawings
/// (SEG-309). CI renders them into the `screenshots` artifact; nothing
/// compares pixels.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  setUp(() => WidgetsApp.debugAllowBannerOverride = false);
  tearDown(() => WidgetsApp.debugAllowBannerOverride = true);

  void scene(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(
        'Setlists: $name',
        (tester) =>
            withClock(Clock.fixed(DateTime(2026, 12, 21, 23, 6)), () async {
              await body(tester);
              expect(tester.takeException(), isNull);
              await expectLater(
                find.byType(Navigator).first,
                matchesGoldenFile('goldens/setlists_$name.png'),
              );
            }),
        skip: !rendersScreenshots,
      );

  /// The app's own words that do not show in full. A row's instruments are
  /// names the player gave, cut at their column as drawn.
  List<String> ownClipped(WidgetTester tester) => [
    for (final text in clippedTexts(tester))
      if (!text.contains(' Bass, ')) text,
  ];

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  scene('stopped', (tester) async {
    await SetlistsLibrary().pump(tester);
    await tap(tester, find.text('Azizam'));
  });

  scene('running', (tester) async {
    await SetlistsLibrary(saved: SetlistsLibrary.running)
        .pump(tester, open: 'azizam');
    await tap(tester, find.text('Sapphire'));
  });

  scene('running_es', (tester) async {
    await SetlistsLibrary(saved: SetlistsLibrary.running)
        .pump(tester, open: 'azizam', locale: const Locale('es'));
    await tap(tester, find.text('Sapphire'));
    expect(ownClipped(tester), isEmpty);
  });

  scene('running_large', (tester) async {
    await SetlistsLibrary(saved: SetlistsLibrary.running)
        .pump(tester, open: 'azizam', largeText: true);
    expect(ownClipped(tester), isEmpty);
  });

  scene('dragging', (tester) async {
    await SetlistsLibrary().pump(tester);
    final drag = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('setlist_handle_0'))),
    );
    await tester.pump(const Duration(milliseconds: 100));
    for (var step = 0; step < 6; step++) {
      await drag.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 100));
    }
    addTearDown(drag.up);
  });

  scene('add_songs', (tester) async {
    await SetlistsLibrary().pump(tester);
    await tap(tester, find.byKey(const Key('setlist_add_songs')));
    await tap(tester, find.byKey(const Key('add_songs_row_sunday')));
    await tap(tester, find.byKey(const Key('add_songs_row_covers')));
  });

  scene('more', (tester) async {
    await SetlistsLibrary().pump(tester);
    await tap(tester, find.byKey(const Key('setlist_more')));
  });

  scene('empty', (tester) async {
    await SetlistsLibrary(saved: const SavedSetlists()).pump(tester);
  });
}
