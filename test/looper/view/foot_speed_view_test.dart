import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_speed.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/foot_reading.dart';
import 'package:segno/looper/view/foot_speed_view.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import 'foot_alignment.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

const _recorded = [
  Track(state: TrackState.playing, lengthFrames: 48000),
  Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
  Track(channel: 2),
];

const _factorPedals = <PedalButton>[
  PedalButton.undo,
  PedalButton.track1,
  PedalButton.track2,
  PedalButton.track3,
  PedalButton.track4,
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
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
  });

  Future<void> pump(
    WidgetTester tester,
    LooperState state, {
    int bank = 0,
    Widget child = const FootSpeedView(),
    AppearanceCubit? appearance,
  }) async {
    whenListen(looper, const Stream<LooperState>.empty(), initialState: state);
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: ControlState(
        mode: InteractionMode.speed,
        activeBank: bank,
        cursor: bank * ControlState.tracksPerBank,
      ),
    );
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
            BlocProvider<StageEditCubit>.value(value: edits),
            BlocProvider<TracksCubit>.value(value: tracks),
          ],
          child: Scaffold(body: child),
        ),
      ),
      appearance: appearance,
      notices: notices,
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  Finder readings(String text) =>
      find.descendant(of: find.byType(FootReading), matching: find.text(text));

  bool isOn(WidgetTester tester, PedalButton button) => tester
      .widget<FootSwitchedCard>(
        find.descendant(
          of: pedal(button),
          matching: find.byType(FootSwitchedCard),
        ),
      )
      .switched
      .on;

  testWidgets('leaves out the effects-off message while the edit panel is '
      'open on the chain it is about (SEG-153)', (tester) async {
    await pump(
      tester,
      const LooperState(
        tracks: _recorded,
        fxHoldNotice: [FxAddress(stage: FxStage.track)],
      ),
      child: const StageNoticeMessage(),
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

  for (final (factor, label, pitch, lit) in [
    (SpeedFactor.normal, '1×', '0 st', PedalButton.undo),
    (SpeedFactor.half, '½×', '−12 st', PedalButton.track1),
    (SpeedFactor.twice, '2×', '+12 st', PedalButton.track2),
    (SpeedFactor.fourfold, '4×', '+24 st', PedalButton.track3),
    (SpeedFactor.eightfold, '8×', '+36 st', PedalButton.track4),
  ]) {
    testWidgets('$label: each recorded column says it and its pitch, and only '
        'its pedal is on', (tester) async {
      await pump(tester, LooperState(tracks: _recorded, speed: factor));
      expect(find.byType(FootReading), findsNWidgets(2));
      expect(readings(label), findsNWidgets(2));
      expect(readings(pitch), findsNWidgets(2));
      for (final button in _factorPedals) {
        expect(isOn(tester, button), button == lit, reason: '$button');
      }
    });
  }

  testWidgets('a screen reader hears each factor in words, and which is on', (
    tester,
  ) async {
    await pump(tester, const LooperState(tracks: _recorded));
    for (final (label, on) in [
      ('Normal speed', true),
      ('Half speed', false),
      ('Double speed', false),
      ('4 times speed', false),
      ('8 times speed', false),
    ]) {
      expect(
        find.bySemanticsLabel(RegExp('^$label${on ? ', On' : ''}\n')),
        findsOneWidget,
        reason: label,
      );
    }
  });

  testWidgets('a loop in the other bank keeps the factors available', (
    tester,
  ) async {
    await pump(
      tester,
      const LooperState(tracks: _recorded, speed: SpeedFactor.twice),
      bank: 1,
    );
    expect(find.byType(FootReading), findsNothing);
    expect(isOn(tester, PedalButton.track2), isTrue);
  });

  testWidgets('with nothing recorded no factor is offered and only Exit '
      'takes a contact', (tester) async {
    await pump(tester, const LooperState(tracks: [Track(), Track(channel: 1)]));
    expect(find.byType(FootReading), findsNothing);
    expect(find.byType(FootSwitchedCard), findsNothing);
    await tester.tap(pedal(PedalButton.track1));
    await tester.pump();
    verifyNever(() => control.footSpeedPressed(PedalButton.track1, any()));
    await tester.tap(pedal(PedalButton.mode));
    await tester.pump();
    verify(() => control.footSpeedPressed(PedalButton.mode, any())).called(1);
  });

  testWidgets('a factor pedal is a contact of its footswitch', (tester) async {
    await pump(tester, const LooperState(tracks: _recorded));
    for (final button in [PedalButton.track2, PedalButton.undo]) {
      final gesture = await tester.startGesture(
        tester.getCenter(pedal(button)),
      );
      await tester.pump();
      verify(() => control.footSpeedPressed(button, any())).called(1);
      await gesture.up();
      await tester.pump();
      verify(() => control.footSpeedReleased(button, any())).called(1);
    }
  });

  /// The fill of the card named [name], and the colour of that name.
  (Color?, Color?) cardOf(WidgetTester tester, String name) {
    final card = find.widgetWithText(FootSwitchedCard, name);
    final box = tester.widget<DecoratedBox>(
      find.descendant(of: card, matching: find.byType(DecoratedBox)).first,
    );
    final text = tester.widget<Text>(
      find.descendant(of: card, matching: find.text(name)),
    );
    return ((box.decoration as BoxDecoration).color, text.style?.color);
  }

  Future<AppearanceCubit> loopColours() async {
    final appearance = AppearanceCubit(
      settings: SettingsRepository(store: FakeKeyValueStore()),
    );
    addTearDown(appearance.close);
    await appearance.choose(
      const AppearanceSettings(footModeColours: FootModeColours.loopColours),
    );
    return appearance;
  }

  for (final (speed, lit) in [
    (SpeedFactor.normal, PedalButton.undo),
    (SpeedFactor.twice, PedalButton.track2),
  ]) {
    testWidgets('Loop colours fills only the ${speedFactorLabel(speed)} card '
        'while it is the speed', (tester) async {
      await pump(
        tester,
        LooperState(tracks: _recorded, speed: speed),
        appearance: await loopColours(),
      );
      for (final (button, factor) in [
        (PedalButton.undo, SpeedFactor.normal),
        (PedalButton.track1, SpeedFactor.half),
        (PedalButton.track2, SpeedFactor.twice),
        (PedalButton.track3, SpeedFactor.fourfold),
        (PedalButton.track4, SpeedFactor.eightfold),
      ]) {
        final (fill, ink) = cardOf(tester, speedFactorLabel(factor));
        if (button == lit) {
          final colour = const PedalColours().of(button)!.rgb;
          expect(fill, Color(0xFF000000 | colour), reason: '$button');
          expect(ink, StagePalette.standard.onCard, reason: '$button');
        } else {
          expect(fill, StagePalette.standard.cellDark, reason: '$button');
        }
      }
    });
  }

  testWidgets('Loop colours keeps a card that says On, and a held one, dark', (
    tester,
  ) async {
    await pump(
      tester,
      const LooperState(tracks: _recorded),
      appearance: await loopColours(),
      child: const Column(
        children: [
          FootSwitchedCard(
            (name: 'Echo', state: 'On', on: true, held: false),
            colour: Colors.teal,
            height: 74,
          ),
          FootSwitchedCard(
            (name: 'Redo', state: '', on: true, held: true),
            colour: Colors.teal,
            height: 74,
          ),
        ],
      ),
    );
    // Neither is centred: the names start where they did.
    final hold = tester.getTopRight(find.text('HOLD')).dx;
    expect(tester.getTopLeft(find.text('Redo')).dx, closeTo(hold + 12, 1));
    for (final name in ['Echo', 'Redo']) {
      final (fill, ink) = cardOf(tester, name);
      expect(fill, StagePalette.standard.cellDark, reason: name);
      expect(ink, StagePalette.standard.ink, reason: name);
    }
  });

  testWidgets('a factor is centred on its button, on and off', (tester) async {
    for (final speed in SpeedFactor.values) {
      await pump(tester, LooperState(tracks: _recorded, speed: speed));
      await tester.pumpAndSettle();
      for (final (button, factor) in [
        (PedalButton.undo, SpeedFactor.normal),
        (PedalButton.track1, SpeedFactor.half),
        (PedalButton.track2, SpeedFactor.twice),
      ]) {
        final card = find.descendant(
          of: pedal(button),
          matching: find.byType(FootSwitchedCard),
        );
        final text = find.descendant(
          of: card,
          matching: find.text(speedFactorLabel(factor)),
        );
        final ink = inkOf(tester, text);
        final reason = '$button at $speed';
        final centre = tester.getCenter(card).dx;
        expect(
          ink.center.dx,
          moreOrLessEquals(centre, epsilon: 1),
          reason: reason,
        );
        expect(
          find.descendant(of: card, matching: find.text('On')),
          findsNothing,
          reason: reason,
        );
      }
    }
  });

  testWidgets("the strip's captions share a line, and so do its words", (
    tester,
  ) async {
    for (final speed in [SpeedFactor.normal, SpeedFactor.twice]) {
      await pump(tester, LooperState(tracks: _recorded, speed: speed));
      await tester.pumpAndSettle();
      expectLevel(tester, [
        find.descendant(
          of: pedal(PedalButton.undo),
          matching: find.text('UNDO'),
        ),
        find.descendant(
          of: pedal(PedalButton.mode),
          matching: find.text('MODE'),
        ),
      ]);
      expectLevel(tester, [
        find.descendant(of: pedal(PedalButton.undo), matching: find.text('1×')),
        find.descendant(
          of: pedal(PedalButton.mode),
          matching: find.text('Exit'),
        ),
      ]);
    }
  });

  testWidgets("a column's parts share its left and right edges", (
    tester,
  ) async {
    await pump(
      tester,
      const LooperState(tracks: _recorded, speed: SpeedFactor.twice),
    );
    expectColumnEdges(
      tester,
      column: find.byType(FootColumn).first,
      value: '2×',
      note: '+12 st',
      card: true,
    );
  });

  testWidgets("a strip button's caption stays level over words set smaller "
      'to fit', (tester) async {
    await pump(
      tester,
      const LooperState(),
      child: Row(
        children: [
          for (final (button, press) in [
            (PedalButton.recPlay, 'A track name far wider than its button'),
            (PedalButton.mode, 'Exit'),
          ])
            SizedBox(
              width: 280,
              child: FootStripCell(
                pedal: FootPedal(button: button, press: press),
                mode: InteractionMode.speed,
              ),
            ),
        ],
      ),
    );
    expectLevel(tester, [find.text('REC/PLAY'), find.text('MODE')]);
  });
}
