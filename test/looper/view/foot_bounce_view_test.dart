import 'dart:ui' show SemanticsAction;

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_bounce.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_bounce_view.dart';
import 'package:segno/looper/view/foot_stage.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

void main() {
  late _Control control;

  setUpAll(() => registerFallbackValue(Object()));

  setUp(() => control = _Control());

  Future<void> pump(
    WidgetTester tester,
    FootBounceSelection selection, {
    int transpose = 0,
    int bank = 0,
    bool everyTrack = false,
    Size size = const Size(1920, 1080),
  }) async {
    final looper = _Looper();
    final tracks = _Tracks();
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: ControlState(
        mode: InteractionMode.bounce,
        footBounce: selection,
        activeBank: bank,
      ),
    );
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: LooperState(
        transport: const TransportState(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
        ),
        tracks: [
          Track(
            state: TrackState.playing,
            lengthFrames: 96000,
            transpose: (stored: transpose, effective: transpose),
          ),
          if (everyTrack)
            for (final channel in [1, 2, 3])
              Track(
                channel: channel,
                state: TrackState.playing,
                lengthFrames: 96000,
              )
          else
            const Track(channel: 1),
        ],
      ),
    );
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      RepositoryProvider(
        create: (_) => LooperRepository(
          engine: FakeAudioEngine(),
          ticker: const Stream.empty(),
        ),
        child: MultiBlocProvider(
          providers: [
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<TracksCubit>.value(value: tracks),
          ],
          child: const Scaffold(body: FootBounceView()),
        ),
      ),
    );
  }

  const plan = SelectedRenderPlan(
    frames: 96000,
    seconds: 2,
    commonCycle: true,
    beats: 4,
    bars: 1,
    pluginTracks: {0},
  );
  const chosen = SelectedRender(sources: {0});
  const made = BounceRecord(
    render: chosen,
    destination: 1,
    keepSources: true,
    plan: plan,
  );

  const ready = FootBounceSelection(
    render: chosen,
    verdict: EngineResult.ok,
    plan: plan,
  );
  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));
  Finder inPedal(PedalButton button, String text) =>
      find.descendant(of: pedal(button), matching: find.text(text));

  testWidgets('the length buttons set whole bars or the common cycle', (
    tester,
  ) async {
    await pump(tester, ready);
    expect(find.text('1 bar'), findsOneWidget);
    await tester.tap(find.byKey(const Key('foot_bounce_longer')));
    await tester.tap(find.byKey(const Key('foot_bounce_shorter')));
    await tester.tap(find.byKey(const Key('foot_bounce_common')));
    verifyInOrder([
      () => control.setFootBounceLength(2),
      () => control.setFootBounceLength(null),
    ]);
    verifyNever(() => control.setFootBounceLength(0));
  });

  testWidgets('a recorded track is a source or can be added', (tester) async {
    await pump(tester, const FootBounceSelection());
    expect(inPedal(PedalButton.track1, 'Add'), findsOneWidget);
    expect(inPedal(PedalButton.track2, 'Add'), findsNothing);
    // Nothing to go on with yet.
    expect(pedal(PedalButton.recPlay), findsNothing);
    expect(find.text('Choose tracks to bounce'), findsOneWidget);

    await pump(tester, ready);
    expect(inPedal(PedalButton.track1, 'Source'), findsOneWidget);
    expect(inPedal(PedalButton.recPlay, 'Next'), findsOneWidget);
    expect(find.text('1 source'), findsOneWidget);
  });

  testWidgets('the length keeps its place from step to step', (tester) async {
    Rect length() =>
        tester.getRect(find.byKey(const Key('foot_bounce_length')));
    await pump(tester, ready);
    final before = length();
    await pump(tester, ready.copyWith(step: FootBounceStep.destination));
    expect(length(), before);
    expect(
      find.byKey(const Key('foot_bounce_longer')).hitTestable(),
      findsNothing,
    );
  });

  Rect at(WidgetTester tester, String key) =>
      tester.getRect(find.byKey(Key(key)));

  testWidgets('the line keeps the edges of the columns', (tester) async {
    await pump(tester, ready, everyTrack: true);
    Rect card(int slot) => at(tester, 'foot_card_track${slot + 1}');
    expect(at(tester, 'foot_bounce_sources').left, card(0).left);
    expect(at(tester, 'foot_bounce_note').left, card(1).left);
    expect(at(tester, 'foot_bounce_common').left, card(2).left);
    expect(at(tester, 'foot_bounce_longer').right, card(2).right);
    expect(at(tester, 'foot_bounce_length').left, card(3).left);
  });

  testWidgets('the source mark is above its loop, on the column edge', (
    tester,
  ) async {
    await pump(
      tester,
      ready.copyWith(step: FootBounceStep.destination, keepSources: false),
    );
    final mark = at(tester, 'foot_bounce_source');
    final meters = find.byType(FootMeter);
    expect(mark.left, at(tester, 'foot_card_track1').left);
    expect(mark.bottom, lessThan(tester.getRect(meters.first).top));
    // The loops line up whether marked or not.
    for (var slot = 1; slot < 4; slot++) {
      expect(
        tester.getRect(meters.at(slot)).top,
        tester.getRect(meters.first).top,
      );
    }
  });

  testWidgets('the result takes the place of the card', (tester) async {
    await pump(
      tester,
      ready.copyWith(step: FootBounceStep.destination, destination: 1),
    );
    final card = at(tester, 'foot_card_track2');
    final words = tester.getRect(
      find.descendant(
        of: pedal(PedalButton.track2),
        matching: find.text('Put it here'),
      ),
    );
    final loop = tester.getRect(find.byType(FootMeter).at(1));
    await pump(
      tester,
      const FootBounceSelection(
        step: FootBounceStep.done,
        route: made,
        undo: (bounce: made, ready: true),
      ),
    );
    expect(at(tester, 'foot_bounce_result'), card);
    final result = tester.getRect(find.text('Bounced'));
    expect(result.topLeft, words.topLeft);
    expect(result.height, words.height);
    expect(tester.getRect(find.byType(FootMeter).at(1)), loop);
  });

  testWidgets('Undo has two lines, level with its neighbours', (tester) async {
    await pump(
      tester,
      const FootBounceSelection(
        step: FootBounceStep.done,
        route: made,
        undo: (bounce: made, ready: true),
      ),
    );
    final caption = inPedal(PedalButton.undo, 'UNDO');
    expect(caption, findsOneWidget);
    expect(
      tester.getRect(caption).top,
      tester.getRect(inPedal(PedalButton.mode, 'MODE')).top,
    );
    expect(
      tester.getRect(inPedal(PedalButton.undo, 'Undo')).top,
      tester.getRect(inPedal(PedalButton.mode, 'Exit')).top,
    );
  });

  testWidgets('one warning at a time, the most important', (tester) async {
    await pump(tester, ready, transpose: 3);
    expect(find.textContaining('Plug-ins not included'), findsOneWidget);
    expect(find.textContaining('Transpose not included'), findsNothing);
  });

  testWidgets('warns before it replaces audio', (tester) async {
    await pump(
      tester,
      ready.copyWith(step: FootBounceStep.destination, destination: 0),
    );
    expect(inPedal(PedalButton.track1, 'Replaces audio'), findsOneWidget);
    expect(inPedal(PedalButton.track2, 'Put it here'), findsOneWidget);
    expect(inPedal(PedalButton.recPlay, 'Replace TRACK 1'), findsOneWidget);
    expect(find.text('Source'), findsOneWidget);
  });

  testWidgets('marks the sources that are cleared after', (tester) async {
    await pump(
      tester,
      ready.copyWith(step: FootBounceStep.destination, keepSources: false),
    );
    expect(find.text('Source · clears after'), findsOneWidget);

    // Not one that takes the result.
    await pump(
      tester,
      ready.copyWith(
        step: FootBounceStep.destination,
        destination: 0,
        keepSources: false,
      ),
    );
    expect(find.text('Source'), findsOneWidget);
    expect(find.text('Source · clears after'), findsNothing);
  });

  testWidgets('the line fits a small window', (tester) async {
    await pump(tester, ready, transpose: 3, size: const Size(1024, 768));
    // The shared column header is wider than this in the test font.
    tester.takeException();
    Rect rect(String key) => tester.getRect(find.byKey(Key(key)));
    Rect column(int slot) => tester.getRect(
      pedal(PedalButton.values[PedalButton.track1.index + slot]),
    );
    for (final (slot, key) in [
      (0, 'foot_bounce_sources'),
      (1, 'foot_bounce_note'),
      (2, 'foot_bounce_common'),
      (3, 'foot_bounce_length'),
    ]) {
      expect(rect(key).left, closeTo(column(slot).left + 26, .5));
      expect(rect(key).right, lessThanOrEqualTo(column(slot).right - 25.5));
    }
    expect(rect('foot_bounce_longer').right, closeTo(column(2).right - 26, .5));
  });

  testWidgets('shows the destination while it bounces, whatever the bank', (
    tester,
  ) async {
    await pump(
      tester,
      ready.copyWith(
        step: FootBounceStep.bouncing,
        destination: 1,
        percent: 42,
      ),
      bank: 1,
    );
    expect(inPedal(PedalButton.track2, '42%'), findsOneWidget);
    // Only Exit works.
    expect(pedal(PedalButton.mode), findsOneWidget);
    expect(pedal(PedalButton.clear), findsNothing);
    expect(pedal(PedalButton.bank), findsNothing);
  });

  testWidgets('a pedal contact and Exit reach Control', (tester) async {
    await pump(
      tester,
      const FootBounceSelection(
        step: FootBounceStep.done,
        route: made,
        undo: (bounce: made, ready: true),
      ),
    );
    expect(inPedal(PedalButton.track2, 'Bounced'), findsOneWidget);
    for (final button in [PedalButton.undo, PedalButton.mode]) {
      await tester.tap(pedal(button));
      verify(() => control.footBouncePressed(button, any()));
      verify(() => control.footBounceReleased(button, any()));
    }
  });

  testWidgets('says when it was undone, with Redo on the hold', (tester) async {
    await pump(
      tester,
      const FootBounceSelection(
        step: FootBounceStep.done,
        route: made,
        undone: true,
        redo: (bounce: made, ready: true),
      ),
    );
    expect(inPedal(PedalButton.track2, 'Undone'), findsOneWidget);
    expect(inPedal(PedalButton.undo, 'Redo'), findsOneWidget);
    expect(inPedal(PedalButton.undo, 'Undo'), findsNothing);
    // A screen reader's tap on it is that hold.
    final node = tester.getSemantics(pedal(PedalButton.undo));
    node.owner!.performAction(node.id, SemanticsAction.tap);
    verify(() => control.activateFootBouncePedal(PedalButton.undo, hold: true));
  });

  testWidgets('every notice has its words', (tester) async {
    await pump(tester, const FootBounceSelection());
    final l10n = tester.element(find.byType(FootBounceView)).l10n;
    final words = {
      for (final notice in FootBounceNotice.values)
        if (notice != FootBounceNotice.landed)
          footBounceNoticeText(l10n, notice),
    };
    expect(words, hasLength(FootBounceNotice.values.length - 1));
  });
}
