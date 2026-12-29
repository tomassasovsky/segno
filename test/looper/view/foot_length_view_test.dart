import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_length.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_length_view.dart';
import 'package:segno/looper/view/foot_stage.dart';

import '../../helpers/helpers.dart';
import '../../helpers/text_fit.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

/// Two bars over 48000 frames: 24000 frames a bar.
const _rig = LooperState(
  transport: TransportState(
    deviceRunning: true,
    masterLengthFrames: 48000,
    loopBars: 2,
  ),
  status: EngineStatus(sampleRate: 48000),
  tracks: [
    Track(state: TrackState.playing, lengthFrames: 48000),
    Track(
      channel: 1,
      state: TrackState.playing,
      lengthFrames: 96000,
      multiple: 2,
    ),
    Track(
      channel: 2,
      state: TrackState.playing,
      lengthFrames: 24000,
      syncDivisor: 2,
    ),
    Track(channel: 3),
    Track(channel: 4, state: TrackState.stopped, lengthFrames: 36000),
    Track(channel: 5, state: TrackState.stopped, lengthFrames: 37000),
  ],
);

void main() {
  late _Control control;
  late _Looper looper;
  late _Tracks tracks;
  late Map<PedalButton, Object> contacts;

  setUpAll(() => registerFallbackValue(Object()));

  setUp(() {
    control = _Control();
    looper = _Looper();
    tracks = _Tracks();
    contacts = {};
    for (final button in PedalButton.values) {
      when(() => control.footLengthPressed(button, any())).thenAnswer((call) {
        contacts[button] = call.positionalArguments[1] as Object;
      });
    }
    whenListen(looper, const Stream<LooperState>.empty(), initialState: _rig);
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
  });

  void given(ControlState state) => whenListen(
    control,
    const Stream<ControlState>.empty(),
    initialState: state,
  );

  Future<void> pump(
    WidgetTester tester, {
    Locale? locale,
    bool largeText = false,
  }) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      RepositoryProvider<LooperRepository>.value(
        value: liveLooperRepository(),
        child: MultiBlocProvider(
          providers: [
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<TracksCubit>.value(value: tracks),
          ],
          child: const Scaffold(body: FootLengthView()),
        ),
      ),
      locale: locale,
      largeText: largeText,
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  Finder rich(String text) => find.textContaining(text, findRichText: true);

  testWidgets('Multiply: the selected loop shows what Clear doubles to', (
    tester,
  ) async {
    given(const ControlState(mode: InteractionMode.multiply));
    await pump(tester);
    expect(find.text('2 bars'), findsOneWidget);
    expect(find.text('TRACK 1 · repeats to 4 bars'), findsOneWidget);
    for (var bar = 1; bar <= 4; bar++) {
      expect(find.text('Bar $bar'), findsOneWidget);
    }
    expect(find.text('Double TRACK 1'), findsOneWidget);
    expect(find.text('Selected'), findsNothing, reason: 'no cards');
    // Undo works as in Tracks: its slot stays empty.
    expect(pedal(PedalButton.undo), findsNothing);
    expect(find.text('Exit'), findsOneWidget);
  });

  testWidgets('Divide: Undo and Clear keep a half, in bars', (tester) async {
    given(const ControlState(mode: InteractionMode.divide));
    await pump(tester);
    expect(find.text('Keep bar 1'), findsOneWidget);
    expect(find.text('Keep bar 2'), findsOneWidget);
    expect(rich('Undo'), findsWidgets);
    final undo = tester
        .widget<FootStrip>(find.byType(FootStrip))
        .pedals[PedalButton.undo]!;
    expect((undo.press, undo.hold), ('Keep bar 1', 'Undo'));
    // Only its first take: a hold still undoes it, which empties the track.
    expect((undo.pressAvailable, undo.holdAvailable), (true, true));
    expect(find.text('First half'), findsOneWidget);
    expect(find.text('bar 1'), findsOneWidget);
    expect(find.text('Last half'), findsOneWidget);
    expect(find.text('bar 2'), findsOneWidget);
  });

  for (final mode in [InteractionMode.multiply, InteractionMode.divide]) {
    for (final bars in [2, 128]) {
      testWidgets('${mode.name}: the tiles of $bars bars say their words whole '
          'in Spanish with large text', (tester) async {
        await tester.runAsync(loadBundledFonts);
        given(ControlState(mode: mode));
        when(() => looper.state).thenReturn(
          LooperState(
            transport: TransportState(
              deviceRunning: true,
              masterLengthFrames: 48000,
              loopBars: bars,
            ),
            status: _rig.status,
            tracks: _rig.tracks,
          ),
        );
        await pump(tester, locale: const Locale('es'), largeText: true);
        final selected = find.byKey(const ValueKey(0));
        expect(
          find.descendant(of: selected, matching: find.byType(FootFigure)),
          findsOneWidget,
        );
        expect(clippedTexts(tester, within: selected), isEmpty);
      });
    }
  }

  testWidgets("Divide: a screen reader's long-press on Undo undoes", (
    tester,
  ) async {
    given(const ControlState(mode: InteractionMode.divide));
    await pump(tester);
    // The Undo pedal's accessible long-press, as a screen reader sends it.
    final semantics = tester
        .widgetList<Semantics>(
          find.ancestor(
            of: pedal(PedalButton.undo),
            matching: find.byType(Semantics),
          ),
        )
        .firstWhere((widget) => widget.properties.onLongPress != null);
    semantics.properties.onLongPress!();
    await tester.pump();
    verify(() => control.holdFootLengthPedal(PedalButton.undo)).called(1);
    verifyNever(() => control.activateFootLengthPedal(PedalButton.undo));
  });

  testWidgets('while the track records, the edits read as unavailable, Undo '
      'does not, and every pedal still takes a touch', (tester) async {
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: LooperState(
        transport: _rig.transport,
        status: _rig.status,
        tracks: const [
          Track(state: TrackState.overdubbing, lengthFrames: 48000),
        ],
      ),
    );
    for (final mode in [InteractionMode.divide, InteractionMode.multiply]) {
      given(ControlState(mode: mode));
      await pump(tester);
      final pedals = tester.widget<FootStrip>(find.byType(FootStrip)).pedals;
      final clear = pedals[PedalButton.clear];
      expect((clear?.pressAvailable, clear?.enabled), (false, true));
      if (mode == InteractionMode.divide) {
        final undo = pedals[PedalButton.undo];
        expect(
          (undo?.pressAvailable, undo?.holdAvailable, undo?.enabled),
          (false, true, true),
        );
      }
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('Divide: a one-bar loop halves in beats', (tester) async {
    given(const ControlState(mode: InteractionMode.divide, cursor: 2));
    await pump(tester);
    expect(find.text('Keep beats 1–2'), findsOneWidget);
    expect(find.text('Keep beats 3–4'), findsOneWidget);
  });

  testWidgets('an empty loop selected leaves Clear without a contact', (
    tester,
  ) async {
    given(const ControlState(mode: InteractionMode.multiply, cursor: 3));
    await pump(tester);
    await tester.tap(pedal(PedalButton.clear));
    verifyNever(() => control.footLengthPressed(PedalButton.clear, any()));
  });

  testWidgets('a column press selects through its own contact', (tester) async {
    given(const ControlState(mode: InteractionMode.multiply));
    await pump(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(pedal(PedalButton.track2)),
    );
    verify(() => control.footLengthPressed(PedalButton.track2, any()))
        .called(1);
    await gesture.up();
    verify(
      () => control.footLengthReleased(
        PedalButton.track2,
        contacts[PedalButton.track2]!,
      ),
    ).called(1);
  });

  testWidgets('a loop of 7 beats has a short last segment', (tester) async {
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: const LooperState(
        transport: TransportState(
          deviceRunning: true,
          masterLengthFrames: 84000,
          loopBeats: 7,
        ),
        status: EngineStatus(sampleRate: 48000),
        tracks: [Track(state: TrackState.playing, lengthFrames: 84000)],
      ),
    );
    given(const ControlState(mode: InteractionMode.divide));
    await pump(tester);
    final segments = tester.widgetList<Expanded>(
      find.descendant(
        of: find.byType(FootLoopBar).first,
        matching: find.byType(Expanded),
      ),
    );
    expect([for (final segment in segments) segment.flex], [4, 3]);
  });

  testWidgets('every refusal has its own notice text', (tester) async {
    late AppLocalizations l10n;
    await tester.pumpApp(
      Builder(
        builder: (context) {
          l10n = context.l10n;
          return const SizedBox();
        },
      ),
    );
    final texts = {
      for (final refusal in FootLengthRefusal.values)
        footLengthRefusalText(l10n, refusal),
    };
    expect(texts, hasLength(FootLengthRefusal.values.length));
    expect(
      footLengthRefusalText(l10n, FootLengthRefusal.incompatible),
      'That length does not fit the other loops or the current tempo.',
    );
  });
}
