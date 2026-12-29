@Tags(['screenshots'])
library;

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/high_contrast_cubit.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/settings/appearance/view/appearance_page.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';

class _MockControl extends MockCubit<ControlState> implements ControlCubit;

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
    final control = _MockControl();
    when(() => control.state).thenReturn(const ControlState());
    surface(tester, const Size(1920, 1080));
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<AppearanceCubit>.value(value: appearance),
          BlocProvider<HighContrastCubit>.value(value: contrast),
          BlocProvider<ControlCubit>.value(value: control),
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
}
