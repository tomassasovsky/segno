import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_transpose.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_reading.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/looper/view/foot_transpose_view.dart';

import '../../helpers/helpers.dart';
import 'foot_alignment.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

Track _track(
  int channel, {
  int stored = 0,
  int? effective,
  bool refused = false,
}) => Track(
  channel: channel,
  state: TrackState.playing,
  lengthFrames: 48000,
  transpose: (stored: stored, effective: effective ?? stored),
  transposeRefused: refused,
);

void main() {
  late _Control control;
  late _Looper looper;
  late _Tracks tracks;

  setUpAll(() => registerFallbackValue(Object()));

  setUp(() {
    control = _Control();
    looper = _Looper();
    tracks = _Tracks();
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
  });

  Future<void> pump(
    WidgetTester tester,
    LooperState state, {
    Set<int> selected = const {},
    int bank = 0,
  }) async {
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: ControlState(
        mode: InteractionMode.transpose,
        activeBank: bank,
        footTranspose: FootTransposeSelection(channels: selected),
      ),
    );
    whenListen(looper, const Stream<LooperState>.empty(), initialState: state);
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
          child: const Scaffold(body: FootTransposeView()),
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  FootColumn column(WidgetTester tester, int channel) => tester
      .widgetList<FootColumn>(find.byType(FootColumn))
      .singleWhere((column) => column.channel == channel);

  FootReading reading(WidgetTester tester, int channel) => tester
      .widgetList<FootReading>(find.byType(FootReading))
      .singleWhere((reading) => reading.channel == channel);

  String? holdOf(WidgetTester tester, PedalButton button) => tester
      .widget<FootPedalTarget>(
        find.ancestor(
          of: pedal(button),
          matching: find.byType(FootPedalTarget),
        ),
      )
      .pedal
      .hold;

  testWidgets('each recorded column of the bank shows its pitch, and the '
      'selected ones are lit', (tester) async {
    await pump(
      tester,
      LooperState(
        tracks: [
          _track(0, stored: 2),
          _track(1, stored: -3),
          _track(2),
          const Track(channel: 3),
          _track(4, stored: 7),
        ],
      ),
      selected: {0, 1, 4},
    );
    expect(find.byType(FootReading), findsNWidgets(3));
    for (final (channel, figure, lit) in [
      (0, '+2', true),
      (1, '−3', true),
      (2, '0', false),
    ]) {
      expect(reading(tester, channel).value, figure);
      expect(reading(tester, channel).unit, 'st');
      expect(reading(tester, channel).note, isEmpty);
      expect(reading(tester, channel).quiet, isFalse);
      expect(column(tester, channel).selected, lit);
      expect(column(tester, channel).dimmed, !lit);
    }
    expect(find.text('+1 semitone'), findsOneWidget);
    expect(find.text('−1 semitone'), findsOneWidget);
    expect(find.text('B · 1 selected'), findsOneWidget);
    expect(holdOf(tester, PedalButton.clear), 'Reset');
    expect(holdOf(tester, PedalButton.undo), 'Reset');
    expect(holdOf(tester, PedalButton.recPlay), 'Bypass');
  });

  testWidgets('Bank B shows its own tracks of the same selection', (
    tester,
  ) async {
    await pump(
      tester,
      LooperState(tracks: [_track(0, stored: 2), _track(4, stored: 7)]),
      selected: {0, 4},
      bank: 1,
    );
    expect(reading(tester, 4).value, '+7');
    expect(column(tester, 4).selected, isTrue);
    expect(find.text('A · 1 selected'), findsOneWidget);
  });

  testWidgets('with no selection the columns ask for one and the semitone '
      'pedals are away', (tester) async {
    await pump(tester, LooperState(tracks: [_track(0, stored: 2)]));
    expect(reading(tester, 0).note, 'Select');
    expect(column(tester, 0).dimmed, isFalse);
    expect(pedal(PedalButton.undo), findsNothing);
    expect(pedal(PedalButton.clear), findsNothing);
  });

  testWidgets('a track at 12 semitones either way says Limit', (tester) async {
    await pump(
      tester,
      LooperState(
        tracks: [_track(0, stored: 12), _track(1, stored: -12), _track(2)],
      ),
      selected: {0, 1, 2},
    );
    expect(reading(tester, 0).note, 'Limit');
    expect(reading(tester, 1).note, 'Limit');
    expect(reading(tester, 2).note, isEmpty);
  });

  testWidgets('the semitone card a selected track holds back says Limit, and '
      'keeps its Reset', (tester) async {
    await pump(
      tester,
      LooperState(tracks: [_track(0, stored: -3), _track(4, stored: 12)]),
      selected: {0, 4},
    );
    Finder limit(PedalButton button) =>
        find.descendant(of: pedal(button), matching: find.text('Limit'));
    expect(limit(PedalButton.clear), findsOneWidget);
    expect(limit(PedalButton.undo), findsNothing);
    expect(holdOf(tester, PedalButton.clear), 'Reset');
  });

  testWidgets('a pitch that is not heard is grey and says why', (tester) async {
    await pump(
      tester,
      LooperState(
        tracks: [
          _track(0, stored: 2, effective: 0),
          _track(1, stored: 3, effective: 0, refused: true),
        ],
      ),
      selected: {0, 1},
    );
    expect(reading(tester, 0).note, 'Rendering');
    expect(reading(tester, 0).quiet, isTrue);
    expect(reading(tester, 1).note, 'Unavailable');
    expect(reading(tester, 1).quiet, isTrue);
  });

  testWidgets('while bypassed the pitches stay, and the hold turns them back '
      'on', (tester) async {
    await pump(
      tester,
      LooperState(
        transposeBypass: true,
        tracks: [_track(0, stored: 2, effective: 0), _track(1)],
      ),
      selected: {0},
    );
    expect(reading(tester, 1).note, 'Bypassed');
    expect(reading(tester, 0).value, '+2');
    expect(reading(tester, 0).note, 'Bypassed');
    expect(reading(tester, 0).quiet, isTrue);
    expect(holdOf(tester, PedalButton.recPlay), 'Enable');
  });

  testWidgets('Rec/Play says its track, and offers no hold while it starts '
      'or ends a take', (tester) async {
    await pump(
      tester,
      const LooperState(
        tracks: [Track(state: TrackState.overdubbing, lengthFrames: 48000)],
      ),
    );
    expect(
      find.descendant(
        of: pedal(PedalButton.recPlay),
        matching: find.text('TRACK 1'),
      ),
      findsOneWidget,
    );
    expect(holdOf(tester, PedalButton.recPlay), isNull);
  });

  testWidgets('an empty column takes no contact', (tester) async {
    await pump(
      tester,
      LooperState(tracks: [_track(0), const Track(channel: 1)]),
    );
    await tester.tap(pedal(PedalButton.track2));
    verifyNever(() => control.footTransposePressed(PedalButton.track2, any()));
  });

  testWidgets('a column and a semitone pedal are contacts of their '
      'footswitches', (tester) async {
    await pump(tester, LooperState(tracks: [_track(0)]), selected: {0});
    for (final button in [PedalButton.track1, PedalButton.clear]) {
      final gesture = await tester.startGesture(
        tester.getCenter(pedal(button)),
      );
      await tester.pump();
      verify(() => control.footTransposePressed(button, any())).called(1);
      await gesture.up();
      await tester.pump();
      verify(() => control.footTransposeReleased(button, any())).called(1);
    }
  });

  testWidgets("the strip's captions share a line, and so do its words", (
    tester,
  ) async {
    await pump(
      tester,
      LooperState(tracks: [_track(0, stored: 12), _track(4)]),
      selected: {0},
    );
    Finder within(PedalButton button, String text) =>
        find.descendant(of: pedal(button), matching: find.text(text));
    expectLevel(tester, [
      within(PedalButton.recPlay, 'REC/PLAY'),
      within(PedalButton.undo, 'UNDO'),
      within(PedalButton.mode, 'MODE'),
      within(PedalButton.clear, 'CLEAR'),
      within(PedalButton.bank, 'BANK'),
    ]);
    // A name in capitals stands on the same line as the other words. The
    // test font is too wide for '−1 semitone', so Undo is left out.
    expectLevel(tester, [
      within(PedalButton.recPlay, 'TRACK 1'),
      within(PedalButton.mode, 'Exit'),
      within(PedalButton.clear, 'Limit'),
      within(PedalButton.bank, 'Bank B'),
    ]);
  });

  testWidgets("a column's parts share its left and right edges, and the unit "
      "stands on the figure's line", (tester) async {
    await pump(
      tester,
      LooperState(tracks: [_track(0, stored: 12)]),
      selected: {0},
    );
    final column = find.byType(FootColumn).first;
    expectColumnEdges(tester, column: column, value: '+12', note: 'Limit');
    expectLevel(tester, [
      find.descendant(of: column, matching: find.text('+12')),
      find.descendant(of: column, matching: find.text('st')),
    ]);
  });
}
