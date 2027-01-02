@Tags(['screenshots'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:clock/clock.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/library/view/library_page.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/session/session.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../helpers/helpers.dart';
import '../helpers/text_fit.dart';

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockSessionRepository extends Mock implements SessionRepository;

class _MockPedalRepository extends Mock implements PedalRepository;

class _MockInputsCubit extends MockCubit<InputsState> implements InputsCubit;

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockTracksCubit extends MockCubit<TracksState> implements TracksCubit;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

/// The board's evening: the open session was saved two minutes ago.
final _now = DateTime(2026, 12, 21, 23, 6);

SessionSummary _summary(
  String id,
  String name,
  double bpm,
  int tracks,
  DateTime saved, {
  LooperMode mode = LooperMode.multi,
  String? folder,
}) => SessionSummary(
  id: id,
  name: name,
  folder: folder,
  modifiedAt: saved,
  trackCount: tracks,
  populatedChannels: [for (var c = 0; c < tracks; c++) c],
  tempoBpm: bpm,
  fxCount: 3,
  looperMode: mode,
);

/// The board's eight sessions.
final List<SessionSummary> _catalog = [
  _summary('s-1', 'Evening loop', 84, 4, DateTime(2026, 12, 21, 23, 4)),
  _summary(
    's-2',
    'Sunday rehearsal',
    96,
    3,
    DateTime(2026, 12, 20, 21, 40),
    mode: LooperMode.song,
  ),
  _summary('s-3', 'Ambient set', 70, 8, DateTime(2026, 12, 14, 20)),
  _summary('s-4', 'Band practice', 120, 6, DateTime(2026, 12, 12, 19)),
  _summary('s-5', 'Vocal ideas', 90, 3, DateTime(2026, 12, 9, 18)),
  _summary('s-6', 'Drum and bass jam', 172, 4, DateTime(2026, 12, 2, 22)),
  _summary('s-7', 'Covers night', 104, 7, DateTime(2026, 11, 28, 23)),
  _summary('s-8', 'Untitled 12', 0, 0, DateTime(2026, 11, 20, 12)),
];

SessionPreviewTrack _track(int channel, int bars) => SessionPreviewTrack(
  channel: channel,
  lengthFrames: bars * 137143,
  baseLengthFrames: 4 * 137143,
  bars: bars,
  layers: 4,
  muted: false,
  fxCount: 3,
  liveLayerFile: 'track${channel}_lane0_L0.wav',
);

SessionPreview _previewOf(String id) {
  final summary = _catalog.firstWhere((s) => s.id == id);
  return SessionPreview(
    summary: summary,
    tracks: switch (id) {
      's-2' => [_track(0, 4), _track(1, 4), _track(2, 2)],
      's-3' => [for (var c = 0; c < 8; c++) _track(c, 2)],
      _ => [for (final c in summary.populatedChannels) _track(c, 4)],
    },
    fxCount: summary.fxCount,
    sampleRate: 48000,
    trackNames: const {0: 'VERSE', 1: 'CHORUS', 2: 'BRIDGE', 3: 'OUTRO'},
    hasMixdown: id == 's-1',
    looperMode: summary.looperMode ?? LooperMode.multi,
  );
}

/// Images of the Library to compare with the redesign's Library and
/// LibNewSong boards (SEG-235). CI
/// renders them into the `screenshots` artifact; nothing compares pixels.
void main() {
  setUpAll(() {
    registerFallbackValue(_track(0, 1));
    registerFallbackValue(<TrackEffect>[]);
  });

  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  // The debug ribbon would sit in every image that frames the navigator.
  setUp(() => WidgetsApp.debugAllowBannerOverride = false);
  tearDown(() => WidgetsApp.debugAllowBannerOverride = true);

  Future<void> pump(
    WidgetTester tester, {
    String current = 's-1',
    Stream<SessionState> states = const Stream.empty(),
    List<String> folders = const [],
    List<String>? trackNames,
    int inputCount = 2,
    Map<int, String> inputNames = const {},
    int fxRoomNs = 7192,
    bool largeText = false,
    bool lowInternalSpace = false,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = _MockSessionCubit();
    when(session.refreshSessions).thenAnswer((_) async {});
    whenListen(
      session,
      states,
      initialState: SessionState(
        currentSessionId: current,
        currentSessionName: _catalog.firstWhere((s) => s.id == current).name,
        sessions: _catalog,
        folders: folders,
      ),
    );
    final repository = _MockSessionRepository();
    when(() => repository.readPreview(any())).thenAnswer(
      (call) async => _previewOf(call.positionalArguments.first as String),
    );
    // Each track's level, as the board fills its cards.
    when(() => repository.readPeaks(any(), any())).thenAnswer((call) async {
      final channel =
          (call.positionalArguments[1] as SessionPreviewTrack).channel;
      const levels = [0.70, 0.82, 0.55, 0.6, 0.48, 0.66, 0.74, 0.52];
      return Float32List.fromList(List.filled(256, levels[channel]));
    });
    when(
      () => repository.startAudition(
        any(),
        stillWanted: any(named: 'stillWanted'),
      ),
    ).thenAnswer(
      (_) async => const AuditionStart(
        result: EngineResult.ok,
        frames: 48000 * 120,
        rate: 48000,
        truncated: true,
      ),
    );
    when(repository.auditionState).thenReturn(
      const AuditionState(
        frames: 48000 * 120,
        position: 48000 * 12,
        outputs: 0x3,
      ),
    );
    when(repository.stopAudition).thenReturn(EngineResult.ok);
    final pedal = _MockPedalRepository();
    when(() => pedal.events).thenAnswer((_) => const Stream.empty());
    // The live rig holds the current session's three tracks.
    final looper = _MockLooperBloc();
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: LooperState(
        tracks: [
          for (var c = 0; c < 8; c++)
            Track(
              channel: c,
              state: c < 3 ? TrackState.stopped : TrackState.empty,
              lengthFrames: c < 3 ? 48000 : 0,
            ),
        ],
      ),
    );
    // The effects budget Ed's setup is checked against.
    final looperRepository = _MockLooperRepository();
    when(() => looperRepository.fxGrowthNs(any())).thenReturn(100);
    when(() => looperRepository.fxRoomNs).thenReturn(fxRoomNs);
    when(looperRepository.allTrackChains).thenReturn(const {});
    when(looperRepository.allLaneChains).thenReturn(const {});
    when(() => looperRepository.state).thenReturn(
      LooperState(
        status: EngineStatus(
          isConnected: true,
          devicePresent: true,
          inputChannels: inputCount,
        ),
      ),
    );
    when(() => looperRepository.isSource(any())).thenReturn(true);
    final inputs = _MockInputsCubit();
    when(() => inputs.state).thenReturn(InputsState(names: inputNames));
    final tracks = _MockTracksCubit();
    when(() => tracks.state).thenReturn(
      TracksState(
        names:
            trackNames ??
            [
              'VERSE',
              'CHORUS',
              'BRIDGE',
              'OUTRO',
              for (var c = 4; c < 8; c++) 'TRACK ${c + 1}',
            ],
      ),
    );
    await tester.pumpApp(
      largeText: largeText,
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<SessionRepository>.value(value: repository),
          RepositoryProvider<LooperRepository>.value(value: looperRepository),
          RepositoryProvider<PedalRepository>.value(value: pedal),
          RepositoryProvider<GuardRegistry>.value(value: GuardRegistry()),
          RepositoryProvider<FxCatalogueRepository>.value(
            value: FxCatalogueRepository(
              source: AssetBundleFxCatalogueSource(TestAssetBundle()),
            ),
          ),
          RepositoryProvider<BackingRepository>(
            create: (_) => testBackingRepository(),
          ),
          RepositoryProvider<StorageRepository>.value(value: NoDrive()),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<SessionCubit>.value(value: session),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<TracksCubit>.value(value: tracks),
            BlocProvider<InputsCubit>.value(value: inputs),
            BlocProvider(
              create: (_) => testStorageCubit(low: lowInternalSpace),
            ),
          ],
          child: DefaultAssetBundle(
            bundle: TestAssetBundle(),
            child: const LibraryPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  // The navigator, so a sheet or dialog over the page is in the image.
  Future<void> shot(String name) => expectLater(
    find.byType(Navigator).first,
    matchesGoldenFile('goldens/library_$name.png'),
  );

  /// A scene at the board's time.
  void scene(String description, Future<void> Function(WidgetTester) body) =>
      testWidgets(
        description,
        (tester) => withClock(Clock.fixed(_now), () => body(tester)),
        skip: !rendersScreenshots,
      );

  scene('Library: the open session selected', (tester) async {
    await pump(tester);
    await shot('current');
  });

  // Setup › Appearance › Text size › Large (SEG-229): every text shows in
  // full on the console's 1920 x 1080.
  scene('Library: the open session selected, large text', (tester) async {
    await pump(tester, largeText: true);
    expect(tester.takeException(), isNull);
    expect(clippedTexts(tester), isEmpty);
    await shot('current_large');
  });

  scene('Library: another session selected (the board)', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('library_row_s-2')));
    await tester.pumpAndSettle();
    await shot('selected');
  });

  scene('Library: a session with eight tracks', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('library_row_s-3')));
    await tester.pumpAndSettle();
    await shot('eight_tracks');
  });

  scene('Library: with folders', (tester) async {
    await pump(tester, folders: const ['Gigs', 'Ideas']);
    await shot('folders');
  });

  scene('Library: More on the selected session', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('library_row_s-2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('library_more')));
    await tester.pumpAndSettle();
    await shot('more');
  });

  scene('Library: Rename on the keyboard sheet', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('library_rename')));
    await tester.pumpAndSettle();
    await shot('rename');
  });

  scene('Library: Listen on the open session', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('library_listen')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await shot('listen');
  });

  for (final (name, low) in [
    ('save_failed', false),
    ('save_failed_low_storage', true),
  ]) {
    scene('Library: $name', (tester) async {
      // The line reports a save taken while the Library is open.
      final states = StreamController<SessionState>();
      addTearDown(states.close);
      await pump(tester, states: states.stream, lowInternalSpace: low);
      states.add(
        SessionState(
          status: SessionStatus.failure,
          error: SessionError.saveFailed,
          currentSessionId: 's-1',
          currentSessionName: 'Evening loop',
          sessions: _catalog,
          failureCount: 1,
        ),
      );
      await tester.pumpAndSettle();
      await shot(name);
    });
  }

  scene('Library: a name that is taken', (tester) async {
    final states = StreamController<SessionState>();
    addTearDown(states.close);
    await pump(tester, states: states.stream);
    states.add(
      SessionState(
        status: SessionStatus.failure,
        error: SessionError.nameCollision,
        failureCount: 1,
        takenName: 'Evening loop',
        currentSessionId: 's-1',
        currentSessionName: 'Evening loop',
        sessions: _catalog,
      ),
    );
    await tester.pumpAndSettle();
    await shot('name_taken');
  });

  scene('Library: a session whose layers do not read', (tester) async {
    final states = StreamController<SessionState>();
    addTearDown(states.close);
    await pump(tester, states: states.stream);
    await tester.tap(find.byKey(const Key('library_row_s-2')));
    await tester.pumpAndSettle();
    states.add(
      SessionState(
        status: SessionStatus.failure,
        error: SessionError.corruptLayers,
        failedSessionId: 's-2',
        currentSessionId: 's-1',
        currentSessionName: 'Evening loop',
        sessions: _catalog,
      ),
    );
    await tester.pumpAndSettle();
    await shot('layers_unreadable');
  });

  scene('New session: the sheet (the board)', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('library_new_loop')));
    await tester.pumpAndSettle();
    await shot('new_loop');
  });

  Future<void> chooseEds(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('library_new_loop')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new_loop_template_eds')));
    await tester.pumpAndSettle();
  }

  scene("New session: Ed's setup", (tester) async {
    await pump(tester);
    await chooseEds(tester);
    await shot('new_loop_eds');
  });

  scene("New session: Ed's setup replacing custom track names", (tester) async {
    await pump(
      tester,
      trackNames: [
        'Lead',
        'Keys',
        for (var c = 2; c < 8; c++) 'TRACK ${c + 1}',
      ],
    );
    await chooseEds(tester);
    await shot('new_loop_eds_names');
  });

  scene("New session: Ed's setup with eight inputs, two named", (tester) async {
    await pump(
      tester,
      inputCount: 8,
      inputNames: const {4: 'Guitar', 7: 'Vocal mic'},
    );
    await chooseEds(tester);
    await shot('new_loop_eds_eight_inputs');
  });

  scene("New session: Ed's setup in larger text", (tester) async {
    await pump(tester, largeText: true);
    await chooseEds(tester);
    expect(tester.takeException(), isNull);
    expect(clippedTexts(tester), isEmpty);
    await shot('new_loop_eds_large_text');
  });

  scene("New session: Ed's setup with one input", (tester) async {
    await pump(tester, inputCount: 1);
    await chooseEds(tester);
    await shot('new_loop_eds_one_input');
  });

  scene("New session in Spanish: Ed's setup", (tester) async {
    tester.platformDispatcher.localesTestValue = const [Locale('es')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pump(tester);
    await chooseEds(tester);
    await shot('new_loop_es_eds_inputs');
  });

  scene("New session: Ed's setup over the effects budget", (tester) async {
    await pump(tester, fxRoomNs: 0);
    await chooseEds(tester);
    await shot('new_loop_eds_over_budget');
  });

  for (final eds in [false, true]) {
    scene(
      'New session in Spanish${eds ? ", Ed's setup over the budget" : ''}',
      (tester) async {
        tester.platformDispatcher.localesTestValue = const [Locale('es')];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        await pump(tester, fxRoomNs: eds ? 0 : 7192);
        if (eds) {
          await chooseEds(tester);
        } else {
          await tester.tap(find.byKey(const Key('library_new_loop')));
          await tester.pumpAndSettle();
        }
        await shot(eds ? 'new_loop_es_eds' : 'new_loop_es');
      },
    );
  }

  /// Films [count] 60 fps frames of what is on screen into
  /// `goldens/frames/<name>/`, numbered on from [first]; returns the next
  /// number. Runs only with `--dart-define=frames=true`, for the videos the
  /// redesign's animations are approved from.
  Future<int> film(
    WidgetTester tester,
    String name,
    int first,
    int count,
  ) async {
    var frame = first;
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(microseconds: 16667));
      await expectLater(
        find.byType(Navigator).first,
        matchesGoldenFile(
          'goldens/frames/$name/frame_${'$frame'.padLeft(4, '0')}.png',
        ),
      );
      frame++;
    }
    return frame;
  }

  testWidgets(
    'Frames: the New session sheet opens, changes and closes',
    (tester) => withClock(Clock.fixed(_now), () async {
      await pump(tester);
      const name = 'part8-new-session-sheet';
      var f = await film(tester, name, 0, 12);
      await tester.tap(find.byKey(const Key('library_new_loop')));
      f = await film(tester, name, f, 30);
      await tester.tap(find.byKey(const Key('new_loop_template_eds')));
      f = await film(tester, name, f, 30);
      await tester.tap(find.byKey(const Key('new_loop_keep')));
      f = await film(tester, name, f, 30);
      await tester.tap(find.byKey(const Key('new_loop_keep')));
      f = await film(tester, name, f, 30);
      await tester.tap(find.byKey(const Key('new_loop_cancel')));
      await film(tester, name, f, 24);
    }),
    skip: !rendersScreenshots || !_frames,
  );

  testWidgets(
    'Frames: a row is chosen, then loaded',
    (tester) => withClock(Clock.fixed(_now), () async {
      final states = StreamController<SessionState>();
      addTearDown(states.close);
      await pump(tester, states: states.stream);
      const name = 'part8-row-and-load';
      var f = await film(tester, name, 0, 12);
      await tester.tap(find.byKey(const Key('library_row_s-2')));
      f = await film(tester, name, f, 30);
      // Sunday rehearsal loads: Load session gives way to Return to
      // tracks.
      states.add(
        SessionState(
          currentSessionId: 's-2',
          currentSessionName: 'Sunday rehearsal',
          sessions: _catalog,
        ),
      );
      await film(tester, name, f, 36);
    }),
    skip: !rendersScreenshots || !_frames,
  );
}

/// Whether the animation frames are filmed.
const _frames = bool.fromEnvironment('frames');
