@Tags(['screenshots'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/model/fx_destination.dart';

import '../helpers/helpers.dart';
import '../settings/view/sounds_rig.dart';

/// Setup › My sounds against its boards (MySoundsPage, MySoundsPut,
/// MySoundsAdded, MySoundsSave), and the states they do not draw.
void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadFxStompArt();
  });

  Future<void> tap(WidgetTester tester, Key key) async {
    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
  }

  Future<void> shoot(String name) => expectLater(
    find.byType(MaterialApp),
    matchesGoldenFile('goldens/$name.png'),
  );

  const card = Key('sounds_card_p0');
  const boom = ValueKey(FxDestination.recordedTrack(1));
  const save = Key('sounds_save_new');

  for (final (suffix, locale, large) in [
    ('', const Locale('en'), false),
    ('_es', const Locale('es'), false),
    ('_es_large', const Locale('es'), true),
  ]) {
    testWidgets('My sounds$suffix', (tester) async {
      final rig = SoundsRig();
      if (suffix.isNotEmpty) {
        rig.chains[const FxAddress(stage: FxStage.track, index: 2)] = [
          for (var i = 0; i < kTrackEffectMax; i++)
            soundsFx('c$i', TrackEffectType.filter),
        ];
        rig.tooHeavy.add(const FxAddress(stage: FxStage.input, index: 1));
      }
      await rig.pump(
        tester,
        sounds: boardSounds,
        locale: locale,
        largeText: large,
      );
      await shoot('sounds_page$suffix');
      await tap(tester, card);
      await shoot('sounds_put$suffix');
      await tap(tester, const Key('sound_sheet_delete'));
      await shoot('sounds_delete$suffix');
      await tap(tester, const Key('console_confirm_cancel'));
      await tap(tester, boom);
      await shoot('sounds_added$suffix');
      if (suffix.isNotEmpty) {
        await tap(tester, const ValueKey(FxDestination.liveInput(0)));
        await shoot('sounds_added_input$suffix');
        await tap(tester, const ValueKey(FxDestination.recordedTrack(6)));
        await shoot('sounds_added_empty_track$suffix');
      }
      await tap(tester, const Key('sound_sheet_cancel'));
      await tap(tester, save);
      await shoot('sounds_save$suffix');
    }, skip: !rendersScreenshots);
  }

  testWidgets('My sounds with none, and with more than twelve', (tester) async {
    await SoundsRig().pump(tester, sounds: const []);
    await shoot('sounds_empty');
    await tester.pumpWidget(const SizedBox());
    await SoundsRig().pump(
      tester,
      sounds: [
        (
          'A long name that a player might really give a sound',
          [
            TrackEffectType.drive,
            TrackEffectType.tremolo,
            TrackEffectType.octaver,
            TrackEffectType.delay,
            TrackEffectType.reverb,
            TrackEffectType.filter,
          ],
        ),
        ...boardSounds,
        ...boardSounds.take(4),
      ],
    );
    await shoot('sounds_many');
    await tap(tester, card);
    await shoot('sounds_put_long');
  }, skip: !rendersScreenshots);

  // The sheet's foot changing between its two states, as 240 fps frames for
  // the review video.
  testWidgets('the foot of the sheet changes', (tester) async {
    await SoundsRig().pump(tester, sounds: boardSounds);
    await tap(tester, card);
    await tester.tap(find.byKey(boom));
    for (var i = 0; i < 72; i++) {
      await shoot('motion/sounds_foot/frame_${i.toString().padLeft(4, '0')}');
      await tester.pump(const Duration(microseconds: 4167));
    }
    await tester.pumpAndSettle();
  }, skip: !rendersScreenshots);
}
