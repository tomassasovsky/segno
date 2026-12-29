import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_sessions.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_sessions_view.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:session_repository/session_repository.dart';

import '../../helpers/helpers.dart';

class _Sessions extends Mock implements SessionRepository;

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Recorder extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

FootSessionCatalogue _catalogue(List<String> names, {String? openId}) =>
    FootSessionCatalogue(
      sessions: [
        for (final (index, name) in names.indexed)
          FootSessionEntry(
            id: name,
            name: name,
            trackCount: index + 1,
            tempoBpm: index.isEven ? 84 : 0,
            looperMode: index.isEven ? LooperMode.song : null,
          ),
      ],
      openId: openId,
    );

void main() {
  late _Control control;
  late _Tracks tracks;
  late _Looper looper;
  late _Recorder recorder;
  late _Sessions sessions;

  setUpAll(() => registerFallbackValue(Object()));

  /// What the repository says about the session shown.
  void previewIs(SessionPreview preview) =>
      when(() => sessions.readPreview(any())).thenAnswer((_) async => preview);

  /// The rig under the face: [tracks] on the looper, and a performance
  /// recording [recording] or not.
  void rig({List<Track> tracks = const [], bool recording = false}) {
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: LooperState(tracks: tracks),
    );
    whenListen(
      recorder,
      const Stream<PerformanceRecorderState>.empty(),
      initialState: recording
          ? const PerformanceRecorderArmed(
              elapsed: Duration.zero,
              overrun: false,
            )
          : const PerformanceRecorderIdle(),
    );
  }

  setUp(() {
    control = _Control();
    tracks = _Tracks();
    looper = _Looper();
    recorder = _Recorder();
    sessions = _Sessions();
    previewIs(
      const SessionPreview(
        summary: SessionSummary(id: 'x', name: 'x'),
        tracks: [],
        fxCount: 0,
        sampleRate: 48000,
      ),
    );
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
    rig();
  });

  void given(
    FootSessionCatalogue catalogue, {
    FootSessionsSelection selection = const FootSessionsSelection(),
  }) => whenListen(
    control,
    const Stream<ControlState>.empty(),
    initialState: ControlState(
      mode: InteractionMode.sessions,
      sessionCatalogue: catalogue,
      footSessions: selection,
    ),
  );

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<SessionRepository>.value(value: sessions),
          RepositoryProvider<LooperRepository>.value(
            value: liveLooperRepository(),
          ),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<TracksCubit>.value(value: tracks),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
          ],
          child: const Scaffold(body: FootSessionsView()),
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  Finder under(PedalButton button, String text) =>
      find.descendant(of: pedal(button), matching: find.text(text));

  const readout = Key('foot_sessions_preview');

  Finder inReadout(String text) =>
      find.descendant(of: find.byKey(readout), matching: find.text(text));

  testWidgets('names the page and puts each session under its track pedal', (
    tester,
  ) async {
    given(_catalogue(const ['a', 'b', 'c', 'd', 'e'], openId: 'a'));
    await pump(tester);

    expect(find.text('Sessions · page 1 of 2'), findsOneWidget);
    expect(find.byKey(const Key('foot_sessions_hint')), findsOneWidget);
    expect(under(PedalButton.track1, 'a'), findsOneWidget);
    expect(under(PedalButton.track1, 'Open now'), findsOneWidget);
    expect(under(PedalButton.track2, '2 tracks'), findsOneWidget);
    expect(under(PedalButton.track3, 'Song · 84 BPM'), findsOneWidget);
    expect(find.text('e'), findsNothing);
    // The loops stay on top.
    expect(find.byType(FootColumn), findsNWidgets(4));
    expect(under(PedalButton.undo, 'Save'), findsOneWidget);
    expect(under(PedalButton.clear, 'Previous page'), findsOneWidget);
    expect(under(PedalButton.bank, 'Next page'), findsOneWidget);
    expect(under(PedalButton.mode, 'Exit'), findsOneWidget);
    // Rec/Play and Stop work as in Tracks: no cell.
    expect(pedal(PedalButton.recPlay), findsNothing);
  });

  testWidgets('the last page has no card under the pedals with no session', (
    tester,
  ) async {
    given(
      _catalogue(const ['a', 'b', 'c', 'd', 'e']),
      selection: const FootSessionsSelection(page: 1),
    );
    await pump(tester);

    expect(find.text('Sessions · page 2 of 2'), findsOneWidget);
    expect(under(PedalButton.track1, 'e'), findsOneWidget);
    expect(pedal(PedalButton.track2), findsNothing);
  });

  testWidgets('a session the player hid is under no pedal, and the heading '
      'names the open one', (tester) async {
    given(
      const FootSessionCatalogue(
        sessions: [
          FootSessionEntry(id: 'a', name: 'Alpha'),
          FootSessionEntry(id: 'x', name: 'Scratch', onFace: false),
        ],
        openId: 'x',
      ),
    );
    await pump(tester);

    expect(find.text('Scratch'), findsNothing);
    expect(find.textContaining('Open: Scratch'), findsOneWidget);
  });

  testWidgets('with every session hidden it says where to show them', (
    tester,
  ) async {
    given(
      const FootSessionCatalogue(
        sessions: [FootSessionEntry(id: 'x', name: 'Scratch', onFace: false)],
      ),
    );
    await pump(tester);

    expect(find.byKey(const Key('foot_sessions_none')), findsOneWidget);
    expect(
      find.text(
        'Every session is hidden from the pedal. Show them in Library.',
      ),
      findsOneWidget,
    );
    expect(find.text('Sessions'), findsOneWidget);
  });

  testWidgets('with no saved session it says how the first one comes to be', (
    tester,
  ) async {
    given(const FootSessionCatalogue());
    await pump(tester);

    expect(
      find.text('No sessions yet. Save or start a new session.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('foot_sessions_hint')), findsNothing);
  });

  testWidgets('the session being opened says so, and no pedal offers a Hold', (
    tester,
  ) async {
    rig(tracks: const [Track(state: TrackState.playing, lengthFrames: 48000)]);
    given(
      _catalogue(const ['a', 'b', 'c'], openId: 'a'),
      selection: const FootSessionsSelection().opening('c', 0),
    );
    await pump(tester);
    await tester.pump();

    expect(under(PedalButton.track3, 'Opening…'), findsOneWidget);
    expect(under(PedalButton.track1, 'Open now'), findsOneWidget);
    expect(find.text('Opening a session stops playback'), findsNothing);
    expect(find.text('Hold to open'), findsNothing);
    // Undo offers no new session either.
    expect(
      find.textContaining('New session', findRichText: true),
      findsNothing,
    );
  });

  testWidgets('a contact on a card is its pedal', (tester) async {
    given(_catalogue(const ['a', 'b'], openId: 'a'));
    await pump(tester);

    await tester.tap(pedal(PedalButton.track2));
    await tester.pump();
    verify(() => control.footSessionsPressed(PedalButton.track2, any()))
        .called(1);
    verify(() => control.footSessionsReleased(PedalButton.track2, any()))
        .called(1);
  });

  testWidgets("a pending Hold to open fills the shown card's bar", (
    tester,
  ) async {
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: ControlState(
        mode: InteractionMode.sessions,
        sessionCatalogue: _catalogue(const ['a', 'b'], openId: 'a'),
        footSessions: const FootSessionsSelection().previewing('b'),
        pendingHolds: const {PedalButton.track2},
      ),
    );
    await pump(tester);
    await tester.pump(const Duration(milliseconds: 400));

    final fill = find.byKey(const Key('foot_sessions_hold_fill_track2'));
    // Halfway through the 800 ms hold.
    expect(
      tester.widget<FractionallySizedBox>(fill).widthFactor,
      moreOrLessEquals(0.5, epsilon: 0.05),
    );
    // The open session has nothing to open.
    expect(
      find.byKey(const Key('foot_sessions_hold_fill_track1')),
      findsNothing,
    );
    await tester.pump(const Duration(seconds: 1));
  });

  group('what an Open would end is in the card', () {
    const playing = Track(state: TrackState.playing, lengthFrames: 48000);
    const ends = Key('foot_sessions_preview_ends');

    Future<void> show(WidgetTester tester, String id) async {
      given(
        _catalogue(const ['a', 'b', 'c'], openId: 'a'),
        selection: const FootSessionsSelection().previewing(id),
      );
      await pump(tester);
      await tester.pump();
    }

    testWidgets('a playing track: stops playback', (tester) async {
      rig(tracks: const [playing]);
      await show(tester, 'b');

      expect(
        under(PedalButton.track2, 'Opening a session stops playback'),
        findsOneWidget,
      );
    });

    testWidgets('a take: ends the take', (tester) async {
      rig(
        tracks: const [
          playing,
          Track(channel: 1, state: TrackState.recording),
        ],
      );
      await show(tester, 'b');

      expect(find.text('Opening a session ends the take'), findsWidgets);
      expect(find.text('Opening a session stops playback'), findsNothing);
    });

    testWidgets('a performance recording: ends the recording', (tester) async {
      rig(tracks: const [playing], recording: true);
      await show(tester, 'b');

      expect(find.text('Opening a session ends the recording'), findsWidgets);
    });

    testWidgets('nothing, with the rig stopped', (tester) async {
      rig(
        tracks: const [Track(state: TrackState.stopped, lengthFrames: 48000)],
      );
      await show(tester, 'b');

      expect(find.byKey(readout), findsOneWidget);
      expect(find.byKey(ends), findsNothing);
    });

    testWidgets('the open session reads Open now, whatever plays', (
      tester,
    ) async {
      rig(tracks: const [playing]);
      await show(tester, 'a');

      expect(under(PedalButton.track1, 'Open now'), findsOneWidget);
      expect(
        under(PedalButton.track1, 'Opening a session stops playback'),
        findsNothing,
      );
    });
  });

  testWidgets('the session whose Open failed says so, and can be tried '
      'again', (tester) async {
    given(
      _catalogue(const ['a', 'b', 'c'], openId: 'a'),
      selection: const FootSessionsSelection()
          .opening('b', 0)
          .settled(failed: 'b'),
    );
    await pump(tester);
    await tester.pump();

    expect(under(PedalButton.track2, 'Could not open'), findsOneWidget);
    expect(under(PedalButton.track2, 'Hold to open'), findsOneWidget);
  });

  testWidgets('with one page Clear and Bank have no cell, and Undo keeps its '
      'Hold', (tester) async {
    given(_catalogue(const ['a', 'b'], openId: 'a'));
    await pump(tester);

    expect(find.text('Sessions · page 1 of 1'), findsOneWidget);
    expect(
      find.descendant(
        of: pedal(PedalButton.undo),
        matching: find.textContaining('New session', findRichText: true),
      ),
      findsOneWidget,
    );
    // Nothing to turn to: the page pedals have no cell.
    expect(pedal(PedalButton.bank), findsNothing);
    expect(pedal(PedalButton.clear), findsNothing);
  });

  testWidgets('a session with no recordings is not called empty', (
    tester,
  ) async {
    given(
      const FootSessionCatalogue(
        sessions: [
          FootSessionEntry(id: 'a', name: 'Verse setup'),
          FootSessionEntry(
            id: 'b',
            name: 'Chorus setup',
            tempoBpm: 84,
            looperMode: LooperMode.band,
          ),
        ],
      ),
    );
    await pump(tester);

    expect(under(PedalButton.track2, 'No recordings'), findsOneWidget);
    expect(under(PedalButton.track1, 'Band · 84 BPM'), findsOneWidget);
  });

  testWidgets('a 40-character name stays in its own card', (tester) async {
    const long = 'Friday night at the corner bar, late set';
    given(_catalogue(const [long, 'x', 'y', 'z'], openId: long));
    await pump(tester);

    expect(tester.takeException(), isNull);
    final own = tester.getRect(pedal(PedalButton.track1));
    final name = tester.getRect(under(PedalButton.track1, long));
    expect(name.left, greaterThanOrEqualTo(own.left));
    expect(name.right, lessThanOrEqualTo(own.right));
  });

  group('the shown session', () {
    String chainOf(List<TrackEffectType> types) => encodeFxChain(
      FxChainEnvelope(
        entries: [for (final type in types) BuiltInEffect(type: type)],
      ),
    );

    SessionPreviewTrack track(int channel) => SessionPreviewTrack(
      channel: channel,
      lengthFrames: 96000,
      baseLengthFrames: 96000,
      bars: 1,
      layers: 1,
      muted: false,
      fxCount: 0,
      liveLayerFile: 'layers/$channel.wav',
    );

    Future<void> show(WidgetTester tester) async {
      given(
        _catalogue(const ['a', 'b'], openId: 'a'),
        selection: const FootSessionsSelection().previewing('b'),
      );
      await pump(tester);
      await tester.pump();
    }

    String label(WidgetTester tester, int row) {
      final texts = tester.widgetList<AppText>(
        find.descendant(
          of: find.byKey(Key('foot_sessions_preview_row_$row')),
          matching: find.byType(AppText),
        ),
      );
      return texts.map((text) => text.data).join(' | ');
    }

    testWidgets('lists loop mode, tempo, loop length, tracks and effects', (
      tester,
    ) async {
      previewIs(
        SessionPreview(
          summary: const SessionSummary(
            id: 'b',
            name: 'b',
            tempoBpm: 84,
            tsNum: 6,
            tsDen: 8,
          ),
          tracks: [track(0), track(3)],
          fxCount: 0,
          sampleRate: 48000,
          looperMode: LooperMode.song,
          loopBars: 8,
          inputChains: [
            chainOf(const [TrackEffectType.delay, TrackEffectType.reverb]),
            chainOf(const [TrackEffectType.delay]),
          ],
          allTracksChain: chainOf(const [TrackEffectType.reverb]),
        ),
      );
      await show(tester);

      expect(under(PedalButton.track2, 'Shown · hold to open'), findsOneWidget);
      expect(label(tester, 0), 'Loop mode | Song');
      expect(label(tester, 1), 'Tempo | 84 BPM · 6/8');
      expect(label(tester, 2), 'Loop length | 8 bars');
      expect(label(tester, 3), 'Tracks | 2 recorded');
      expect(label(tester, 4), 'Effects | Delay, Reverb');
    });

    testWidgets('a loop that is not whole bars gives its beats', (
      tester,
    ) async {
      previewIs(
        const SessionPreview(
          summary: SessionSummary(id: 'b', name: 'b'),
          tracks: [],
          fxCount: 0,
          sampleRate: 48000,
          loopBeats: 7,
        ),
      );
      await show(tester);
      expect(label(tester, 2), 'Loop length | 7 beats');
    });

    testWidgets('a setup with nothing in it says each of those in words', (
      tester,
    ) async {
      previewIs(
        const SessionPreview(
          summary: SessionSummary(id: 'b', name: 'b'),
          tracks: [],
          fxCount: 0,
          sampleRate: 48000,
          looperMode: LooperMode.free,
        ),
      );
      await show(tester);

      expect(label(tester, 0), 'Loop mode | Free');
      expect(label(tester, 1), 'Tempo | No tempo');
      expect(label(tester, 2), 'Tracks | None recorded');
      expect(label(tester, 3), 'Effects | None');
      expect(
        find.byKey(const Key('foot_sessions_preview_row_4')),
        findsNothing,
      );
    });

    testWidgets('a long list of effects says how many more there are', (
      tester,
    ) async {
      previewIs(
        SessionPreview(
          summary: const SessionSummary(id: 'b', name: 'b'),
          tracks: const [],
          fxCount: 0,
          sampleRate: 48000,
          outputChains: [
            chainOf(const [
              TrackEffectType.delay,
              TrackEffectType.reverb,
              TrackEffectType.chorus,
              TrackEffectType.tremolo,
              TrackEffectType.wah,
              TrackEffectType.drive,
            ]),
          ],
        ),
      );
      await show(tester);

      expect(inReadout('Delay, Reverb, Chorus, Tremolo, +2'), findsOneWidget);
    });

    testWidgets('a session that cannot be read says so and keeps its name', (
      tester,
    ) async {
      when(() => sessions.readPreview(any())).thenThrow(StateError('gone'));
      await show(tester);

      expect(
        under(PedalButton.track2, 'This session could not be read.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<AppText>(
              find.byKey(const Key('foot_sessions_preview_name')),
            )
            .data,
        'b',
      );
      expect(find.byKey(readout), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
