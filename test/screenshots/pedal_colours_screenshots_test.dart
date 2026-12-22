@Tags(['screenshots'])
library;

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_colours/pedal_colours_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';

class _MockControl extends MockCubit<ControlState> implements ControlCubit;

/// SEG-231: Setup › Appearance › Pedal colours, in English and Spanish.
/// Renders only with `--update-goldens`, like the other suites here.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  for (final (locale, sheet) in const [
    ('en', false),
    ('es', false),
    // Appearance › Setup opens as › Sheet: the page at full size in the
    // sheet, its body scrolling.
    ('en', true),
  ]) {
    testWidgets('the Pedal colours page ($locale${sheet ? ', sheet' : ''})', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final control = _MockControl();
      when(() => control.state).thenReturn(const ControlState());
      final tracks = TracksCubit(
        settings: SettingsRepository(store: FakeKeyValueStore()),
      );
      addTearDown(tracks.close);
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<TracksCubit>.value(value: tracks),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.neon,
            locale: Locale(locale),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: sheet
                ? const SetupSheetPage(child: PedalColoursPage())
                : const PedalColoursPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(
          sheet
              ? 'goldens/settings_sheet_pedal_colours.png'
              : 'goldens/pedal_colours_$locale.png',
        ),
      );
    }, skip: !rendersScreenshots);
  }
}
