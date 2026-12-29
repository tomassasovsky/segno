import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fade.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/fade_unit_choice.dart';
import 'package:segno/looper/view/foot_fade_view.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

const _playing = Track(state: TrackState.playing, lengthFrames: 48000);

void main() {
  late _Control control;
  late _Looper looper;
  late _Tracks tracks;
  late FadeSettings settings;
  late LooperRepository repository;
  late Map<PedalButton, Object> contacts;

  setUpAll(() {
    registerFallbackValue(Object());
    registerFallbackValue(PedalButton.track1);
  });

  setUp(() {
    control = _Control();
    looper = _Looper();
    tracks = _Tracks();
    contacts = {};
    for (final button in PedalButton.values) {
      when(() => control.footFadePressed(button, any())).thenAnswer((call) {
        contacts[button] = call.positionalArguments[1] as Object;
      });
    }
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: const LooperState(
        tracks: [
          _playing,
          Track(
            channel: 1,
            state: TrackState.playing,
            lengthFrames: 48000,
            fade: FadeImage(amount: 0, target: 0),
          ),
          Track(
            channel: 2,
            state: TrackState.playing,
            lengthFrames: 48000,
            fade: FadeImage(amount: .5, target: 0, fullTravelSeconds: 4),
          ),
          Track(channel: 3),
          Track(channel: 4, state: TrackState.playing, lengthFrames: 48000),
        ],
      ),
    );
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
  });

  // Storage I/O runs outside the fake clock: awaiting it inside the
  // widget-test zone never completes.
  Future<void> durations(
    WidgetTester tester, {
    bool load = true,
    FadeUnit unit = FadeUnit.seconds,
    bool Function()? blocked,
  }) => tester.runAsync(() async {
    final store = SettingsRepository(store: FakeKeyValueStore());
    await store.saveFadeDurations(
      FadeDurations(
        unit: unit,
        overrides: const {1: 8000},
        passOverrides: const {1: 0.25},
      ),
    );
    repository = LooperRepository(
      engine: FakeAudioEngine(),
      ticker: const Stream.empty(),
    );
    settings = FadeSettings(
      log: silentLog,
      repository: repository,
      settings: store,
      blocked: blocked ?? () => false,
      sessionBlocked: () => false,
    );
    if (load) await settings.load();
  });

  void given(ControlState state) => whenListen(
    control,
    const Stream<ControlState>.empty(),
    initialState: state,
  );

  Future<void> pump(
    WidgetTester tester, {
    bool load = true,
    FadeUnit unit = FadeUnit.seconds,
    AppearanceCubit? appearance,
    bool Function()? blocked,
  }) async {
    await durations(tester, load: load, unit: unit, blocked: blocked);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      appearance: appearance,
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<FadeSettings>.value(value: settings),
          RepositoryProvider<LooperRepository>.value(value: repository),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<FadeDurationsCubit>(
              create: (_) => FadeDurationsCubit(settings: settings),
            ),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<TracksCubit>.value(value: tracks),
          ],
          child: const Scaffold(body: FootFadeView()),
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  Finder selectedTime(String value) => find.descendant(
    of: find.byKey(const Key('foot_fade_selected_time')),
    matching: find.text(value),
  );

  Finder clearHold(String words) => find.descendant(
    of: find.byKey(const Key('foot_hold_clear')),
    matching: find.text(words),
  );
  Finder choice(String unit) => find.descendant(
    of: find.byType(FadeUnitChoice),
    matching: find.text(unit),
  );

  testWidgets('the columns show each fade, its state and its time', (
    tester,
  ) async {
    given(const ControlState(mode: InteractionMode.fade));
    await pump(tester);
    // With the default time picked, the loops that use it show it big.
    expect(selectedTime('4.0 s'), findsNWidgets(2));
    expect(find.text('Default fade time'), findsNWidgets(2));
    expect(find.textContaining('8.0 s', findRichText: true), findsOneWidget);
    expect(find.text('Full level'), findsOneWidget);
    expect(find.text('Faded out'), findsOneWidget);
    expect(find.text('Fading out'), findsOneWidget);
    // Track 2 is faded out: its pedal fades it in. Track 3 is fading out.
    expect(find.text('Fade out'), findsOneWidget);
    expect(find.text('Fade in'), findsNWidgets(2));
    // The three pedals' Holds, and the name of the Loops and Seconds choice.
    expect(find.text('Fade time'), findsNWidgets(4));
    expect(find.text('Bank B'), findsOneWidget);
    expect(find.text('Time −'), findsOneWidget);
    expect(
      find.textContaining('Reset default', findRichText: true),
      findsOneWidget,
    );
    // Holding Clear switches to the other unit, by its name.
    expect(clearHold('Loops'), findsOneWidget);
  });

  testWidgets('each pedal is a press card over its hold card, the action '
      'centred in the whole hold card', (tester) async {
    given(const ControlState(mode: InteractionMode.fade));
    await pump(tester);
    // A pedal of the row: 64, 6, then 46; one with no Hold leaves the space.
    final press = tester.getRect(find.byKey(const Key('foot_cell_undo')));
    final hold = tester.getRect(find.byKey(const Key('foot_hold_undo')));
    expect(press.height, 64);
    expect(hold.height, 46);
    expect(hold.top - press.bottom, 6);
    expect(hold.width, press.width);
    expect(find.byKey(const Key('foot_hold_mode')), findsNothing);
    final words = find.descendant(
      of: find.byKey(const Key('foot_hold_undo')),
      matching: find.textContaining('Reset'),
    );
    // Reset default is too wide to centre: it starts just right of the tag.
    final tag = tester.getRect(
      find
          .ancestor(
            of: find
                .descendant(
                  of: find.byKey(const Key('foot_hold_undo')),
                  matching: find.text('HOLD'),
                )
                .first,
            matching: find.byType(Container),
          )
          .first,
    );
    final reset = tester.getRect(words.first);
    expect(reset.center.dx, greaterThan(hold.center.dx));
    expect(reset.left, closeTo(tag.right + 12, 0.5));
    // A track pedal's: 52 high, the action centred too.
    final track = tester.getRect(find.byKey(const Key('foot_hold_track1')));
    expect(track.height, 52);
    final fadeTime = find.descendant(
      of: find.byKey(const Key('foot_hold_track1')),
      matching: find.text('Fade time'),
    );
    expect(tester.getCenter(fadeTime.first).dx, closeTo(track.center.dx, 0.5));
  });

  group('Setup › Appearance › Foot mode colours (SEG-231)', () {
    BoxDecoration card(WidgetTester tester, String key) =>
        tester.widget<AnimatedContainer>(find.byKey(Key(key))).decoration!
            as BoxDecoration;

    testWidgets('Pedal colours fills the cards in the pedal colour', (
      tester,
    ) async {
      given(const ControlState(mode: InteractionMode.fade));
      await pump(tester);
      final colour = Color(
        0xFF000000 | const PedalColours().of(PedalButton.track1)!.rgb,
      );
      expect(card(tester, 'foot_card_track1').color, colour);
      expect(card(tester, 'foot_card_track1').border, isNull);
    });

    testWidgets('Loop colours makes the cards dark, edged in the pedal '
        'colour', (tester) async {
      final appearance = AppearanceCubit(
        settings: SettingsRepository(store: FakeKeyValueStore()),
      );
      addTearDown(appearance.close);
      await appearance.choose(
        const AppearanceSettings(footModeColours: FootModeColours.loopColours),
      );
      given(const ControlState(mode: InteractionMode.fade));
      await pump(tester, appearance: appearance);
      final colour = Color(
        0xFF000000 | const PedalColours().of(PedalButton.track1)!.rgb,
      );
      for (final key in ['foot_card_track1', 'foot_cell_undo']) {
        final decoration = card(tester, key);
        expect(decoration.color, StagePalette.standard.cellDark, reason: key);
        expect(decoration.border, isNotNull, reason: key);
      }
      expect(
        (card(tester, 'foot_card_track1').border! as Border).top.color,
        colour,
      );
    });
  });

  for (final (overdub, colour) in [
    (OverdubColour.amber, StagePalette.standard.dub),
    (OverdubColour.red, StagePalette.standard.rec),
  ]) {
    testWidgets('Loop colours draws an overdubbing loop in the '
        '${overdub.name} Overdub colour', (tester) async {
      whenListen(
        looper,
        const Stream<LooperState>.empty(),
        initialState: const LooperState(
          tracks: [Track(state: TrackState.overdubbing, lengthFrames: 48000)],
        ),
      );
      final appearance = AppearanceCubit(
        settings: SettingsRepository(store: FakeKeyValueStore()),
      );
      addTearDown(appearance.close);
      await appearance.choose(
        AppearanceSettings(
          footModeColours: FootModeColours.loopColours,
          overdubColour: overdub,
        ),
      );
      given(const ControlState(mode: InteractionMode.fade));
      await pump(tester, appearance: appearance);
      Finder filled(Color c) => find.byWidgetPredicate(
        (widget) => widget is ColoredBox && widget.color == c,
      );
      expect(filled(colour), findsWidgets);
      expect(
        filled(
          overdub == OverdubColour.red
              ? StagePalette.standard.dub
              : StagePalette.standard.rec,
        ),
        findsNothing,
      );
    });
  }

  testWidgets('a selected track time names its source', (tester) async {
    given(
      const ControlState(
        mode: InteractionMode.fade,
        footFade: FootFadeSelection(timeChannel: 1),
      ),
    );
    await pump(tester);
    expect(find.text('TRACK 2 fade time · Custom'), findsOneWidget);
    expect(selectedTime('8.0 s'), findsOneWidget);
    expect(
      find.textContaining('Reset TRACK 2', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets('in Loops the times are passes, and the choice switches both '
      'ways', (tester) async {
    given(const ControlState(mode: InteractionMode.fade));
    await pump(tester, unit: FadeUnit.loops);
    expect(selectedTime('1×'), findsNWidgets(2));
    expect(find.textContaining('0.25×', findRichText: true), findsOneWidget);

    Future<void> choose(String unit) async {
      await tester.runAsync(() async {
        await tester.tap(choice(unit));
        await pumpEventQueue();
      });
      await tester.pumpAndSettle();
    }

    expect(clearHold('Seconds'), findsOneWidget);
    await choose('Seconds');
    expect(clearHold('Loops'), findsOneWidget);
    expect(settings.live.unit, FadeUnit.seconds);
    expect(selectedTime('4.0 s'), findsNWidgets(2));
    expect(find.textContaining('8.0 s', findRichText: true), findsOneWidget);
    await choose('Loops');
    expect(settings.live.unit, FadeUnit.loops);
    expect(selectedTime('1×'), findsNWidgets(2));
    // The choice is the screen's alone: no pedal was pressed.
    verifyNever(() => control.footFadePressed(any(), any()));
  });

  testWidgets('the choice does nothing while takes are locked', (tester) async {
    given(const ControlState(mode: InteractionMode.fade));
    await pump(tester, unit: FadeUnit.loops, blocked: () => true);
    await tester.runAsync(() async {
      await tester.tap(choice('Seconds'));
      await pumpEventQueue();
    });
    await tester.pumpAndSettle();
    expect(settings.live.unit, FadeUnit.loops);
    expect(selectedTime('1×'), findsNWidgets(2));
  });

  testWidgets('an inherited track time reads Uses default', (tester) async {
    given(
      const ControlState(
        mode: InteractionMode.fade,
        footFade: FootFadeSelection(timeChannel: 0),
      ),
    );
    await pump(tester);
    expect(find.text('TRACK 1 fade time · Uses default'), findsOneWidget);
  });

  testWidgets('columns follow the shared bank', (tester) async {
    given(const ControlState(mode: InteractionMode.fade, activeBank: 1));
    await pump(tester);
    expect(find.text('Bank A'), findsOneWidget);
    expect(find.text('TRACK 5'), findsOneWidget);
  });

  testWidgets('a contact is admitted, then completed by its own token', (
    tester,
  ) async {
    given(const ControlState(mode: InteractionMode.fade));
    await pump(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(pedal(PedalButton.track1)),
    );
    await tester.pump();
    verify(() => control.footFadePressed(PedalButton.track1, any())).called(1);
    await gesture.up();
    await tester.pump();
    verify(
      () => control.footFadeReleased(
        PedalButton.track1,
        contacts[PedalButton.track1]!,
      ),
    ).called(1);
  });

  testWidgets('an empty track pedal admits no contact', (tester) async {
    given(const ControlState(mode: InteractionMode.fade));
    await pump(tester);
    await tester.tap(pedal(PedalButton.track4));
    await tester.pump();
    verifyNever(() => control.footFadePressed(PedalButton.track4, any()));
  });

  testWidgets('settings needing recovery show no duration', (tester) async {
    given(const ControlState(mode: InteractionMode.fade));
    await pump(tester, load: false);
    expect(selectedTime('—'), findsNWidgets(3));
    expect(find.text('Loops'), findsNothing);
  });
}
