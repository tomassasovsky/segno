@Tags(['screenshots'])
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/edit_panel/edit_mix_tabs.dart';
import 'package:segno/looper/view/sound/sound_page.dart';

import '../helpers/helpers.dart';
import '../helpers/sound_harness.dart';

/// Sound against the SoundMap, SoundMapInput, SoundMapTrack and
/// SoundMapOutput boards, then what the boards do not draw.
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

  const input = FxDestination.liveInput(0);
  const output = FxDestination.output(0);
  const mix = StageEditTab.mix;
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

  for (final (suffix, locale, large) in [
    ('', null, false),
    ('_es', es, false),
    ('_es_large', es, true),
  ]) {
    scene('sound$suffix', locale: locale, largeText: large);
    scene(
      'sound_input$suffix',
      page: const SoundPage(initial: input, tab: mix),
      locale: locale,
      largeText: large,
    );
    scene(
      'sound_track$suffix',
      page: const SoundPage(tab: mix),
      locale: locale,
      largeText: large,
    );
    scene(
      'sound_output$suffix',
      page: const SoundPage(initial: output, tab: mix),
      locale: locale,
      largeText: large,
    );
  }

  scene('sound_backing', page: const SoundPage(player: SoundPlayer.backing));
  scene('sound_all', page: const SoundPage(initial: FxDestination.allTracks()));
  scene('sound_chain_off', rig: () => soundBoardRig(chainOn: false));
  scene(
    'sound_many',
    rig: () =>
        soundBoardRig(inputChannels: 18, outputChannels: 20, instruments: 2),
    page: const SoundPage(initial: output, tab: mix),
  );
  scene(
    'sound_instrument',
    rig: () => soundBoardRig(inputChannels: 8, instruments: 2),
    page: const SoundPage(
      initial: FxDestination.liveInput(kInstrumentSourceBase + 1),
      tab: mix,
    ),
    locale: es,
    named: false,
  );
  scene(
    'sound_options',
    then: (tester) => tester.tap(find.byKey(const ValueKey('fx_block_d1'))),
  );
  scene(
    'sound_options_before',
    rig: () => soundBoardRig(
      more: [
        soundFx('e1', TrackEffectType.echo),
        soundFx('o1', TrackEffectType.octaver),
      ],
    ),
    then: (tester) async {
      await tester.tap(find.byKey(const ValueKey('fx_block_e1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('fx_block_e1')));
    },
  );
  for (final shelf in ['fx_add_singles', 'fx_add_family']) {
    scene(
      'sound_$shelf',
      then: (tester) async {
        await tester.tap(find.byKey(const Key('fx_chain_add')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            shelf == 'fx_add_family'
                ? const ValueKey(('fx_add_family', 'guitar'))
                : Key(shelf),
          ),
        );
      },
    );
  }
}
