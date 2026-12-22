@Tags(['screenshots'])
library;

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_lights/pedal_lights_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/theme/theme.dart';

import '../helpers/helpers.dart';

class _MockControl extends MockCubit<ControlState> implements ControlCubit;

/// SEG-244: Setup › Pedals › Pedal lights, in English and Spanish.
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
    testWidgets('the Pedal lights page ($locale${sheet ? ', sheet' : ''})', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final control = _MockControl();
      when(() => control.state).thenReturn(const ControlState());
      await tester.pumpWidget(
        BlocProvider<ControlCubit>.value(
          value: control,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.neon,
            locale: Locale(locale),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: sheet
                ? const SetupSheetPage(child: PedalLightsPage())
                : const PedalLightsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The board shows Overdub picked; in the sheet it starts below the
      // fold.
      if (!sheet) {
        await tester.tap(find.byKey(const Key('pedal_lights_overdub')));
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(
          sheet
              ? 'goldens/settings_sheet_pedal_lights.png'
              : 'goldens/pedal_lights_$locale.png',
        ),
      );
    }, skip: !rendersScreenshots);
  }
}
