import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_colours/pedal_page_parts.dart';
import 'package:segno/control/view/pedal_lights/pedal_lights_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

import '../../../helpers/text_fit.dart';

class _MockControl extends MockCubit<ControlState> implements ControlCubit;

void main() {
  late _MockControl control;

  setUpAll(() async {
    registerFallbackValue((PedalLedMap lights) => lights);
    await loadBundledFonts();
  });

  setUp(() {
    control = _MockControl();
    when(() => control.state).thenReturn(const ControlState());
  });

  Future<void> pump(WidgetTester tester, {Locale? locale}) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      BlocProvider<ControlCubit>.value(
        value: control,
        child: MaterialApp(
          theme: AppTheme.neon,
          locale: locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const PedalLightsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The lights the page's change makes of the ones it was shown.
  PedalLedMap saved() {
    final change =
        verify(() => control.changePedalLights(captureAny())).captured.single
            as PedalLedMap Function(PedalLedMap);
    return change(control.state.pedalSetup.leds);
  }

  testWidgets("a picked colour becomes the chosen light's", (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_lights_overdub')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pedal_lights_swatch_8')));
    expect(
      saved(),
      const PedalLedMap().withColour(
        PedalLight.overdub,
        PedalLedMap.palette[8],
      ),
    );
  });

  testWidgets('the panel names the chosen light and checks its colour', (
    tester,
  ) async {
    await pump(tester);
    for (final (light, index) in const [
      (PedalLight.recording, 1),
      (PedalLight.overdub, 3),
      (PedalLight.playing, 6),
      (PedalLight.selected, 0),
      (PedalLight.pressed, 0),
    ]) {
      await tester.tap(find.byKey(Key('pedal_lights_${light.name}')));
      await tester.pumpAndSettle();
      for (var i = 0; i < PedalLedMap.palette.length; i++) {
        expect(
          tester
              .widget<PedalSwatch>(find.byKey(Key('pedal_lights_swatch_$i')))
              .chosen,
          i == index,
          reason: '${light.name} $i',
        );
      }
    }
  });

  testWidgets('Back to default gives the light its own colour again', (
    tester,
  ) async {
    when(() => control.state).thenReturn(
      ControlState(
        pedalSetup: PedalSetup(
          leds: const PedalLedMap().withColour(PedalLight.recording, ledGreen),
        ),
      ),
    );
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_lights_default')));
    expect(saved(), const PedalLedMap());
  });

  testWidgets('a setup that failed to read takes no change', (tester) async {
    when(() => control.state)
        .thenReturn(const ControlState(pedalSetupUnavailable: true));
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_lights_swatch_8')));
    verifyNever(() => control.changePedalLights(any()));
  });

  testWidgets('every text shows in full, in each language', (tester) async {
    for (final locale in AppLocalizations.supportedLocales) {
      await pump(tester, locale: locale);
      for (final light in PedalLight.values) {
        await tester.tap(find.byKey(Key('pedal_lights_${light.name}')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(clippedTexts(tester), isEmpty, reason: '$locale $light');
      }
    }
  });
}
