@Tags(['screenshots'])
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/sound/board/board_ends.dart';
import 'package:segno/looper/view/sound/sound_page.dart';

import '../helpers/helpers.dart';
import '../helpers/sound_harness.dart';

/// Sound: every kind of board, then what opens over one (SEG-248).
void main() {
  var catalogue = FxCatalogue.empty;

  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
    await loadFxStompArt();
    catalogue = await FxCatalogueRepository(
      source: AssetBundleFxCatalogueSource(rootBundle),
    ).catalogue();
  });

  const es = Locale('es');

  void scene(
    String name, {
    SoundPage page = const SoundPage(),
    LooperState Function()? rig,
    Locale? locale,
    bool largeText = false,
    bool named = true,
    Future<void> Function(WidgetTester tester)? then,
  }) => testWidgets(name, (tester) async {
    await SoundHarness().pump(
      tester,
      rig: (rig ?? soundBoardRig)(),
      page: page,
      locale: locale,
      largeText: largeText,
      named: named,
      catalogue: catalogue,
    );
    if (then != null) {
      await then(tester);
      await tester.pumpAndSettle();
    }
    // The pictures decode off the test's clock.
    await tester.runAsync(() async {
      for (final image in tester.widgetList<Image>(find.byType(Image))) {
        await precacheImage(
          image.image,
          tester.element(find.byType(SoundPage)),
        );
      }
    });
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/$name.png'),
    );
  }, skip: !rendersScreenshots);

  Future<void> tapOn(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  for (final (suffix, locale, large) in [
    ('', null, false),
    ('_es', es, false),
    ('_es_large', es, true),
  ]) {
    void page(
      String name, {
      FxDestination on = const FxDestination.recordedTrack(0),
      LooperState Function() rig = soundPedalRig,
      Future<void> Function(WidgetTester tester)? then,
    }) => scene(
      '$name$suffix',
      page: SoundPage(initial: on),
      rig: rig,
      locale: locale,
      largeText: large,
      then: then,
    );

    page('sound_track');
    page('sound_track_many', on: const FxDestination.recordedTrack(1));
    page('sound_track_pair', on: const FxDestination.recordedTrack(2));
    page('sound_track_box', on: const FxDestination.recordedTrack(3));
    page(
      'sound_track_box_shared',
      on: const FxDestination.recordedTrack(3),
      then: (tester) =>
          tester.tap(find.byKey(const ValueKey(('board_case', true)))),
    );
    void crowded(
      String name, {
      int track = 0,
      int first = 9,
      Future<void> Function(WidgetTester tester)? then,
    }) => scene(
      '$name$suffix',
      page: SoundPage(initial: FxDestination.recordedTrack(track)),
      rig: () => soundCrowdedRig(first: first),
      locale: locale,
      largeText: large,
      then: then,
    );

    crowded('sound_deck');
    crowded('sound_deck_20', first: 20);
    crowded('sound_deck_64', first: 64);
    crowded('sound_deck_two_inputs', track: 1);
    crowded('sound_deck_long_input', track: 2);
    crowded(
      'sound_deck_short_input',
      track: 2,
      then: (tester) => tapOn(tester, 'board_input_1'),
    );
    crowded(
      'sound_deck_shared',
      track: 3,
      then: (tester) =>
          tester.tap(find.byKey(const ValueKey(('board_case', true)))),
    );
    page('sound_track_empty', on: const FxDestination.recordedTrack(4));
    page('sound_input', on: const FxDestination.liveInput(0));
    page('sound_output', on: const FxDestination.output(0));
    page('sound_all', on: const FxDestination.allTracks());
    page('sound_levels', then: (tester) => tapOn(tester, 'board_levels'));
    page(
      'sound_closeup',
      then: (tester) => tester.tapAt(
        tester.getRect(soundPedalArt('t0-0 1 Overdrive')).topCenter +
            const Offset(0, 60),
      ),
    );
    page(
      'sound_shelf',
      then: (tester) =>
          tester.tap(find.byKey(const ValueKey(('board_add', 0)))),
    );
    page('sound_ready', then: (tester) => tapOn(tester, 'board_sound'));
    page(
      'sound_outputs',
      on: const FxDestination.liveInput(0),
      then: (tester) => tapOn(tester, 'board_outputs'),
    );
    page(
      'sound_missing_input',
      on: const FxDestination.recordedTrack(4),
      rig: () => soundPedalRig(inputChannels: 1),
      then: (tester) => tester.tap(find.byType(BoardSource)),
    );
    page(
      'sound_missing_recorded',
      on: const FxDestination.recordedTrack(2),
      rig: () => soundPedalRig(inputChannels: 1),
    );
    page(
      'sound_missing_output',
      on: const FxDestination.recordedTrack(1),
      rig: () => soundBoardRig(outputChannels: 2),
      then: (tester) => tapOn(tester, 'board_outputs'),
    );
  }
}
