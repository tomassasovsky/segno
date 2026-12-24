import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_setup/pedal_hardware_face.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/foot_speed_view.dart';
import 'package:segno/notices/notices.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

const _recorded = [
  Track(state: TrackState.playing, lengthFrames: 48000),
  Track(channel: 1),
];

void main() {
  late _Control control;
  late _Looper looper;
  late _Tracks tracks;
  late NoticesCubit notices;
  late StageEditCubit edits;

  setUpAll(() => registerFallbackValue(Object()));

  setUp(() {
    control = _Control();
    looper = _Looper();
    tracks = _Tracks();
    notices = NoticesCubit();
    addTearDown(notices.close);
    edits = StageEditCubit();
    addTearDown(edits.close);
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: const ControlState(mode: InteractionMode.speed),
    );
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
  });

  Future<void> pump(WidgetTester tester, LooperState state) async {
    whenListen(looper, const Stream<LooperState>.empty(), initialState: state);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      MultiBlocProvider(
        providers: [
          BlocProvider<ControlCubit>.value(value: control),
          BlocProvider<LooperBloc>.value(value: looper),
          BlocProvider<StageEditCubit>.value(value: edits),
          BlocProvider<TracksCubit>.value(value: tracks),
        ],
        child: const Scaffold(body: FootSpeedView()),
      ),
      notices: notices,
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_speed_pedal_${button.name}'));

  Semantics pedalSemantics(WidgetTester tester, PedalButton button) => find
      .ancestor(of: pedal(button), matching: find.byType(Semantics))
      .evaluate()
      .map((element) => element.widget as Semantics)
      .firstWhere((semantics) => semantics.properties.button ?? false);

  String textOf(WidgetTester tester, String key) => tester
      .widget<Text>(
        find.descendant(of: find.byKey(Key(key)), matching: find.byType(Text)),
      )
      .data!;

  testWidgets('leaves out the effects-off message while the edit panel is '
      'open on the chain it is about (SEG-153)', (tester) async {
    await pump(
      tester,
      const LooperState(
        tracks: _recorded,
        fxHoldNotice: [FxAddress(stage: FxStage.track)],
      ),
    );
    notices.raise(Notice(id: AppNoticeId.fxHeld, title: (_) => 'Effects off'));
    await tester.pump();
    expect(find.text('Effects off'), findsOneWidget);
    edits.open(const FxDestination.recordedTrack(0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Effects off'), findsNothing);
    edits.dismiss();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Effects off'), findsOneWidget);
  });

  for (final (factor, label, pitch, duration, lit) in [
    (SpeedFactor.normal, '1×', '0 st', '1×', PedalButton.undo),
    (SpeedFactor.half, '½×', '−12 st', '2×', PedalButton.track1),
    (SpeedFactor.eightfold, '8×', '+36 st', '1/8', PedalButton.track4),
  ]) {
    testWidgets('$label reads its pitch and duration and lights its pedal '
        '(pen 15/01-03)', (tester) async {
      await pump(tester, LooperState(tracks: _recorded, speed: factor));
      expect(find.byType(PedalHardwareFace), findsNWidgets(10));
      expect(find.text('All recorded tracks'), findsOneWidget);
      expect(textOf(tester, 'foot_speed_factor'), label);
      expect(textOf(tester, 'foot_speed_pitch'), pitch);
      expect(textOf(tester, 'foot_speed_duration'), duration);
      for (final button in [
        PedalButton.undo,
        PedalButton.track1,
        PedalButton.track2,
        PedalButton.track3,
        PedalButton.track4,
      ]) {
        expect(
          pedalSemantics(tester, button).properties.selected,
          button == lit,
          reason: '$button',
        );
      }
    });
  }

  testWidgets('the pedals carry the five factors', (tester) async {
    await pump(tester, const LooperState(tracks: _recorded));
    for (final caption in [
      'Normal speed',
      'Half speed',
      'Double speed',
      '4 times speed',
      '8 times speed',
    ]) {
      expect(find.text(caption), findsOneWidget, reason: caption);
    }
  });

  testWidgets('an empty loop reads No recorded audio and the factor pedals '
      'take no contact (pen 15/04)', (tester) async {
    await pump(tester, const LooperState(tracks: [Track(), Track(channel: 1)]));
    expect(find.byKey(const Key('foot_speed_empty')), findsOneWidget);
    expect(find.byKey(const Key('foot_speed_factor')), findsNothing);
    for (final button in [
      PedalButton.undo,
      PedalButton.track1,
      PedalButton.track4,
      PedalButton.clear,
      PedalButton.bank,
    ]) {
      expect(pedalSemantics(tester, button).properties.enabled, isFalse);
      await tester.tap(pedal(button), warnIfMissed: false);
      await tester.pump();
      verifyNever(() => control.footSpeedPressed(button, any()));
    }
    expect(pedalSemantics(tester, PedalButton.mode).properties.enabled, isTrue);
  });

  testWidgets('a factor pedal admits its contact', (tester) async {
    await pump(tester, const LooperState(tracks: _recorded));
    final gesture = await tester.startGesture(
      tester.getCenter(pedal(PedalButton.track2)),
    );
    await tester.pump();
    verify(() => control.footSpeedPressed(PedalButton.track2, any())).called(1);
    await gesture.up();
    await tester.pump();
  });
}
