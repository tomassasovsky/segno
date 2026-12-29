import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_tuner.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno/tuner/cubit/tuner_cubit.dart';
import 'package:segno/tuner/pitch.dart';
import 'package:segno/tuner/view/foot_tuner_view.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tuner extends MockCubit<TunerState> implements TunerCubit;

class _Inputs extends MockCubit<InputsState> implements InputsCubit;

/// The Tuner foot mode on the stage (`STAGE / Tuner foot mode`).
void main() {
  late _Control control;
  late _Looper looper;
  late _Tuner tuner;
  late _Inputs inputs;
  late Map<PedalButton, Object> contacts;

  setUpAll(() => registerFallbackValue(Object()));

  setUp(() {
    control = _Control();
    looper = _Looper();
    tuner = _Tuner();
    inputs = _Inputs();
    contacts = {};
    for (final button in PedalButton.values) {
      when(() => control.footTunerPressed(button, any())).thenAnswer((call) {
        contacts[button] = call.positionalArguments[1] as Object;
      });
    }
    whenListen(
      inputs,
      const Stream<InputsState>.empty(),
      initialState: const InputsState(
        names: {0: 'Acoustic guitar', 1: 'Lead vocal microphone'},
      ),
    );
  });

  void given({
    int channels = 4,
    FootTunerSelection selection = const FootTunerSelection(),
    TunerPreferences preferences = const TunerPreferences(),
    TunerState reading = const TunerState(),
  }) {
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: LooperState(status: EngineStatus(inputChannels: channels)),
    );
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: ControlState(
        mode: InteractionMode.tuner,
        footTuner: selection,
        tunerPreferences: preferences,
      ),
    );
    whenListen(tuner, const Stream<TunerState>.empty(), initialState: reading);
  }

  Future<void> pump(WidgetTester tester, {Locale? locale}) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final face = RepositoryProvider<LooperRepository>.value(
      value: liveLooperRepository(),
      child: MultiBlocProvider(
        providers: [
          BlocProvider<ControlCubit>.value(value: control),
          BlocProvider<LooperBloc>.value(value: looper),
          BlocProvider<TunerCubit>.value(value: tuner),
          BlocProvider<InputsCubit>.value(value: inputs),
        ],
        child: const Scaffold(body: FootTunerView()),
      ),
    );
    if (locale == null) return await tester.pumpApp(face);
    final appearance = AppearanceCubit(
      settings: SettingsRepository(store: FakeKeyValueStore()),
    );
    addTearDown(appearance.close);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        theme: AppTheme.neon,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BlocProvider<AppearanceCubit>.value(
          value: appearance,
          child: face,
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  Finder within(PedalButton button, String text) => find.descendant(
    of: pedal(button),
    matching: find.textContaining(text, findRichText: true),
  );

  Finder reading(String text) => find.descendant(
    of: find.byKey(const Key('foot_tuner_reading')),
    matching: find.text(text),
  );

  testWidgets('tunes an input: the inputs, the reference and a flat reading', (
    tester,
  ) async {
    given(reading: TunerState(hz: 81, pitch: pitchFromHz(81)));
    await pump(tester);
    expect(
      find.textContaining('A4 reference', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('440 Hz', findRichText: true), findsWidgets);
    expect(
      find.textContaining(
        'Tuning Acoustic guitar · In 1 · input muted',
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(within(PedalButton.track1, 'INPUT 1'), findsOneWidget);
    expect(within(PedalButton.track1, 'In 1 · tuning now'), findsOneWidget);
    expect(within(PedalButton.track1, 'Tuning'), findsWidgets);
    expect(
      within(PedalButton.track2, 'Tune Lead vocal microphone'),
      findsOneWidget,
    );
    expect(within(PedalButton.stop, 'Unmute Acoustic guitar'), findsOneWidget);
    expect(within(PedalButton.undo, 'A4 − 1 Hz'), findsOneWidget);
    expect(within(PedalButton.clear, 'A4 + 1 Hz'), findsOneWidget);
    expect(within(PedalButton.mode, 'Exit'), findsOneWidget);
    expect(reading('E'), findsOneWidget);
    expect(reading('2'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('foot_tuner_reading')),
        matching: find.textContaining(RegExp(r'^Flat · \d+ cents$')),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('foot_tuner_needle')), findsOneWidget);
    // One page: Bank and Record / Play have no cell.
    expect(pedal(PedalButton.bank), findsNothing);
    expect(pedal(PedalButton.recPlay), findsNothing);
  });

  testWidgets('in tune', (tester) async {
    given(reading: TunerState(hz: 82.4069, pitch: pitchFromHz(82.4069)));
    await pump(tester);
    expect(reading('In tune'), findsOneWidget);
  });

  testWidgets('no signal', (tester) async {
    given();
    await pump(tester);
    expect(reading('—'), findsOneWidget);
    expect(reading('Play one note'), findsOneWidget);
    expect(find.byKey(const Key('foot_tuner_needle')), findsNothing);
  });

  testWidgets('live monitoring: Stop mutes, the first line says audible', (
    tester,
  ) async {
    given(selection: const FootTunerSelection(muted: false));
    await pump(tester);
    expect(within(PedalButton.stop, 'Mute Acoustic guitar'), findsOneWidget);
    expect(
      find.textContaining('input audible', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets('18 inputs: the last page has two empty slots', (tester) async {
    given(
      channels: 18,
      selection: const FootTunerSelection(page: 4),
      preferences: const TunerPreferences(input: 16),
    );
    await pump(tester);
    expect(within(PedalButton.bank, 'Next inputs'), findsOneWidget);
    expect(find.text('INPUT 17'), findsOneWidget);
    expect(find.text('INPUT 19'), findsOneWidget);
    expect(find.text('No input in this slot'), findsNWidgets(2));
    expect(pedal(PedalButton.track3), findsNothing);
  });

  testWidgets('a stale reading dims the note', (tester) async {
    given(reading: TunerState(hz: 81, pitch: pitchFromHz(81), isStale: true));
    await pump(tester);
    final note = tester.widget<AppText>(
      find.byKey(const Key('foot_tuner_note')),
    );
    expect(note.style?.color, StagePalette.standard.dim);
  });

  testWidgets('a reading for another input is not drawn', (tester) async {
    given(reading: TunerState(input: 1, hz: 81, pitch: pitchFromHz(81)));
    await pump(tester);
    expect(reading('Play one note'), findsOneWidget);
  });

  testWidgets('no tunable input says so', (tester) async {
    given(channels: 0);
    await pump(tester);
    expect(reading('No input to tune'), findsOneWidget);
    expect(pedal(PedalButton.stop), findsNothing);
  });

  testWidgets('a contact is admitted, then completed by its own token; '
      'Clear offers a semantic hold; Mode leaves', (tester) async {
    given();
    await pump(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(pedal(PedalButton.track2)),
    );
    await tester.pump();
    verify(() => control.footTunerPressed(PedalButton.track2, any())).called(1);
    await gesture.up();
    await tester.pump();
    verify(
      () => control.footTunerReleased(
        PedalButton.track2,
        contacts[PedalButton.track2]!,
      ),
    ).called(1);
    final clear = tester.widget<Semantics>(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics && widget.properties.label == 'A4 + 1 Hz',
      ),
    );
    clear.properties.onLongPress!();
    verify(() => control.activateFootTunerPedal(PedalButton.clear, hold: true))
        .called(1);
    await tester.tap(pedal(PedalButton.mode));
    verify(() => control.footTunerPressed(PedalButton.mode, any())).called(1);
  });

  testWidgets('every refusal has its own notice, in English and Spanish', (
    tester,
  ) async {
    for (final locale in const [Locale('en'), Locale('es')]) {
      final l10n = lookupAppLocalizations(locale);
      final texts = {
        for (final refusal in FootTunerRefusal.values)
          footTunerRefusalText(l10n, refusal),
      };
      expect(texts, hasLength(FootTunerRefusal.values.length));
    }
  });

  testWidgets('Spanish strings fit', (tester) async {
    given(reading: TunerState(hz: 81, pitch: pitchFromHz(81)));
    await pump(tester, locale: const Locale('es'));
    expect(within(PedalButton.stop, 'Activar Acoustic guitar'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
