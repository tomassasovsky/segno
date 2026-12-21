@Tags(['screenshots'])
library;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/high_contrast_cubit.dart';
import 'package:segno/looper/view/track_column.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/settings/appearance/view/appearance_page.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';

/// SEG-229: the Appearance page's choices and the Mute chip changing
/// its look, at 60 frames a second for the review videos. Renders only
/// with `--update-goldens`, like the other suites here.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  const tick = Duration(microseconds: 16667);

  void surface(WidgetTester tester, Size size) {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('choosing on the Appearance page, frame by frame', (
    tester,
  ) async {
    final settings = SettingsRepository(store: FakeKeyValueStore());
    final appearance = AppearanceCubit(settings: settings);
    final contrast = HighContrastCubit(settings: settings);
    addTearDown(appearance.close);
    addTearDown(contrast.close);
    surface(tester, const Size(1920, 1080));
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<AppearanceCubit>.value(value: appearance),
          BlocProvider<HighContrastCubit>.value(value: contrast),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.neon,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const AppearancePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    var index = 0;
    Future<void> run(int frames) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(tick);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            'goldens/anim_appearance/'
            'frame_${(index++).toString().padLeft(4, '0')}.png',
          ),
        );
      }
    }

    await run(20);
    await tester.tap(find.byKey(const Key('appearance_track_view_rings')));
    await run(40);
    await tester.tap(find.byKey(const Key('appearance_overdub_red')));
    await run(40);
    await tester.tap(find.byKey(const Key('appearance_motion_reduced')));
    await run(40);
    await tester.tap(find.byKey(const Key('appearance_reset')));
    await run(40);
  }, skip: !rendersScreenshots);

  testWidgets('the Mute chip turning to Unmute and back, frame by frame', (
    tester,
  ) async {
    surface(tester, const Size(960, 540));
    final muted = ValueNotifier<bool>(false);
    addTearDown(muted.dispose);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.neon,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Material(
          color: StagePalette.ground,
          child: Center(
            child: SizedBox(
              width: 456,
              child: ValueListenableBuilder<bool>(
                valueListenable: muted,
                builder: (context, isMuted, _) => TrackColumnHeader(
                  channel: 0,
                  name: 'GUITAR',
                  muted: isMuted,
                  fx: FxChip.active,
                  muteChip: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    var index = 0;
    Future<void> run(int frames) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(tick);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            'goldens/anim_mute/'
            'frame_${(index++).toString().padLeft(4, '0')}.png',
          ),
        );
      }
    }

    await run(20);
    muted.value = true;
    await run(40);
    muted.value = false;
    await run(40);
  }, skip: !rendersScreenshots);
}
