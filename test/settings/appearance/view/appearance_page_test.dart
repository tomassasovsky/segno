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
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../../helpers/helpers.dart';
import '../../../helpers/text_fit.dart';

class _MockControl extends MockCubit<ControlState> implements ControlCubit;

void main() {
  late _MockControl control;
  late SettingsRepository settings;
  late AppearanceCubit appearance;
  late HighContrastCubit contrast;

  setUpAll(() async {
    registerFallbackValue((PedalColours c) => c);
    await loadBundledFonts();
  });

  setUp(() {
    control = _MockControl();
    when(() => control.state).thenReturn(const ControlState());
    settings = SettingsRepository(store: FakeKeyValueStore());
    appearance = AppearanceCubit(settings: settings);
    contrast = HighContrastCubit(settings: settings);
  });

  tearDown(() async {
    await appearance.close();
    await contrast.close();
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<AppearanceCubit>.value(value: appearance),
          BlocProvider<HighContrastCubit>.value(value: contrast),
          BlocProvider<ControlCubit>.value(value: control),
        ],
        child: MaterialApp(
          theme: AppTheme.neon,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const AppearancePage(),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Finder check(String option) => find.descendant(
    of: find.byKey(Key(option)),
    matching: find.byWidgetPredicate(
      (widget) => widget is AnimatedOpacity && widget.opacity == 1,
    ),
  );

  testWidgets('the knob reaches and marks everything', (tester) async {
    await pump(tester);
    expectKnobReachesEveryTap(tester);
  });

  testWidgets('draws the eight settings with the defaults chosen', (
    tester,
  ) async {
    await pump(tester);
    for (final section in const [
      'appearance_track_view',
      'appearance_overdub',
      'appearance_text_size',
      'appearance_contrast',
      'appearance_mixer_mode',
      'appearance_motion',
      'appearance_pedal_colours',
      'appearance_foot_mode_colours',
    ]) {
      expect(find.byKey(Key(section)), findsOneWidget, reason: section);
    }
    for (final chosen in const [
      'appearance_track_view_meters',
      'appearance_overdub_amber',
      'appearance_text_normal',
      'appearance_contrast_standard',
      'appearance_mixer_levelAndPan',
      'appearance_motion_full',
      'appearance_pedal_colours_onePerPedal',
      'appearance_foot_pedalColours',
    ]) {
      expect(check(chosen), findsOneWidget, reason: chosen);
    }
    // Mixer mode and Motion share the second row in halves, and Pedal colours
    // spans two of the columns the first row draws.
    Rect rect(String key) => tester.getRect(find.byKey(Key(key)));
    expect(
      rect('appearance_mixer_mode').width,
      rect('appearance_motion').width,
    );
    expect(
      rect('appearance_pedal_colours').right,
      moreOrLessEquals(rect('appearance_text_size').right, epsilon: 0.01),
    );
    expect(
      rect('appearance_foot_mode_colours').left,
      moreOrLessEquals(rect('appearance_contrast').left, epsilon: 0.01),
    );
    // Setup opens as is hidden while the sheet is off (owner, 2026-12-21).
    expect(find.byKey(const Key('appearance_setup_opens')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('with the sheet on, Setup opens as offers it, full page '
      'chosen', (tester) async {
    setupSheetEnabled = true;
    addTearDown(() => setupSheetEnabled = false);
    await pump(tester);
    expect(find.byKey(const Key('appearance_setup_opens')), findsOneWidget);
    expect(check('appearance_setup_fullScreen'), findsOneWidget);
    // It is the third of the second row.
    expect(
      tester.getRect(find.byKey(const Key('appearance_setup_opens'))).top,
      tester.getRect(find.byKey(const Key('appearance_motion'))).top,
    );
    await tester.tap(find.byKey(const Key('appearance_setup_sheet')));
    await tester.pumpAndSettle();
    expect(appearance.state.setupOpensAs, SetupOpensAs.sheet);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tapped option becomes the choice and is saved', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('appearance_track_view_rings')));
    await tester.tap(find.byKey(const Key('appearance_overdub_red')));
    await tester.tap(find.byKey(const Key('appearance_motion_reduced')));
    await tester.pumpAndSettle();

    expect(appearance.state.trackView, TrackView.rings);
    expect(appearance.state.overdubColour, OverdubColour.red);
    expect(appearance.state.motion, StageMotion.reduced);
    expect(check('appearance_track_view_rings'), findsOneWidget);
    expect(check('appearance_track_view_meters'), findsNothing);
    expect((await settings.loadAppearance()).trackView, TrackView.rings);
  });

  testWidgets("All white sets the pedal setup's colours (SEG-231)", (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(
      find.byKey(const Key('appearance_pedal_colours_allWhite')),
    );
    await tester.pumpAndSettle();
    final change =
        verify(() => control.changePedalColours(captureAny())).captured.single
            as PedalColours Function(PedalColours);
    expect(change(const PedalColours()).set, PedalColourSet.allWhite);
  });

  testWidgets('Contrast drives the high-contrast theme', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('appearance_contrast_high')));
    await tester.pumpAndSettle();
    expect(contrast.state, isTrue);
    expect(check('appearance_contrast_high'), findsOneWidget);
  });

  testWidgets('Reset to defaults puts every choice back, contrast too', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('appearance_track_view_waves')));
    await tester.tap(find.byKey(const Key('appearance_contrast_high')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('appearance_reset')));
    await tester.pumpAndSettle();
    expect(appearance.state, const AppearanceSettings());
    expect(contrast.state, isFalse);
  });

  testWidgets('back returns to Setup', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('appearance_back')));
    await tester.pumpAndSettle();
    expect(find.byType(AppearancePage), findsNothing);
  });

  testWidgets('every text shows in full, in each language', (tester) async {
    for (final locale in AppLocalizations.supportedLocales) {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<AppearanceCubit>.value(value: appearance),
            BlocProvider<HighContrastCubit>.value(value: contrast),
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<ControlCubit>.value(value: control),
          ],
          child: MaterialApp(
            theme: AppTheme.neon,
            locale: locale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const AppearancePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(clippedTexts(tester), isEmpty, reason: locale.languageCode);
    }
  });
}
