import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_peel.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_peel_view.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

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
      when(() => control.footPeelPressed(button, any())).thenAnswer((call) {
        contacts[button] = call.positionalArguments[1] as Object;
      });
    }
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: const LooperState(
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 48000, peelDepth: 2),
          Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          // Overdubbing over one layer: busy, but still recorded.
          Track(
            channel: 2,
            state: TrackState.overdubbing,
            lengthFrames: 48000,
            peelDepth: 1,
          ),
          Track(channel: 3),
          Track(
            channel: 4,
            state: TrackState.stopped,
            lengthFrames: 48000,
            peelDepth: 1,
          ),
        ],
      ),
    );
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

  Future<void> pump(WidgetTester tester) async {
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
          child: const Scaffold(body: FootPeelView()),
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  testWidgets('each column lists its layers, newest first', (tester) async {
    given(const ControlState(mode: InteractionMode.peel));
    await pump(tester);
    expect(find.text('Layer 3'), findsOneWidget);
    expect(find.text('Peels next'), findsOneWidget);
    expect(find.text('Original'), findsNWidgets(3));
    expect(find.text('Undo brings it back.'), findsOneWidget);
    expect(find.text('Original only: nothing to peel.'), findsOneWidget);
    expect(
      find.text('Overdubbing now. Peel works once the overdub ends.'),
      findsOneWidget,
    );
    expect(find.text('Exit'), findsNothing);
  });

  testWidgets('a track whose last overdub was peeled says Undo brings it '
      'back', (tester) async {
    given(
      const ControlState(
        mode: InteractionMode.peel,
        footPeeled: [(channel: 1, seq: 0)],
      ),
    );
    await pump(tester);
    expect(find.text('Undo brings it back.'), findsNWidgets(2));
    expect(find.text('Original only: nothing to peel.'), findsNothing);
  });

  testWidgets('only a peelable track admits a contact', (tester) async {
    given(const ControlState(mode: InteractionMode.peel));
    await pump(tester);
    for (final button in [
      PedalButton.track2,
      PedalButton.track3,
      PedalButton.track4,
    ]) {
      await tester.tap(pedal(button));
      verifyNever(() => control.footPeelPressed(button, any()));
    }
    final gesture = await tester.startGesture(
      tester.getCenter(pedal(PedalButton.track1)),
    );
    verify(() => control.footPeelPressed(PedalButton.track1, any())).called(1);
    await gesture.up();
    verify(
      () => control.footPeelReleased(
        PedalButton.track1,
        contacts[PedalButton.track1]!,
      ),
    ).called(1);
  });

  testWidgets('columns follow the shared bank', (tester) async {
    given(const ControlState(mode: InteractionMode.peel, activeBank: 1));
    await pump(tester);
    expect(find.text('TRACK 5'), findsOneWidget);
    expect(find.text('Layer 2'), findsOneWidget);
  });

  testWidgets('every refusal has its own notice, in English and Spanish', (
    tester,
  ) async {
    late AppLocalizations en;
    late AppLocalizations es;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) {
            en = lookupAppLocalizations(const Locale('en'));
            es = lookupAppLocalizations(const Locale('es'));
            return const SizedBox();
          },
        ),
      ),
    );
    for (final l10n in [en, es]) {
      final texts = {
        for (final refusal in FootPeelRefusal.values)
          footPeelRefusalText(l10n, refusal),
      };
      expect(texts, hasLength(FootPeelRefusal.values.length));
    }
    for (final refusal in [FootPeelRefusal.busy, FootPeelRefusal.failed]) {
      expect(
        footPeelRefusalText(es, refusal),
        contains('Inténtalo de nuevo'),
        reason: 'the retry wording every Spanish notice uses',
      );
    }
  });
}
