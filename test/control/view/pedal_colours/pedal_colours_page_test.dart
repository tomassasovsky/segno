import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_colours/pedal_colours_page.dart';
import 'package:segno/control/view/pedal_colours/pedal_page_parts.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../../helpers/helpers.dart';
import '../../../helpers/text_fit.dart';

class _MockControl extends MockCubit<ControlState> implements ControlCubit;

void main() {
  late _MockControl control;
  late TracksCubit tracks;

  setUpAll(() async {
    registerFallbackValue((PedalColours c) => c);
    await loadBundledFonts();
  });

  setUp(() {
    control = _MockControl();
    when(() => control.state).thenReturn(const ControlState());
    tracks = TracksCubit(
      settings: SettingsRepository(store: FakeKeyValueStore()),
    );
  });

  tearDown(() => tracks.close());

  Future<void> pump(WidgetTester tester, {Locale? locale}) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<ControlCubit>.value(value: control),
          BlocProvider<TracksCubit>.value(value: tracks),
        ],
        child: MaterialApp(
          theme: AppTheme.neon,
          locale: locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const PedalColoursPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The colours the page's change makes of the ones it was shown.
  PedalSetup saved() {
    final change =
        verify(() => control.changePedalColours(captureAny())).captured.single
            as PedalColours Function(PedalColours);
    final setup = control.state.pedalSetup;
    return setup.copyWith(colours: change(setup.colours));
  }

  testWidgets("a picked colour becomes the pedal's and the set Custom", (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_colours_pedal_track2')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('pedal_colours_selected_track2')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('pedal_colours_swatch_3')));
    final colours = saved().colours;
    expect(colours.set, PedalColourSet.custom);
    expect(colours.of(PedalButton.track2), PedalColours.palette[3]);
  });

  testWidgets('a colour another pedal uses names that pedal', (tester) async {
    await pump(tester);
    final l10n = AppLocalizations.of(
      tester.element(find.byType(PedalColoursPage)),
    );
    expect(find.text(l10n.controlTrackSwitchName(4)), findsOneWidget);
  });

  testWidgets('a set puts every pedal back to it', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_colours_set_allWhite')));
    expect(saved().colours.set, PedalColourSet.allWhite);
  });

  testWidgets('Back to default gives the pedal its own colour again', (
    tester,
  ) async {
    final custom = const PedalColours().withColour(
      PedalButton.track1,
      PedalColours.palette.first,
    );
    when(() => control.state)
        .thenReturn(ControlState(pedalSetup: PedalSetup(colours: custom)));
    await pump(tester);
    await tester.tap(find.byKey(const Key('pedal_colours_default')));
    expect(
      saved().colours.of(PedalButton.track1),
      const PedalColours().of(PedalButton.track1),
    );
  });

  testWidgets("the chosen set's tick is level with its words", (tester) async {
    await pump(tester);
    final set = find.byKey(const Key('pedal_colours_set_onePerPedal'));
    final tick = find.descendant(
      of: set,
      matching: find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is PedalPageCheck,
      ),
    );
    final words = find.descendant(of: set, matching: find.byType(RichText));
    expect(
      tester.getRect(tick).center.dy,
      moreOrLessEquals(tester.getRect(words).center.dy, epsilon: 1),
    );
  });

  testWidgets('every text shows in full, in each language', (tester) async {
    for (final locale in AppLocalizations.supportedLocales) {
      await pump(tester, locale: locale);
      expect(tester.takeException(), isNull);
      expect(clippedTexts(tester), isEmpty, reason: locale.languageCode);
    }
  });
}
