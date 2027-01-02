import 'dart:async';
import 'dart:typed_data';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:clock/clock.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/view/library_page.dart';
import 'package:segno/library/view/library_preview_card.dart';
import 'package:segno/library/view/library_sessions_tab.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/library/view/new_loop_sheet.dart';
import 'package:segno/library/view/session_repair_sheet.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/session.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/helpers.dart';

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockSessionRepository extends Mock implements SessionRepository;

class _MockPedalRepository extends Mock implements PedalRepository;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockInputsCubit extends MockCubit<InputsState> implements InputsCubit;

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockSessionSettings extends Mock implements SessionSettingsCoordinator;

class _MockTracksCubit extends MockCubit<TracksState> implements TracksCubit;

final _saved = DateTime(2026, 9, 7, 10);

final _catalog = [
  SessionSummary(
    id: 's-cur',
    name: 'Evening loop',
    modifiedAt: _saved,
    trackCount: 3,
    populatedChannels: const [0, 1, 2],
    tempoBpm: 84,
    fxCount: 15,
  ),
  SessionSummary(
    id: 's-gig',
    name: 'Night set',
    folder: 'Gigs',
    modifiedAt: _saved,
    trackCount: 1,
    populatedChannels: const [4],
  ),
  const SessionSummary(id: 's-new', name: 'New session 2'),
];

SessionPreviewTrack _track(int channel, int frames, {int bars = 0}) =>
    SessionPreviewTrack(
      channel: channel,
      lengthFrames: frames,
      baseLengthFrames: 4000,
      bars: bars,
      layers: 4,
      muted: false,
      fxCount: 3,
      liveLayerFile: 'track${channel}_lane0_L0.wav',
    );

SessionPreview _previewOf(String id) => switch (id) {
  's-cur' => SessionPreview(
    summary: _catalog[0],
    tracks: [
      _track(0, 2000, bars: 2),
      _track(1, 4000, bars: 4),
      _track(2, 1000, bars: 1),
    ],
    fxCount: 15,
    sampleRate: 48000,
    hasMixdown: true,
  ),
  's-gig' => SessionPreview(
    summary: _catalog[1],
    trackNames: const {4: 'DRUMS'},
    tracks: [_track(4, 72000)],
    fxCount: 2,
    sampleRate: 48000,
    hasMixdown: true,
  ),
  _ => SessionPreview(
    summary: _catalog[2],
    tracks: const [],
    fxCount: 0,
    sampleRate: 48000,
  ),
};

/// The app's assets with Ed's setup's presets never arriving, so the sheet
/// stays on reading them.
class _PresetsNeverRead extends TestAssetBundle {
  @override
  Future<ByteData> load(String key) => key.endsWith('.fxpreset')
      ? Completer<ByteData>().future
      : super.load(key);
}

void main() {
  late SessionCubit session;
  late SessionRepository repository;
  late LooperRepository looperRepository;
  late _MockInputsCubit inputs;

  /// The console's interface has [count] inputs, or there is none.
  void interface(int count) {
    when(() => looperRepository.isSource(any()))
        .thenAnswer((inv) => (inv.positionalArguments.first as int) < count);
    when(() => looperRepository.state).thenReturn(
      LooperState(
        status: EngineStatus(
          isConnected: count > 0,
          devicePresent: count > 0,
          inputChannels: count,
        ),
      ),
    );
  }

  late PedalRepository pedal;
  late StreamController<PedalEvent> pedalEvents;
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
    registerFallbackValue(_track(0, 1));
    registerFallbackValue(repairRecordings.first);
    const SessionCopy anyCopy = (id: 's', conversion: null);
    registerFallbackValue(anyCopy);
    registerFallbackValue(<TrackEffect>[]);
  });

  setUp(() {
    session = _MockSessionCubit();
    when(session.refreshSessions).thenAnswer((_) async {});
    when(() => session.open(any())).thenAnswer((_) async {});
    repository = _MockSessionRepository();
    when(() => repository.readPreview(any())).thenAnswer(
      (call) async => _previewOf(call.positionalArguments.first as String),
    );
    when(
      () => repository.startAudition(
        any(),
        stillWanted: any(named: 'stillWanted'),
      ),
    ).thenAnswer(
      (_) async => const AuditionStart(
        result: EngineResult.ok,
        frames: 480000,
        rate: 48000,
      ),
    );
    when(() => repository.stopAudition()).thenReturn(EngineResult.ok);
    when(() => repository.auditionState()).thenReturn(
      const AuditionState(frames: 480000, position: 96000, outputs: 0x3),
    );
    when(() => repository.readPeaks(any(), any()))
        .thenAnswer((_) async => null);
    pedalEvents = StreamController<PedalEvent>.broadcast();
    pedal = _MockPedalRepository();
    when(() => pedal.events).thenAnswer((_) => pedalEvents.stream);
    // The effects budget New session's Ed's setup is checked against: room for
    // anything, with no chains on the tracks.
    looperRepository = _MockLooperRepository();
    when(() => looperRepository.fxGrowthNs(any())).thenReturn(100);
    when(() => looperRepository.fxRoomNs).thenReturn(100000);
    when(looperRepository.allTrackChains).thenReturn(const {});
    when(looperRepository.allLaneChains).thenReturn(const {});
    inputs = _MockInputsCubit();
    when(() => inputs.state).thenReturn(const InputsState());
    interface(2);
  });

  tearDown(() => pedalEvents.close());

  /// Pumps the stage with the Library pushed over it, at the pen's 1920 x
  /// 1080, so the layout is the appliance's.
  Future<void> openLibrary(
    WidgetTester tester, {
    SessionState? state,
    Stream<SessionState> states = const Stream.empty(),
    StorageRepository? volumes,
    LooperState looperState = const LooperState(),
    Stream<LooperState> looperStates = const Stream.empty(),
    List<String>? trackNames,
    AssetBundle? assets,
    bool lowInternalSpace = false,
  }) async {
    final looper = _MockLooperBloc();
    whenListen(looper, looperStates, initialState: looperState);
    final tracks = _MockTracksCubit();
    when(() => tracks.state).thenReturn(
      TracksState(
        names: trackNames ?? List.generate(8, (c) => 'TRACK ${c + 1}'),
        console: const {1: 'OLD KEYS'},
      ),
    );
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    whenListen(
      session,
      states,
      initialState:
          state ??
          SessionState(
            currentSessionId: 's-cur',
            currentSessionName: 'Evening loop',
            sessions: _catalog,
            folders: const ['Gigs'],
          ),
    );
    await tester.pumpApp(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<SessionRepository>.value(value: repository),
          RepositoryProvider<PedalRepository>.value(value: pedal),
          RepositoryProvider<LooperRepository>.value(value: looperRepository),
          RepositoryProvider<GuardRegistry>.value(value: GuardRegistry()),
          RepositoryProvider<FxCatalogueRepository>.value(
            value: FxCatalogueRepository(
              source: AssetBundleFxCatalogueSource(assets ?? TestAssetBundle()),
            ),
          ),
          RepositoryProvider<BackingRepository>(
            create: (_) => testBackingRepository(),
          ),
          RepositoryProvider<StorageRepository>.value(
            value: volumes ?? NoDrive(),
          ),
          RepositoryProvider<SessionSettingsCoordinator>.value(
            value: _MockSessionSettings(),
          ),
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
            BlocProvider(
              create: (_) => FxPresetsCubit(
                settings: SettingsRepository(store: FakeKeyValueStore()),
              ),
            ),
          ],
          child: DefaultAssetBundle(
            bundle: assets ?? TestAssetBundle(),
            child: Navigator(
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const LibraryPage(),
                      ),
                    ),
                    child: const Text('stage'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('stage'));
    await tester.pumpAndSettle();
  }

  Finder row(String id) => find.byKey(Key('library_row_$id'));

  Finder inRow(String id, String text) =>
      find.descendant(of: row(id), matching: find.text(text));

  Finder inPreview(Finder finder) => find.descendant(
    of: find.byKey(const Key('library_preview')),
    matching: finder,
  );

  /// Types [text] into the open keyboard sheet and confirms.
  Future<void> type(WidgetTester tester, String text) async {
    for (var i = 0; i < 40; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    }
    for (final ch in text.split('')) {
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: ch);
    }
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
  }

  /// Opens More on the selected session.
  Future<void> openMore(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('library_more')));
    await tester.pumpAndSettle();
  }

  /// Opens the Backups page through More.
  Future<void> openBackups(WidgetTester tester) async {
    await openMore(tester);
    await tester.tap(find.byKey(const Key('fx_option_backups')));
    await tester.pumpAndSettle();
  }

  group('the shell', () {
    testWidgets('the knob reaches and marks everything', (tester) async {
      await openLibrary(tester);
      expectKnobReachesEveryTap(tester);
    });

    testWidgets('draws the close cross, the Sessions and Audio titles, the '
        'search and New session', (tester) async {
      await openLibrary(tester);

      expect(find.byKey(const Key('library_page')), findsOneWidget);
      expect(find.byKey(const Key('library_close')), findsOneWidget);
      expect(find.text(l10n.librarySessions), findsOneWidget);
      expect(find.text(l10n.libraryAudio), findsOneWidget);
      expect(find.byKey(const Key('library_search')), findsOneWidget);
      expect(find.text(l10n.libraryNewSessionButton), findsOneWidget);
      expect(
        tester
            .widget<LibraryButton>(find.byKey(const Key('library_new_loop')))
            .onTap,
        isNotNull,
      );
    });

    testWidgets('New session is inert while a session action runs', (
      tester,
    ) async {
      await openLibrary(
        tester,
        state: SessionState(
          status: SessionStatus.working,
          currentSessionId: 's-cur',
          currentSessionName: 'Evening loop',
          sessions: _catalog,
        ),
      );

      expect(
        tester
            .widget<LibraryButton>(find.byKey(const Key('library_new_loop')))
            .onTap,
        isNull,
      );
    });

    testWidgets('re-reads the catalog when it opens', (tester) async {
      await openLibrary(tester);
      verify(session.refreshSessions).called(1);
    });

    testWidgets('places the header, the list and the selected session on '
        "the board's grid", (tester) async {
      await openLibrary(tester);

      // The header is 112 high with the 520 x 64 search centred in it.
      final search = tester.getRect(find.byKey(const Key('library_search')));
      expect(search.size, const Size(520, 64));
      expect(search.center.dy, closeTo(56, 1));
      // Rows are 84 high, 24 in from the list's left edge.
      final first = tester.getRect(row('s-cur'));
      expect(first.height, 84);
      expect(first.left, 24);
      // The selected session fills the rest of the width, right of the
      // 1040-wide list.
      final preview = tester.getRect(find.byKey(const Key('library_preview')));
      expect(preview.left, closeTo(1040, 2));
      expect(preview.right, 1920);
      expect(preview.top, closeTo(112, 2));
    });
  });

  testWidgets("the track cards carry the selected session's names, not the "
      "open one's; one saved before sessions had them shows the console's old "
      'ones (SEG-252)', (tester) async {
    await openLibrary(
      tester,
      trackNames: ['GUITAR', for (var c = 1; c < 8; c++) 'TRACK ${c + 1}'],
    );
    Finder card(String name) => find.descendant(
      of: find.byKey(const Key('library_track_cards')),
      matching: find.text(name),
    );
    // The open session, saved before schema 24.
    expect(card('GUITAR'), findsNothing);
    expect(card('OLD KEYS'), findsOneWidget);

    await tester.tap(find.byKey(const Key('library_row_s-gig')));
    await tester.pumpAndSettle();
    expect(card('DRUMS'), findsOneWidget);
    expect(card('OLD KEYS'), findsNothing);
  });

  group('edges', () {
    testWidgets("the track cards end at Delete's right edge", (tester) async {
      await openLibrary(tester);
      final delete = tester.getRect(find.byKey(const Key('library_delete')));
      final track = tester.getRect(find.byKey(const Key('library_track_3')));
      final load = tester.getRect(find.byKey(const Key('library_load')));
      final first = tester.getRect(find.byKey(const Key('library_track_0')));

      expect(track.right, delete.right);
      expect(first.left, load.left);
    });
  });

  group('rows', () {
    testWidgets('one per saved session: name, tempo, tracks and when it was '
        'saved, the open one marked LOADED', (tester) async {
      await withClock(Clock.fixed(DateTime(2026, 9, 20)), () async {
        await openLibrary(tester);

        expect(inRow('s-cur', 'Evening loop'), findsOneWidget);
        expect(inRow('s-cur', l10n.libraryLoaded), findsOneWidget);
        expect(inRow('s-cur', '84'), findsOneWidget);
        expect(inRow('s-cur', '3'), findsOneWidget);
        expect(inRow('s-gig', '7 Sep'), findsOneWidget);
        expect(inRow('s-gig', l10n.libraryNoTempo), findsOneWidget);
        expect(inRow('s-gig', l10n.libraryLoaded), findsNothing);
        // No saved date (a stat failure) leaves the column empty.
        expect(inRow('s-new', '0'), findsOneWidget);
      });
    });

    testWidgets('the open session is listed first', (tester) async {
      await openLibrary(
        tester,
        state: SessionState(
          currentSessionId: 's-gig',
          currentSessionName: 'Night set',
          sessions: _catalog,
          folders: const ['Gigs'],
        ),
      );
      expect(
        tester.getTopLeft(row('s-gig')).dy,
        lessThan(tester.getTopLeft(row('s-cur')).dy),
      );
    });

    testWidgets('says so when there are no saved sessions', (tester) async {
      await openLibrary(tester, state: const SessionState());
      expect(find.text(l10n.libraryNoSessions), findsOneWidget);
      expect(inPreview(find.text(l10n.libraryNoSelection)), findsOneWidget);
    });
  });

  group('selection', () {
    testWidgets('opens on the current session, previewed', (tester) async {
      await openLibrary(tester);

      expect(inPreview(find.text('Evening loop')), findsOneWidget);
      for (final fact in ['84 BPM', '4/4', '3 tracks']) {
        expect(inPreview(find.text(fact)), findsOneWidget);
      }
      expect(find.byKey(const Key('library_return_to_tracks')), findsOneWidget);
      expect(find.byKey(const Key('library_open_session')), findsNothing);
    });

    testWidgets('selecting another row previews it and never opens it', (
      tester,
    ) async {
      await openLibrary(tester);

      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      expect(inPreview(find.text('Night set')), findsOneWidget);
      expect(find.byKey(const Key('library_open_session')), findsOneWidget);
      expect(find.byKey(const Key('library_return_to_tracks')), findsNothing);
      verify(() => repository.readPreview('s-gig')).called(1);
      verifyNever(() => session.open(any()));
    });

    testWidgets('Return to tracks turns into Load session in place: one '
        'button, the old word gone before the new one shows', (tester) async {
      await openLibrary(tester);
      final button = find.byKey(const Key('library_load'));
      final element = tester.element(button);

      await tester.tap(row('s-gig'));
      double shown(String key) {
        final word = find.byKey(Key(key));
        if (word.evaluate().isEmpty) return 0;
        return tester
            .widget<FadeTransition>(
              find
                  .ancestor(of: word, matching: find.byType(FadeTransition))
                  .first,
            )
            .opacity
            .value;
      }

      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(microseconds: 16667));
        final out = shown('library_return_to_tracks');
        final into = shown('library_open_session');
        expect(out == 0 || into == 0, isTrue, reason: 'frame $i');
      }
      await tester.pumpAndSettle();
      expect(tester.element(button), same(element));
      expect(shown('library_open_session'), 1);
      expect(find.byKey(const Key('library_return_to_tracks')), findsNothing);
    });

    testWidgets('Open session opens the selected id once', (tester) async {
      await openLibrary(tester);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('library_open_session')));
      await tester.pumpAndSettle();

      verify(() => session.open('s-gig')).called(1);
      // Open keeps the Library: the row becomes current in place.
      expect(find.byKey(const Key('library_page')), findsOneWidget);
    });

    testWidgets('Open session is unavailable while a session action runs', (
      tester,
    ) async {
      await openLibrary(
        tester,
        state: SessionState(
          status: SessionStatus.working,
          currentSessionId: 's-cur',
          sessions: _catalog,
        ),
      );
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('library_open_session')));
      await tester.pumpAndSettle();

      verifyNever(() => session.open(any()));
    });

    testWidgets('an opened session turns its footer into Return to tracks', (
      tester,
    ) async {
      final states = StreamController<SessionState>();
      addTearDown(states.close);
      await openLibrary(tester, states: states.stream);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      states.add(
        SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.loaded,
          currentSessionId: 's-gig',
          currentSessionName: 'Night set',
          sessions: _catalog,
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(inRow('s-gig', l10n.libraryLoaded), findsOneWidget);
      expect(find.byKey(const Key('library_return_to_tracks')), findsOneWidget);
    });

    testWidgets('a refused Open shows its reason on that session', (
      tester,
    ) async {
      final states = StreamController<SessionState>();
      addTearDown(states.close);
      await openLibrary(tester, states: states.stream);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      states.add(
        SessionState(
          status: SessionStatus.failure,
          error: SessionError.unsupportedVersion,
          failedSessionId: 's-gig',
          currentSessionId: 's-cur',
          sessions: _catalog,
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('library_open_refused')), findsOneWidget);
      expect(find.text(l10n.sessionErrorUnsupportedVersion), findsOneWidget);
      // A press that did nothing: a warning (#1562).
      expect(
        tester
            .widget<LibraryRefusalLine>(
              find.byKey(const Key('library_open_refused')),
            )
            .failed,
        isFalse,
      );

      // The refusal belongs to Night set, not to whatever is selected next.
      await tester.tap(row('s-new'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library_open_refused')), findsNothing);
    });

    testWidgets('a session whose loops do not fit in memory says that it did '
        'not open', (tester) async {
      final states = StreamController<SessionState>();
      addTearDown(states.close);
      await openLibrary(tester, states: states.stream);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();
      states.add(
        SessionState(
          status: SessionStatus.failure,
          error: SessionError.notEnoughMemory,
          failedSessionId: 's-gig',
          currentSessionId: 's-cur',
          sessions: _catalog,
        ),
      );
      await tester.pump();
      await tester.pump();

      final name = _catalog.firstWhere((s) => s.id == 's-gig').name;
      final line = tester.widget<LibraryRefusalLine>(
        find.byKey(const Key('library_open_refused')),
      );
      expect(line.message, l10n.sessionOpenFailed(name));
      expect(line.failed, isTrue);
    });

    testWidgets('an Open stopped by missing audio asks for copies of it, and '
        'Cancel leaves its reason on that session (SEG-58)', (tester) async {
      final states = StreamController<SessionState>();
      addTearDown(states.close);
      await openLibrary(tester, states: states.stream);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      states.add(
        SessionState(
          status: SessionStatus.failure,
          failureCount: 1,
          error: SessionError.audioDamaged,
          audioToRepair: repairRecordings,
          failedSessionId: 's-gig',
          currentSessionId: 's-cur',
          sessions: _catalog,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SessionRepairSheet), findsOneWidget);

      await tester.tap(find.byKey(const Key('session_repair_cancel')));
      await tester.pumpAndSettle();
      expect(find.byType(SessionRepairSheet), findsNothing);
      expect(find.text(l10n.sessionErrorAudioDamaged), findsOneWidget);
      verifyNever(() => session.open(any()));
    });

    testWidgets('an Open refused for any other reason says why in the '
        'Library', (tester) async {
      final states = StreamController<SessionState>();
      addTearDown(states.close);
      await openLibrary(tester, states: states.stream);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      // What SessionCubit.open emits when the audio device is not running.
      const reason =
          'Bad state: audio device must be running before session '
          'load';
      states.add(
        SessionState(
          status: SessionStatus.failure,
          error: SessionError.unknown,
          errorMessage: reason,
          failedSessionId: 's-gig',
          currentSessionId: 's-cur',
          sessions: _catalog,
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(
        inPreview(find.text(l10n.sessionErrorGeneric(reason))),
        findsOneWidget,
      );
    });

    testWidgets('a failure of another action shows no Open refusal', (
      tester,
    ) async {
      final states = StreamController<SessionState>();
      addTearDown(states.close);
      await openLibrary(tester, states: states.stream);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      states.add(
        SessionState(
          status: SessionStatus.failure,
          error: SessionError.unknown,
          errorMessage: 'disk full',
          currentSessionId: 's-cur',
          sessions: _catalog,
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('library_open_refused')), findsNothing);
    });

    testWidgets('Open session is dimmed while a session action runs', (
      tester,
    ) async {
      await openLibrary(
        tester,
        state: SessionState(
          status: SessionStatus.working,
          currentSessionId: 's-cur',
          sessions: _catalog,
        ),
      );
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<LibraryButton>(find.byKey(const Key('library_load')))
            .onTap,
        isNull,
      );
    });

    testWidgets('a selection the search hides is not previewed', (
      tester,
    ) async {
      await openLibrary(tester);
      await tester.tap(find.byKey(const Key('library_search')));
      await tester.pumpAndSettle();
      await type(tester, 'night');

      expect(inPreview(find.text(l10n.libraryNoSelection)), findsOneWidget);
      expect(find.byKey(const Key('library_return_to_tracks')), findsNothing);
    });
  });

  group('type', () {
    testWidgets('the figures in the list are tabular, so columns line up', (
      tester,
    ) async {
      await openLibrary(tester);
      final style = tester.widget<Text>(inRow('s-cur', '84')).style!;
      expect(style.fontFeatures, contains(const FontFeature.tabularFigures()));
    });
  });

  group('saved date', () {
    Future<BuildContext> contextOf(WidgetTester tester) async {
      await tester.pumpApp(const SizedBox.shrink());
      return tester.element(find.byType(SizedBox));
    }

    // Not the wall clock's day, so the label must read [now].
    final now = DateTime(2025, 3, 4, 15, 30);

    testWidgets('within the hour it reads in minutes, then today with the '
        'time', (tester) async {
      final context = await contextOf(tester);
      expect(
        savedColumnLabel(context, DateTime(2025, 3, 4, 15, 28), now: now),
        l10n.librarySavedMinutesAgo(2),
      );
      expect(
        savedColumnLabel(context, DateTime(2025, 3, 4, 15, 30), now: now),
        l10n.librarySavedMinutesAgo(1),
      );
      expect(
        savedColumnLabel(context, DateTime(2025, 3, 4, 9, 5), now: now),
        l10n.librarySavedTodayAt('09:05'),
      );
    });

    testWidgets('older saves read as yesterday, then as a short date', (
      tester,
    ) async {
      final context = await contextOf(tester);
      expect(
        savedColumnLabel(context, DateTime(2025, 3, 3, 23, 59), now: now),
        l10n.librarySavedYesterday,
      );
      expect(
        savedColumnLabel(context, DateTime(2025, 2, 7, 10), now: now),
        '7 Feb',
      );
      expect(savedColumnLabel(context, null, now: now), isEmpty);
    });
  });

  group('USB with a drive that cannot be read', () {
    RemovableVolume volume(RemovableVolumeStatus status) => RemovableVolume(
      generation: 1,
      fingerprint: 'f',
      label: 'MAC DRIVE',
      fsType: 'hfsplus',
      sizeBytes: 1,
      status: status,
    );

    testWidgets('an unsupported filesystem says so, not "connect a drive"', (
      tester,
    ) async {
      await openLibrary(
        tester,
        volumes: _OneDrive(volume(RemovableVolumeStatus.unsupported)),
      );
      await openBackups(tester);

      expect(find.byKey(const Key('library_unusable_usb')), findsOneWidget);
      expect(find.text(l10n.libraryUsbUnsupported('hfsplus')), findsOneWidget);
      expect(find.text(l10n.libraryConnectUsb), findsNothing);
    });

    testWidgets('a failed mount says so', (tester) async {
      await openLibrary(
        tester,
        volumes: _OneDrive(volume(RemovableVolumeStatus.mountFailed)),
      );
      await openBackups(tester);

      expect(find.text(l10n.libraryUsbMountFailed), findsOneWidget);
    });

    testWidgets('an ejected drive reads as no drive', (tester) async {
      await openLibrary(
        tester,
        volumes: _OneDrive(volume(RemovableVolumeStatus.ejected)),
      );
      await openBackups(tester);

      expect(find.byKey(const Key('library_connect_usb')), findsOneWidget);
    });
  });

  group('preview', () {
    testWidgets('a card per track of the first bank: its name and length, '
        'and empty where nothing was recorded', (tester) async {
      await openLibrary(tester);

      Finder inCard(int channel, String text) => find.descendant(
        of: find.byKey(Key('library_track_$channel')),
        matching: find.text(text),
      );
      expect(inCard(0, 'TRACK 1'), findsOneWidget);
      expect(inCard(0, '2 ${l10n.stageBarsUnit(2)}'), findsOneWidget);
      expect(inCard(1, '4 ${l10n.stageBarsUnit(4)}'), findsOneWidget);
      expect(inCard(3, l10n.libraryTrackEmpty), findsOneWidget);
      expect(find.byKey(const Key('library_track_4')), findsNothing);
      expect(
        tester.getSize(find.byKey(const Key('library_track_0'))).height,
        220,
      );
    });

    testWidgets('a track in the second bank brings its row of cards', (
      tester,
    ) async {
      await openLibrary(tester);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('library_track_7')), findsOneWidget);
    });

    testWidgets('a track without bars shows seconds', (tester) async {
      await openLibrary(tester);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      expect(
        inPreview(find.text('1.5 ${l10n.librarySecondsUnit}')),
        findsOneWidget,
      );
    });

    testWidgets('a session without audio shows four empty cards', (
      tester,
    ) async {
      await openLibrary(tester);
      await tester.tap(row('s-new'));
      await tester.pumpAndSettle();

      expect(inPreview(find.text(l10n.libraryTrackEmpty)), findsNWidgets(4));
    });

    testWidgets('a session saved by a newer build shows the refusal', (
      tester,
    ) async {
      when(
        () => repository.readPreview('s-gig'),
      ).thenThrow(const SessionUnsupportedVersion(version: 99, supported: 11));
      await openLibrary(tester);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      expect(
        inPreview(find.text(l10n.sessionErrorUnsupportedVersion)),
        findsOneWidget,
      );
      expect(find.byKey(const Key('library_open_session')), findsNothing);
    });

    testWidgets('a session too old to convert says so', (tester) async {
      when(() => repository.readPreview('s-gig')).thenThrow(
        const SessionUnconvertible(version: 0, reason: 'older than 1'),
      );
      await openLibrary(tester);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      expect(
        inPreview(find.text(l10n.sessionErrorUnconvertible)),
        findsOneWidget,
      );
    });

    testWidgets('a session that does not decode says it cannot be read', (
      tester,
    ) async {
      when(() => repository.readPreview('s-gig'))
          .thenThrow(const FormatException('bad'));
      await openLibrary(tester);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      expect(
        inPreview(find.text(l10n.libraryPreviewUnreadable)),
        findsOneWidget,
      );
    });
  });

  group('search and folders', () {
    testWidgets('search filters by a case-insensitive substring', (
      tester,
    ) async {
      await openLibrary(tester);

      await tester.tap(find.byKey(const Key('library_search')));
      await tester.pumpAndSettle();
      await type(tester, 'NIGHT');

      expect(row('s-gig'), findsOneWidget);
      expect(row('s-cur'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const Key('library_search')),
          matching: find.text('NIGHT'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a search that hides every row says so', (tester) async {
      await openLibrary(tester);
      await tester.tap(find.byKey(const Key('library_search')));
      await tester.pumpAndSettle();
      await type(tester, 'zzz');

      expect(find.text(l10n.libraryNoMatches), findsOneWidget);
    });

    testWidgets('Unfiled is the root and a folder chip is that folder', (
      tester,
    ) async {
      await openLibrary(tester);

      await tester.tap(find.byKey(const Key('library_folder_unfiled')));
      await tester.pumpAndSettle();
      expect(row('s-cur'), findsOneWidget);
      expect(row('s-new'), findsOneWidget);
      expect(row('s-gig'), findsNothing);

      await tester.tap(find.byKey(const Key('library_folder_Gigs')));
      await tester.pumpAndSettle();
      expect(row('s-gig'), findsOneWidget);
      expect(row('s-cur'), findsNothing);

      await tester.tap(find.byKey(const Key('library_folder_all')));
      await tester.pumpAndSettle();
      expect(row('s-gig'), findsOneWidget);
      expect(row('s-cur'), findsOneWidget);
    });
  });

  group('Backups', () {
    testWidgets('with no drive says to connect one, and Back returns to the '
        'Library', (tester) async {
      await openLibrary(tester);
      await openBackups(tester);

      expect(find.byKey(const Key('library_connect_usb')), findsOneWidget);
      expect(find.text(l10n.libraryConnectUsb), findsOneWidget);
      expect(find.text(l10n.libraryConnectUsbBody), findsOneWidget);
      expect(row('s-cur'), findsNothing);

      await tester.tap(find.byKey(const Key('library_backups_back')));
      await tester.pumpAndSettle();
      expect(row('s-cur'), findsOneWidget);
    });
  });

  group('leaving', () {
    testWidgets('a footswitch press returns to Tracks', (tester) async {
      await openLibrary(tester);

      pedalEvents.add(const ButtonPressed(PedalButton.recPlay));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('library_page')), findsNothing);
      expect(find.text('stage'), findsOneWidget);
    });

    testWidgets('a footswitch press also closes the search keyboard', (
      tester,
    ) async {
      await openLibrary(tester);
      await tester.tap(find.byKey(const Key('library_search')));
      await tester.pumpAndSettle();

      pedalEvents.add(const ButtonPressed(PedalButton.clear));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('library_page')), findsNothing);
      expect(find.text('stage'), findsOneWidget);
    });

    testWidgets('Return to tracks returns to Tracks', (tester) async {
      await openLibrary(tester);
      await tester.tap(find.byKey(const Key('library_return_to_tracks')));
      await tester.pumpAndSettle();
      expect(find.text('stage'), findsOneWidget);
    });

    testWidgets('the close cross returns to Tracks', (tester) async {
      await openLibrary(tester);
      await tester.tap(find.byKey(const Key('library_close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library_page')), findsNothing);
      expect(find.text('stage'), findsOneWidget);
    });
  });

  group('manage', () {
    late StreamController<SessionState> states;

    setUp(() {
      states = StreamController<SessionState>.broadcast();
      when(session.save).thenAnswer((_) async {});
      when(() => session.saveAs(any())).thenAnswer((_) async {});
      when(() => session.duplicateSession(any(), any()))
          .thenAnswer((_) async {});
      when(() => session.renameSession(any(), any())).thenAnswer((_) async {});
      when(() => session.moveSession(any(), folder: any(named: 'folder')))
          .thenAnswer((_) async {});
      when(() => session.deleteSession(any())).thenAnswer((_) async {});
      when(() => session.createFolder(any())).thenAnswer((_) async {});
    });

    tearDown(() => states.close());

    SessionState current({
      SessionStatus status = SessionStatus.idle,
      SessionOutcome? outcome,
      SessionError? error,
      String currentId = 's-cur',
      List<SessionSummary>? sessions,
    }) => SessionState(
      status: status,
      outcome: outcome,
      error: error,
      currentSessionId: currentId,
      currentSessionName: currentId,
      sessions: sessions ?? _catalog,
      folders: const ['Gigs'],
    );

    Future<void> open(
      WidgetTester tester, {
      SessionState? state,
      bool lowInternalSpace = false,
    }) => openLibrary(
      tester,
      state: state ?? current(),
      states: states.stream,
      lowInternalSpace: lowInternalSpace,
    );

    /// Moves the mocked cubit to [next] the way a real action settles.
    Future<void> settle(SessionState next) async {
      states.add(next);
      await Future<void>.delayed(Duration.zero);
    }

    Future<void> manage(WidgetTester tester, {String? select}) async {
      if (select != null) {
        await tester.tap(row(select));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('library_more')));
      await tester.pumpAndSettle();
    }

    /// Selects [select], when given, and presses the selected session's
    /// [name] button (`rename`, `duplicate`, `delete`).
    Future<void> press(
      WidgetTester tester,
      String name, {
      String? select,
    }) async {
      if (select != null) {
        await tester.tap(row(select));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(Key('library_$name')));
      await tester.pumpAndSettle();
    }

    Future<void> choose(WidgetTester tester, String option) async {
      await tester.tap(find.byKey(Key('fx_option_$option')));
      await tester.pumpAndSettle();
    }

    testWidgets('More lists Save, Save as, Move, Hide from pedal, Back up '
        'and the backups; Delete is off on the open session', (tester) async {
      await open(tester);
      expect(
        tester
            .widget<LibraryButton>(find.byKey(const Key('library_delete')))
            .onTap,
        isNull,
      );
      await manage(tester);

      for (final option in [
        'save',
        'saveAs',
        'move',
        'pedal',
        'backUp',
        'backups',
      ]) {
        expect(find.byKey(Key('fx_option_$option')), findsOneWidget);
      }
      expect(find.text(l10n.libraryMoveToFolder), findsOneWidget);
    });

    testWidgets('Save writes the live rig back', (tester) async {
      await open(tester);
      await manage(tester);
      await choose(tester, 'save');
      verify(session.save).called(1);
    });

    testWidgets('Save as names a new session on the keyboard sheet', (
      tester,
    ) async {
      await open(tester);
      await manage(tester);
      await choose(tester, 'saveAs');

      expect(find.text(l10n.sessionNameHint), findsWidgets);
      await type(tester, 'Bridge');

      verify(() => session.saveAs('Bridge')).called(1);
      expect(find.byKey(const Key('console_rename_sheet')), findsNothing);
    });

    testWidgets('Save as on a taken name answers in the sheet and saves '
        'nothing', (tester) async {
      await open(tester);
      await manage(tester);
      await choose(tester, 'saveAs');
      await type(tester, 'Night set!');

      expect(find.text(l10n.sessionNameDuplicate('Night set')), findsOneWidget);
      expect(find.byKey(const Key('console_rename_sheet')), findsOneWidget);
      verifyNever(() => session.saveAs(any()));
    });

    testWidgets('a name the cubit refuses keeps the sheet open with the '
        'reason', (tester) async {
      when(() => session.saveAs(any())).thenAnswer(
        (_) => settle(
          current(
            status: SessionStatus.failure,
            error: SessionError.nameCollision,
          ),
        ),
      );
      await open(tester);
      await manage(tester);
      await choose(tester, 'saveAs');
      await type(tester, 'Raced');

      expect(find.text(l10n.sessionNameDuplicate('Raced')), findsOneWidget);
      expect(find.byKey(const Key('console_rename_sheet')), findsOneWidget);
    });

    testWidgets('a Save as that fails to write says so in the sheet, and '
        'that Internal is nearly full', (tester) async {
      when(() => session.saveAs(any())).thenAnswer(
        (_) => settle(
          current(
            status: SessionStatus.failure,
            error: SessionError.saveFailed,
          ),
        ),
      );
      await open(tester, lowInternalSpace: true);
      await manage(tester);
      await choose(tester, 'saveAs');
      await type(tester, 'Bridge');

      expect(
        find.descendant(
          of: find.byKey(const Key('console_rename_sheet')),
          matching: find.text(
            '${l10n.librarySaveFailed} ${l10n.storageLowInternal}',
          ),
        ),
        findsOneWidget,
      );
    });

    testWidgets('Duplicate copies the selected session under a new name', (
      tester,
    ) async {
      await open(tester);
      await press(tester, 'duplicate', select: 's-gig');
      await type(tester, 'Night set copy');

      verify(() => session.duplicateSession('s-gig', 'Night set copy'))
          .called(1);
    });

    testWidgets('Rename renames the selected session and may keep its own '
        'name', (tester) async {
      await open(tester);
      await press(tester, 'rename', select: 's-gig');
      await type(tester, 'Night set');

      verify(() => session.renameSession('s-gig', 'Night set')).called(1);
    });

    testWidgets('Move to folder moves into a folder, with where it is '
        'disabled', (tester) async {
      await open(tester);
      await manage(tester);
      await choose(tester, 'move');

      // Evening loop is Unfiled already.
      await tester.tap(find.byKey(const Key('fx_option_\u0000unfiled')));
      await tester.pumpAndSettle();
      verifyNever(
        () => session.moveSession(any(), folder: any(named: 'folder')),
      );

      await choose(tester, 'Gigs');
      verify(() => session.moveSession('s-cur', folder: 'Gigs')).called(1);
    });

    testWidgets('Move to Unfiled moves out of a folder', (tester) async {
      await open(tester);
      await manage(tester, select: 's-gig');
      await choose(tester, 'move');
      await choose(tester, '\u0000unfiled');

      verify(() => session.moveSession('s-gig')).called(1);
    });

    testWidgets('Move to a new folder creates it, then moves', (tester) async {
      await open(tester);
      await manage(tester);
      await choose(tester, 'move');
      await choose(tester, '\u0000new');
      await type(tester, 'Demos');

      verifyInOrder([
        () => session.createFolder('Demos'),
        () => session.moveSession('s-cur', folder: 'Demos'),
      ]);
    });

    testWidgets('Delete asks first, then deletes the selected session', (
      tester,
    ) async {
      await open(tester);
      await press(tester, 'delete', select: 's-gig');

      expect(
        find.text(l10n.sessionDeleteConfirmTitle('Night set')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('console_confirm_confirm')));
      await tester.pumpAndSettle();
      verify(() => session.deleteSession('s-gig')).called(1);
    });

    testWidgets('cancelling the delete question deletes nothing', (
      tester,
    ) async {
      await open(tester);
      await press(tester, 'delete', select: 's-gig');
      await tester.tap(find.byKey(const Key('console_confirm_cancel')));
      await tester.pumpAndSettle();
      verifyNever(() => session.deleteSession(any()));
    });

    testWidgets('Manage is there for a session whose preview cannot be read', (
      tester,
    ) async {
      when(() => repository.readPreview('s-gig'))
          .thenThrow(const FormatException('bad'));
      await open(tester);
      await press(tester, 'delete', select: 's-gig');
      await tester.tap(find.byKey(const Key('console_confirm_confirm')));
      await tester.pumpAndSettle();
      verify(() => session.deleteSession('s-gig')).called(1);
    });

    testWidgets('the buttons wait while an action runs', (tester) async {
      await open(tester, state: current(status: SessionStatus.working));
      await tester.tap(find.byKey(const Key('library_more')));
      await tester.tap(find.byKey(const Key('library_rename')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('fx_options_sheet')), findsNothing);
      expect(find.byKey(const Key('console_rename_sheet')), findsNothing);
    });

    testWidgets('a new folder whose name is taken answers in the sheet', (
      tester,
    ) async {
      await open(tester);
      await manage(tester);
      await choose(tester, 'move');
      await choose(tester, '\u0000new');
      await type(tester, 'Gigs');
      expect(find.text(l10n.libraryFolderNameTaken('Gigs')), findsOneWidget);
      verifyNever(() => session.createFolder(any()));
    });

    testWidgets('the chips are the catalog folders', (tester) async {
      await open(tester);
      expect(find.byKey(const Key('library_folder_Gigs')), findsOneWidget);
    });
  });

  group('pedal visibility (#1921)', () {
    setUp(() {
      when(() => session.setShownOnFace(any(), shown: any(named: 'shown')))
          .thenAnswer((_) async {});
    });

    SessionState withHidden(
      Set<SessionId> hidden, {
      SessionStatus status = SessionStatus.idle,
    }) => SessionState(
      status: status,
      currentSessionId: 's-cur',
      currentSessionName: 'Evening loop',
      sessions: _catalog,
      folders: const ['Gigs'],
      hiddenFromFace: hidden,
    );

    /// Selects [id] and opens More on it.
    Future<void> options(WidgetTester tester, String id) async {
      await tester.tap(row(id));
      await tester.pumpAndSettle();
      await openMore(tester);
    }

    testWidgets('More offers to hide a session that is on the pedal, and '
        'hides it', (tester) async {
      await openLibrary(tester);
      await options(tester, 's-gig');

      expect(
        find.descendant(
          of: find.byKey(const Key('fx_options_sheet')),
          matching: find.text('Night set'),
        ),
        findsOneWidget,
      );
      expect(find.text('Hide from pedal'), findsOneWidget);
      expect(find.text('Show on pedal'), findsNothing);
      await tester.tap(find.byKey(const Key('fx_option_pedal')));
      await tester.pumpAndSettle();

      verify(() => session.setShownOnFace('s-gig', shown: false)).called(1);
    });

    testWidgets('it offers to show a hidden session, and shows it', (
      tester,
    ) async {
      await openLibrary(tester, state: withHidden({'s-gig'}));
      await options(tester, 's-gig');

      expect(find.text('Show on pedal'), findsOneWidget);
      expect(find.text('Hide from pedal'), findsNothing);
      await tester.tap(find.byKey(const Key('fx_option_pedal')));
      await tester.pumpAndSettle();

      verify(() => session.setShownOnFace('s-gig', shown: true)).called(1);
    });

    testWidgets('Cancel changes nothing', (tester) async {
      await openLibrary(tester);
      await options(tester, 's-gig');
      await tester.tap(find.byKey(const Key('fx_options_cancel')));
      await tester.pumpAndSettle();

      verifyNever(
        () => session.setShownOnFace(any(), shown: any(named: 'shown')),
      );
    });

    testWidgets('More waits while a session action runs', (tester) async {
      await openLibrary(
        tester,
        state: withHidden(const {}, status: SessionStatus.working),
      );
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('library_more')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('fx_options_sheet')), findsNothing);
    });
  });

  group('after an action', () {
    late StreamController<SessionState> states;

    setUp(() => states = StreamController<SessionState>.broadcast());
    tearDown(() => states.close());

    testWidgets('a Save as selects the new current session', (tester) async {
      await openLibrary(tester, states: states.stream);
      states.add(
        SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.savedAs,
          currentSessionId: 's-gig',
          currentSessionName: 'Night set',
          sessions: _catalog,
        ),
      );
      await tester.pumpAndSettle();

      expect(inPreview(find.text('Night set')), findsOneWidget);
      expect(find.byKey(const Key('library_return_to_tracks')), findsOneWidget);
    });

    testWidgets('a deleted selection falls back to the open session', (
      tester,
    ) async {
      await openLibrary(tester, states: states.stream);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      states.add(
        SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.deleted,
          currentSessionId: 's-cur',
          sessions: [_catalog[0], _catalog[2]],
        ),
      );
      await tester.pumpAndSettle();

      expect(inPreview(find.text('Evening loop')), findsOneWidget);
    });

    testWidgets('with no open session a deleted selection clears the card', (
      tester,
    ) async {
      await openLibrary(
        tester,
        state: SessionState(sessions: _catalog),
        states: states.stream,
      );
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      states.add(
        SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.deleted,
          sessions: [_catalog[0]],
        ),
      );
      await tester.pumpAndSettle();

      expect(inPreview(find.text(l10n.libraryNoSelection)), findsOneWidget);
      expect(
        tester
            .element(find.byType(LibraryView))
            .read<LibraryCubit>()
            .state
            .selectedId,
        isNull,
      );
    });

    testWidgets('a rename re-reads the selected preview', (tester) async {
      await openLibrary(tester, states: states.stream);
      clearInteractions(repository);

      states.add(
        SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.renamed,
          currentSessionId: 's-cur',
          sessions: _catalog,
        ),
      );
      await tester.pumpAndSettle();

      verify(() => repository.readPreview('s-cur')).called(1);
    });
  });

  group('the 19/05 line', () {
    late StreamController<SessionState> states;

    setUp(() => states = StreamController<SessionState>.broadcast());
    tearDown(() => states.close());

    SessionState failed(
      SessionError error, {
      String? failedSessionId,
      String? takenName,
      int count = 1,
    }) => SessionState(
      status: SessionStatus.failure,
      error: error,
      takenName: takenName,
      failedSessionId: failedSessionId,
      currentSessionId: 's-cur',
      sessions: _catalog,
      failureCount: count,
    );

    /// Opens the Library, then fails an action taken on it.
    Future<void> failWith(
      WidgetTester tester,
      SessionError error, {
      String? failedSessionId,
      String? takenName,
    }) async {
      await openLibrary(tester, states: states.stream);
      states.add(
        failed(error, failedSessionId: failedSessionId, takenName: takenName),
      );
      await tester.pump();
      await tester.pump();
    }

    testWidgets('a failed save says nothing was changed, above the '
        "selected session's buttons", (tester) async {
      await failWith(tester, SessionError.saveFailed);

      expect(find.text(l10n.librarySaveFailed), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('library_preview')),
          matching: find.byKey(const Key('library_failure')),
        ),
        findsOneWidget,
      );
      expect(
        tester.getBottomLeft(find.byKey(const Key('library_failure'))).dy,
        lessThan(
          tester
              .getTopLeft(find.byKey(const Key('library_return_to_tracks')))
              .dy,
        ),
      );
    });

    testWidgets('a failed save says when Internal is nearly full, though '
        'nothing had read it before', (tester) async {
      await openLibrary(tester, states: states.stream, lowInternalSpace: true);
      states.add(failed(SessionError.saveFailed));
      await tester.pumpAndSettle();

      expect(
        find.text('${l10n.librarySaveFailed} ${l10n.storageLowInternal}'),
        findsOneWidget,
      );
    });

    testWidgets('another failure never names the storage', (tester) async {
      await openLibrary(tester, states: states.stream, lowInternalSpace: true);
      states.add(failed(SessionError.unknown));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('library_failure')), findsOneWidget);
      expect(find.textContaining(l10n.storageLowInternal), findsNothing);
    });

    testWidgets('the line shows with no session shown too', (tester) async {
      await openLibrary(tester, states: states.stream);
      await tester.tap(find.byKey(const Key('library_search')));
      await tester.pumpAndSettle();
      await type(tester, 'zzz');
      states.add(failed(SessionError.saveFailed));
      await tester.pump();
      await tester.pump();

      expect(inPreview(find.text(l10n.libraryNoSelection)), findsOneWidget);
      expect(find.text(l10n.librarySaveFailed), findsOneWidget);
    });

    testWidgets('an Open stopped by an unfinished take says so on the line, '
        'not on the target', (tester) async {
      await failWith(
        tester,
        SessionError.captureInProgress,
        failedSessionId: 's-gig',
      );
      expect(find.text(l10n.libraryTakeStillRunning), findsOneWidget);
      expect(find.byKey(const Key('library_open_refused')), findsNothing);
    });

    testWidgets('a refused delete has its own words', (tester) async {
      await failWith(tester, SessionError.currentSessionProtected);
      expect(find.text(l10n.libraryDeleteCurrentRefused), findsOneWidget);
    });

    testWidgets('a folder that still holds sessions says so', (tester) async {
      await failWith(tester, SessionError.folderNotEmpty);
      expect(find.text(l10n.libraryFolderNotEmpty), findsOneWidget);
    });

    testWidgets('a name another session has says which', (tester) async {
      await failWith(
        tester,
        SessionError.nameCollision,
        takenName: 'Night set',
      );
      expect(find.text(l10n.sessionNameDuplicate('Night set')), findsOneWidget);
    });

    testWidgets("a folder's taken name says which", (tester) async {
      await failWith(
        tester,
        SessionError.folderNameCollision,
        takenName: 'Gigs',
      );
      expect(find.text(l10n.libraryFolderNameTaken('Gigs')), findsOneWidget);
    });

    testWidgets('a session whose layers do not read says so on its card', (
      tester,
    ) async {
      await failWith(
        tester,
        SessionError.corruptLayers,
        failedSessionId: 's-cur',
      );
      expect(
        inPreview(
          find.text(
            l10n.sessionLayersUnreadable(
              _catalog.firstWhere((s) => s.id == 's-cur').name,
            ),
          ),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('library_failure')), findsNothing);
    });

    testWidgets('any other failed action says it did not work', (tester) async {
      await failWith(tester, SessionError.unknown);
      expect(find.text(l10n.libraryActionFailed), findsOneWidget);
    });

    testWidgets("Ed's setup refused at the start says why on the line", (
      tester,
    ) async {
      await failWith(tester, SessionError.templateDoesNotFit);
      expect(find.text(l10n.sessionTemplateDoesNotFit), findsOneWidget);
      // A refusal starts no loop: the Library stays.
      expect(find.byKey(const Key('library_page')), findsOneWidget);
    });

    testWidgets("Ed's setup refused at the start says why on the line", (
      tester,
    ) async {
      await failWith(tester, SessionError.templateInputsChanged);
      expect(find.text(l10n.sessionTemplateInputsChanged), findsOneWidget);
      // A refusal starts no loop: the Library stays.
      expect(find.byKey(const Key('library_page')), findsOneWidget);
    });

    testWidgets('an Open refused for any reason stays off the line', (
      tester,
    ) async {
      await failWith(tester, SessionError.unknown, failedSessionId: 's-gig');
      expect(find.byKey(const Key('library_failure')), findsNothing);
    });

    testWidgets('an open refusal stays on the preview card, not the line', (
      tester,
    ) async {
      await failWith(
        tester,
        SessionError.unsupportedVersion,
        failedSessionId: 's-gig',
      );
      expect(find.byKey(const Key('library_failure')), findsNothing);
    });

    testWidgets('a failure from before the Library opened is not shown', (
      tester,
    ) async {
      await openLibrary(tester, state: failed(SessionError.saveFailed));
      expect(find.byKey(const Key('library_failure')), findsNothing);
    });

    testWidgets('a failure from before the Library opened stays hidden '
        'through the refresh on open, and a new one shows', (tester) async {
      await openLibrary(
        tester,
        state: failed(SessionError.saveFailed),
        states: states.stream,
      );
      // The page's own refresh re-lists and keeps the result as it was.
      states.add(failed(SessionError.saveFailed).copyWith(sessions: _catalog));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('library_failure')), findsNothing);

      states.add(failed(SessionError.unknown, count: 2));
      await tester.pump();
      await tester.pump();
      expect(find.text(l10n.libraryActionFailed), findsOneWidget);
    });

    test('a failure with no classified error says nothing', () {
      expect(
        libraryFailureOf(const SessionState(status: SessionStatus.failure)),
        isNull,
      );
    });

    testWidgets('another failure goes once another row is selected', (
      tester,
    ) async {
      await failWith(tester, SessionError.unknown);
      expect(find.byKey(const Key('library_failure')), findsOneWidget);

      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('library_failure')), findsNothing);
    });

    testWidgets('a failed save stays through a selection', (tester) async {
      await failWith(tester, SessionError.saveFailed);

      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      expect(find.text(l10n.librarySaveFailed), findsOneWidget);
    });
  });

  group('Open asks before it stops playback (D8)', () {
    LooperState withTrack(TrackState state) => LooperState(
      transport: const TransportState(deviceRunning: true),
      tracks: [
        Track(state: state, lengthFrames: 48000),
        for (var c = 1; c < 8; c++) Track(channel: c),
      ],
    );

    Future<void> tapOpen(WidgetTester tester, LooperState looperState) async {
      await openLibrary(tester, looperState: looperState);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('library_open_session')));
      await tester.pumpAndSettle();
    }

    for (final state in [TrackState.playing, TrackState.recording]) {
      testWidgets('a ${state.name} track is asked about first', (tester) async {
        await tapOpen(tester, withTrack(state));

        expect(
          find.text(l10n.libraryOpenInterruptTitle('Night set')),
          findsOneWidget,
        );
        verifyNever(() => session.open(any()));

        await tester.tap(find.byKey(const Key('console_confirm_confirm')));
        await tester.pumpAndSettle();
        verify(() => session.open('s-gig')).called(1);
      });
    }

    testWidgets('a session repaired while a track started is asked about '
        'first (SEG-58)', (tester) async {
      when(
        () => repository.findCopies(
          any(),
          backups: any(named: 'backups'),
          stopped: any(named: 'stopped'),
        ),
      ).thenAnswer((_) async => const [internalCopy]);
      when(
        () => repository.repairAudio(
          any(),
          any(),
          stopped: any(named: 'stopped'),
        ),
      ).thenAnswer((_) async {});
      final states = StreamController<SessionState>();
      addTearDown(states.close);
      await openLibrary(
        tester,
        states: states.stream,
        looperState: withTrack(TrackState.playing),
      );
      states.add(
        SessionState(
          status: SessionStatus.failure,
          failureCount: 1,
          error: SessionError.audioDamaged,
          audioToRepair: [repairRecordings.first],
          failedSessionId: 's-gig',
          currentSessionId: 's-cur',
          sessions: _catalog,
        ),
      );
      await tester.pumpAndSettle();
      for (final key in ['find_0', 'use_0', 'open']) {
        await tester.tap(find.byKey(Key('session_repair_$key')));
        await tester.pumpAndSettle();
      }
      verifyNever(() => session.open(any()));
      await tester.tap(find.byKey(const Key('console_confirm_confirm')));
      await tester.pumpAndSettle();
      verify(() => session.open('s-gig')).called(1);
    });

    for (final confirmed in [true, false]) {
      testWidgets('a session made without the lost recordings is '
          '${confirmed ? 'opened' : 'deleted when it is not opened'} '
          '(SEG-58)', (tester) async {
        const SessionCopy copy = (id: 's-copy', conversion: null);
        when(
          () => repository.findCopies(
            any(),
            backups: any(named: 'backups'),
            stopped: any(named: 'stopped'),
          ),
        ).thenAnswer((_) async => const []);
        when(() => repository.withoutAudio(any(), any())).thenAnswer(
          (_) async => const SessionWithoutAudio(empty: [1], less: []),
        );
        when(
          () => repository.copyWithoutAudio(
            any(),
            recordings: any(named: 'recordings'),
            copies: any(named: 'copies'),
            liveSettings: any(named: 'liveSettings'),
            stopped: any(named: 'stopped'),
          ),
        ).thenAnswer((_) async => copy);
        when(() => session.openCopy(any())).thenAnswer((_) async {});
        when(() => session.discardCopy(any())).thenAnswer((_) async {});
        final states = StreamController<SessionState>();
        addTearDown(states.close);
        await openLibrary(
          tester,
          states: states.stream,
          looperState: withTrack(TrackState.playing),
        );
        states.add(
          SessionState(
            status: SessionStatus.failure,
            failureCount: 1,
            error: SessionError.audioDamaged,
            audioToRepair: repairRecordings,
            failedSessionId: 's-gig',
            currentSessionId: 's-cur',
            sessions: _catalog,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('session_repair_open')));
        await tester.pumpAndSettle();
        verifyNever(() => session.openCopy(any()));

        await tester.tap(
          find.byKey(
            Key('console_confirm_${confirmed ? 'confirm' : 'cancel'}'),
          ),
        );
        await tester.pumpAndSettle();
        verifyNever(() => session.open(any()));
        if (confirmed) {
          verify(() => session.openCopy(copy)).called(1);
          verifyNever(() => session.discardCopy(any()));
        } else {
          verify(() => session.discardCopy('s-copy')).called(1);
          verifyNever(() => session.openCopy(any()));
        }
      });
    }

    for (final (what, armed) in const [
      ('armed to record', Track(pending: true)),
      ('waiting on Count-in', Track(pendingLaunch: PendingLaunchAction.record)),
      (
        'waiting to start',
        Track(
          state: TrackState.stopped,
          wait: TrackWait.start,
          lengthFrames: 48000,
        ),
      ),
    ]) {
      testWidgets('a track $what is asked about first (review D-1)', (
        tester,
      ) async {
        await tapOpen(
          tester,
          LooperState(
            transport: const TransportState(deviceRunning: true),
            tracks: [
              armed,
              for (var c = 1; c < 8; c++) Track(channel: c),
            ],
          ),
        );

        expect(
          find.text(l10n.libraryOpenInterruptTitle('Night set')),
          findsOneWidget,
        );
        verifyNever(() => session.open(any()));
      });
    }

    testWidgets('Cancel changes nothing', (tester) async {
      await tapOpen(tester, withTrack(TrackState.playing));
      await tester.tap(find.byKey(const Key('console_confirm_cancel')));
      await tester.pumpAndSettle();
      verifyNever(() => session.open(any()));
    });

    testWidgets('stopped tracks on a running device are not asked about', (
      tester,
    ) async {
      await tapOpen(tester, withTrack(TrackState.stopped));

      expect(
        find.text(l10n.libraryOpenInterruptTitle('Night set')),
        findsNothing,
      );
      verify(() => session.open('s-gig')).called(1);
    });
  });

  group('a failed preservation', () {
    testWidgets('shows the 19/05 line, not a refusal on the target', (
      tester,
    ) async {
      final states = StreamController<SessionState>.broadcast();
      addTearDown(states.close);
      await openLibrary(tester, states: states.stream);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();

      states.add(
        SessionState(
          status: SessionStatus.failure,
          error: SessionError.saveFailed,
          failedSessionId: 's-gig',
          currentSessionId: 's-cur',
          sessions: _catalog,
          // A new failure, not the one the page opened onto.
          failureCount: 1,
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text(l10n.librarySaveFailed), findsOneWidget);
      expect(find.byKey(const Key('library_open_refused')), findsNothing);
    });
  });

  group('New session (19/02)', () {
    Future<void> tapNewLoop(
      WidgetTester tester, {
      SessionState? state,
      Stream<SessionState> states = const Stream.empty(),
      LooperState looperState = const LooperState(),
      List<String>? trackNames,
      AssetBundle? assets,
    }) async {
      when(() => session.newLoop(template: any(named: 'template')))
          .thenAnswer((_) async {});
      await openLibrary(
        tester,
        state: state,
        states: states,
        looperState: looperState,
        trackNames: trackNames,
        assets: assets,
      );
      await tester.tap(find.byKey(const Key('library_new_loop')));
      await tester.pumpAndSettle();
    }

    testWidgets('always asks, naming the session that stays and offering '
        'to keep the setup', (tester) async {
      await tapNewLoop(
        tester,
        looperState: LooperState(
          tracks: [
            const Track(state: TrackState.stopped, lengthFrames: 48000),
            for (var c = 1; c < 8; c++)
              Track(
                channel: c,
                state: c == 2 ? TrackState.stopped : TrackState.empty,
                lengthFrames: c == 2 ? 48000 : 0,
              ),
          ],
        ),
      );

      expect(find.byKey(const Key('new_loop_sheet')), findsOneWidget);
      expect(
        find.text(l10n.libraryNewLoopStays('Evening loop'), findRichText: true),
        findsOneWidget,
      );
      expect(find.text(l10n.libraryNewLoopKeeps), findsOneWidget);
      verifyNever(() => session.newLoop(template: any(named: 'template')));
    });

    testWidgets('a session with no name yet is the current session', (
      tester,
    ) async {
      await tapNewLoop(tester, state: SessionState(sessions: _catalog));

      expect(find.text(l10n.libraryNewLoopStaysUnnamed), findsOneWidget);
    });

    testWidgets('Cancel changes nothing', (tester) async {
      await tapNewLoop(tester);

      await tester.tap(find.byKey(const Key('new_loop_cancel')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('new_loop_sheet')), findsNothing);
      expect(find.byKey(const Key('library_page')), findsOneWidget);
      verifyNever(() => session.newLoop(template: any(named: 'template')));
    });

    testWidgets('Start new session starts it', (tester) async {
      await tapNewLoop(tester);

      await tester.tap(find.byKey(const Key('new_loop_start')));
      await tester.pumpAndSettle();

      verify(() => session.newLoop()).called(1);
    });

    group('Start with (#1513, 19/07)', () {
      bool selected(WidgetTester tester, String key) =>
          tester.widget<NewLoopStartCard>(find.byKey(Key(key))).selected;

      Future<void> chooseEds(WidgetTester tester) async {
        await tester.tap(find.byKey(const Key('new_loop_template_eds')));
        await tester.pumpAndSettle();
      }

      testWidgets('opens on Empty tracks, the plain New session', (
        tester,
      ) async {
        await tapNewLoop(tester);

        expect(selected(tester, 'new_loop_template_empty'), isTrue);
        expect(selected(tester, 'new_loop_template_eds'), isFalse);
        expect(find.text(l10n.libraryNewLoopEmptySummary), findsOneWidget);
        expect(find.byKey(const Key('new_loop_names')), findsNothing);
      });

      testWidgets("Ed's setup says what it does, outlines tracks 1 to 4, "
          'and starts with its template', (tester) async {
        await tapNewLoop(tester);

        await chooseEds(tester);

        expect(selected(tester, 'new_loop_template_eds'), isTrue);
        expect(find.text(l10n.libraryNewLoopEdsSummary), findsOneWidget);
        expect(find.byKey(const Key('new_loop_tick')), findsOneWidget);
        // It replaces no custom name, so it says nothing of names.
        expect(find.byKey(const Key('new_loop_names')), findsNothing);

        await tester.tap(find.byKey(const Key('new_loop_start')));
        await tester.pumpAndSettle();

        final template =
            verify(
                  () =>
                      session.newLoop(template: captureAny(named: 'template')),
                ).captured.single
                as NewLoopTemplate;
        expect(template.names, {0: 'Guitar', 1: 'Boom', 2: 'RC20', 3: 'Vox'});
        expect(template.trackChains.keys, [0, 1, 2, 3]);
        expect(template.trackInputs, {
          0: [0],
          1: [0],
          2: [0, 1],
          3: [1],
        });
      });

      Finder cell(String row, int input) => find.descendant(
        of: find.byKey(Key('new_loop_input_$row')),
        matching: find.byKey(
          ValueKey<(String, Object)>(('edit_choice', input)),
        ),
      );

      Future<NewLoopTemplate> start(WidgetTester tester) async {
        await tester.tap(find.byKey(const Key('new_loop_start')));
        await tester.pumpAndSettle();
        return verify(
              () => session.newLoop(template: captureAny(named: 'template')),
            ).captured.single
            as NewLoopTemplate;
      }

      testWidgets('the guitar and the mic can be moved to other inputs '
          '(SEG-280)', (tester) async {
        interface(3);
        when(() => inputs.state)
            .thenReturn(const InputsState(names: {0: 'Vocal mic'}));
        await tapNewLoop(tester);
        await chooseEds(tester);
        expect(find.text('Vocal mic'), findsNWidgets(2));

        await tester.tap(cell('guitar', 2));
        await tester.pumpAndSettle();
        await tester.tap(cell('mic', 1));
        await tester.pumpAndSettle();

        expect((await start(tester)).trackInputs, {
          0: [2],
          1: [2],
          2: [2, 1],
          3: [1],
        });
      });

      testWidgets('with more inputs than fit, a row opens on the chosen one', (
        tester,
      ) async {
        interface(8);
        when(() => inputs.state)
            .thenReturn(const InputsState(names: {7: 'Vocal mic'}));
        await tapNewLoop(tester);
        await chooseEds(tester);

        final row = tester.getRect(find.byKey(const Key('new_loop_input_mic')));
        final chosen = tester.getRect(cell('mic', 7));
        expect(chosen.right, lessThanOrEqualTo(row.right + 0.5));
        expect(tester.takeException(), isNull);
      });

      testWidgets('one input is said, with nothing to pick', (tester) async {
        interface(1);
        await tapNewLoop(tester);
        await chooseEds(tester);

        expect(find.byKey(const Key('new_loop_input_guitar')), findsNothing);
        expect(
          find.text(l10n.libraryNewLoopEdsOneInput('Input 1')),
          findsOneWidget,
        );
        expect((await start(tester)).trackInputs[2], [0]);
      });

      testWidgets('with no interface it says the inputs stay, and starts', (
        tester,
      ) async {
        interface(0);
        await tapNewLoop(tester);
        await chooseEds(tester);

        expect(find.text(l10n.libraryNewLoopEdsNoInputs), findsOneWidget);
        expect((await start(tester)).trackInputs, isEmpty);
      });

      testWidgets('names the custom track names it replaces', (tester) async {
        await tapNewLoop(
          tester,
          trackNames: [
            'Lead',
            'Keys',
            'TRACK 3',
            'Vox',
            for (var c = 4; c < 8; c++) 'Pad $c',
          ],
        );

        await chooseEds(tester);

        expect(
          find.text(l10n.libraryNewLoopNamesReplaced('Lead', 'Keys')),
          findsOneWidget,
        );
      });

      testWidgets('one custom name is named on its own', (tester) async {
        await tapNewLoop(
          tester,
          trackNames: [
            'TRACK 1',
            'Bass',
            for (var c = 2; c < 8; c++) 'TRACK ${c + 1}',
          ],
        );

        await chooseEds(tester);

        expect(
          find.text(l10n.libraryNewLoopNameReplaced('Bass')),
          findsOneWidget,
        );
      });

      testWidgets('waits for its sounds before it can start', (tester) async {
        await tapNewLoop(tester, assets: _PresetsNeverRead());

        await tester.tap(find.byKey(const Key('new_loop_template_eds')));
        await tester.pump();

        expect(find.text(l10n.libraryNewLoopEdsLoading), findsOneWidget);
        await tester.tap(find.byKey(const Key('new_loop_start')));
        await tester.pump();
        expect(find.byKey(const Key('new_loop_sheet')), findsOneWidget);
        verifyNever(() => session.newLoop(template: any(named: 'template')));
      });

      testWidgets('over the effects budget it says so and cannot start, '
          'while Empty tracks still can', (tester) async {
        when(() => looperRepository.fxRoomNs).thenReturn(0);
        await tapNewLoop(tester);

        await chooseEds(tester);

        expect(find.text(l10n.libraryNewLoopEdsOverBudget), findsOneWidget);
        await tester.tap(find.byKey(const Key('new_loop_start')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('new_loop_sheet')), findsOneWidget);
        verifyNever(() => session.newLoop(template: any(named: 'template')));

        await tester.tap(find.byKey(const Key('new_loop_template_empty')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('new_loop_start')));
        await tester.pumpAndSettle();
        verify(() => session.newLoop()).called(1);
      });

      testWidgets('Cancel after choosing it changes nothing', (tester) async {
        await tapNewLoop(tester);
        await chooseEds(tester);

        await tester.tap(find.byKey(const Key('new_loop_cancel')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('new_loop_sheet')), findsNothing);
        verifyNever(() => session.newLoop(template: any(named: 'template')));
      });

      for (final locale in const [Locale('en'), Locale('es')]) {
        testWidgets('the sheet keeps one size whatever is chosen and said '
            '(${locale.languageCode})', (tester) async {
          tester.platformDispatcher.localesTestValue = [locale];
          addTearDown(tester.platformDispatcher.clearLocalesTestValue);
          when(() => looperRepository.fxRoomNs).thenReturn(0);
          await tapNewLoop(
            tester,
            trackNames: [
              'Lead guitar',
              'Keys and pads',
              'Backing vocals',
              'Percussion',
              for (var c = 4; c < 8; c++) 'TRACK ${c + 1}',
            ],
          );
          Size sheet() =>
              tester.getSize(find.byKey(const Key('new_loop_sheet')));
          final empty = sheet();

          await chooseEds(tester);
          // Over the budget, with four replaced names: the longest lines.
          expect(find.byKey(const Key('new_loop_summary')), findsOneWidget);
          expect(sheet(), empty);

          await tester.tap(find.byKey(const Key('new_loop_keep')));
          await tester.pumpAndSettle();
          // Ready, with the names and the rows of inputs.
          expect(find.byKey(const Key('new_loop_input_mic')), findsOneWidget);
          expect(sheet(), empty);

          await tester.tap(find.byKey(const Key('new_loop_template_empty')));
          await tester.pumpAndSettle();
          expect(sheet(), empty);
          expect(tester.takeException(), isNull);
        });
      }

      testWidgets("without the setup, Ed's setup over the budget can start, "
          'and the new session drops the effects and tempo', (tester) async {
        when(
          () => session.newLoop(
            template: any(named: 'template'),
            keepSetup: any(named: 'keepSetup'),
          ),
        ).thenAnswer((_) async {});
        when(() => looperRepository.fxRoomNs).thenReturn(0);
        await tapNewLoop(tester);
        await chooseEds(tester);
        expect(find.text(l10n.libraryNewLoopEdsOverBudget), findsOneWidget);

        await tester.tap(find.byKey(const Key('new_loop_keep')));
        await tester.pumpAndSettle();
        expect(find.text(l10n.libraryNewLoopEdsOverBudget), findsNothing);
        await tester.tap(find.byKey(const Key('new_loop_start')));
        await tester.pumpAndSettle();

        verify(
          () => session.newLoop(
            template: any(named: 'template', that: isNotNull),
            keepSetup: false,
          ),
        ).called(1);
      });
    });

    testWidgets('a started new session is played on the stage (19/06)', (
      tester,
    ) async {
      final states = StreamController<SessionState>.broadcast();
      addTearDown(states.close);
      await tapNewLoop(tester, states: states.stream);
      await tester.tap(find.byKey(const Key('new_loop_start')));
      await tester.pumpAndSettle();

      states
        ..add(
          SessionState(
            status: SessionStatus.working,
            currentSessionId: 's-cur',
            currentSessionName: 'Evening loop',
            sessions: _catalog,
          ),
        )
        ..add(
          SessionState(
            status: SessionStatus.success,
            outcome: SessionOutcome.newLoop,
            currentSessionId: 's-new',
            currentSessionName: 'New session 2',
            sessions: _catalog,
          ),
        );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('library_page')), findsNothing);
      expect(find.text('stage'), findsOneWidget);
    });

    testWidgets(
      'a new session that could not be saved yet is on the stage too, '
      'which says so',
      (tester) async {
        final states = StreamController<SessionState>.broadcast();
        addTearDown(states.close);
        await tapNewLoop(tester, states: states.stream);
        await tester.tap(find.byKey(const Key('new_loop_start')));
        await tester.pumpAndSettle();

        states.add(
          SessionState(
            status: SessionStatus.failure,
            error: SessionError.newLoopNotSaved,
            currentSessionId: 's-new',
            currentSessionName: 'New session 2',
            sessions: _catalog,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('library_page')), findsNothing);
      },
    );

    testWidgets('an Open stays in the Library', (tester) async {
      final states = StreamController<SessionState>.broadcast();
      addTearDown(states.close);
      await openLibrary(tester, states: states.stream);

      states
        ..add(
          SessionState(
            status: SessionStatus.working,
            currentSessionId: 's-cur',
            sessions: _catalog,
          ),
        )
        ..add(
          SessionState(
            status: SessionStatus.success,
            outcome: SessionOutcome.loaded,
            currentSessionId: 's-gig',
            currentSessionName: 'Night set',
            sessions: _catalog,
          ),
        );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('library_page')), findsOneWidget);
    });
  });

  group('Listen (plan D10)', () {
    Finder listenButton() => find.byKey(const Key('library_listen'));

    String labelOf(WidgetTester tester) =>
        tester.widget<LibraryButton>(listenButton()).label;

    Future<void> listen(WidgetTester tester) async {
      await tester.tap(listenButton());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
    }

    testWidgets('plays the selected preview, shows Stop and its progress', (
      tester,
    ) async {
      await openLibrary(tester);
      expect(labelOf(tester), l10n.libraryListen);

      await listen(tester);

      verify(
        () => repository.startAudition(
          's-cur',
          stillWanted: any(named: 'stillWanted'),
        ),
      ).called(1);
      expect(labelOf(tester), l10n.libraryListenStop);
      expect(find.text(l10n.libraryListenProgress('0:02', '0:10')), findsOne);
      expect(find.byKey(const Key('library_listen_truncated')), findsNothing);

      await tester.tap(listenButton());
      await tester.pump();
      verify(() => repository.stopAudition()).called(1);
      expect(labelOf(tester), l10n.libraryListen);
    });

    testWidgets('a preview longer than two minutes says it plays the first '
        'two', (tester) async {
      when(
        () => repository.startAudition(
          any(),
          stillWanted: any(named: 'stillWanted'),
        ),
      ).thenAnswer(
        (_) async => const AuditionStart(
          result: EngineResult.ok,
          frames: 5760000,
          rate: 48000,
          truncated: true,
        ),
      );
      await openLibrary(tester);
      await listen(tester);

      expect(find.text(l10n.libraryListenTruncated), findsOneWidget);
    });

    testWidgets('a refusal says why', (tester) async {
      when(
        () => repository.startAudition(
          any(),
          stillWanted: any(named: 'stillWanted'),
        ),
      ).thenAnswer(
        (_) async => const AuditionStart(result: EngineResult.notRunning),
      );
      await openLibrary(tester);
      await listen(tester);

      expect(find.text(l10n.libraryListenNoDevice), findsOneWidget);
      expect(labelOf(tester), l10n.libraryListen);
      // Nothing to play it with: red, not a warning (#1562).
      expect(
        tester
            .widget<LibraryRefusalLine>(
              find.byKey(const Key('library_listen_refused')),
            )
            .failed,
        isTrue,
      );
    });

    testWidgets('Open stops it first', (tester) async {
      await openLibrary(tester);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();
      await listen(tester);

      await tester.tap(find.byKey(const Key('library_open_session')));
      await tester.pump();

      verifyInOrder([
        () => repository.stopAudition(),
        () => session.open('s-gig'),
      ]);
    });

    testWidgets('New session stops it', (tester) async {
      when(() => session.newLoop(template: any(named: 'template')))
          .thenAnswer((_) async {});
      await openLibrary(tester);
      await listen(tester);

      await tester.tap(find.byKey(const Key('library_new_loop')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('new_loop_start')));
      await tester.pump();

      verifyInOrder([() => repository.stopAudition(), () => session.newLoop()]);
    });

    testWidgets('a track that starts recording stops it', (tester) async {
      final states = StreamController<LooperState>.broadcast();
      addTearDown(states.close);
      await openLibrary(tester, looperStates: states.stream);
      await listen(tester);

      states.add(
        LooperState(
          tracks: [
            const Track(state: TrackState.recording),
            for (var c = 1; c < 8; c++) Track(channel: c),
          ],
        ),
      );
      await tester.pump();
      await tester.pump();

      verify(() => repository.stopAudition()).called(1);
      expect(labelOf(tester), l10n.libraryListen);
    });

    testWidgets('a second track entering recording stops it too', (
      tester,
    ) async {
      final states = StreamController<LooperState>.broadcast();
      addTearDown(states.close);
      LooperState rig({required bool second}) => LooperState(
        tracks: [
          const Track(state: TrackState.recording),
          Track(
            channel: 1,
            state: second ? TrackState.recording : TrackState.empty,
          ),
          for (var c = 2; c < 8; c++) Track(channel: c),
        ],
      );
      await openLibrary(
        tester,
        looperState: rig(second: false),
        looperStates: states.stream,
      );
      await listen(tester);

      states.add(rig(second: true));
      await tester.pump();
      await tester.pump();

      verify(() => repository.stopAudition()).called(1);
    });

    testWidgets("Listen carries the pen's glyph, and a session without a "
        'mixdown offers none', (tester) async {
      await openLibrary(tester);
      expect(
        find.descendant(
          of: listenButton(),
          matching: find.byIcon(LucideIcons.play),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('library_row_s-new')));
      await tester.pumpAndSettle();
      expect(listenButton(), findsNothing);
    });
  });

  group('trackStartedCapturing', () {
    test('fires for any track that starts capturing, and only then', () {
      LooperState rig(List<TrackState> states) => LooperState(
        tracks: [
          for (final (c, s) in states.indexed) Track(channel: c, state: s),
        ],
      );
      const rec = TrackState.recording;
      const empty = TrackState.empty;
      expect(trackStartedCapturing(rig([empty]), rig([rec])), isTrue);
      expect(trackStartedCapturing(rig([rec, empty]), rig([rec, rec])), isTrue);
      expect(trackStartedCapturing(rig([rec]), rig([rec])), isFalse);
      expect(trackStartedCapturing(rig([rec]), rig([empty])), isFalse);
      expect(trackStartedCapturing(rig([]), rig([rec])), isTrue);
    });
  });

  group('track cards', () {
    testWidgets("a card's level is the mean of its peaks", (tester) async {
      when(() => repository.readPeaks(any(), any())).thenAnswer((call) async {
        final track = call.positionalArguments[1] as SessionPreviewTrack;
        return track.channel == 1 ? Float32List.fromList([0.25, 0.75]) : null;
      });
      await openLibrary(tester);

      final level = find.descendant(
        of: find.byKey(const Key('library_track_1')),
        matching: find.byKey(const Key('library_track_level')),
      );
      expect(tester.widget<FractionallySizedBox>(level).heightFactor, 0.5);
    });

    testWidgets('a track whose peaks could not be read shows no level', (
      tester,
    ) async {
      await openLibrary(tester);

      final level = find.descendant(
        of: find.byKey(const Key('library_track_0')),
        matching: find.byKey(const Key('library_track_level')),
      );
      expect(tester.widget<FractionallySizedBox>(level).heightFactor, 0);
    });
  });

  group('folders', () {
    late StreamController<SessionState> states;

    setUp(() {
      states = StreamController<SessionState>.broadcast();
      when(() => session.deleteFolder(any())).thenAnswer((_) async {});
      when(() => session.renameFolder(any(), any())).thenAnswer((_) async {});
    });
    tearDown(() => states.close());

    SessionState withFolders(
      List<String> folders, {
      List<SessionSummary>? sessions,
    }) => SessionState(
      currentSessionId: 's-cur',
      currentSessionName: 'Evening loop',
      sessions: sessions ?? _catalog,
      folders: folders,
    );

    Future<void> longPressChip(WidgetTester tester, String folder) async {
      await tester.longPress(find.byKey(Key('library_folder_$folder')));
      await tester.pumpAndSettle();
    }

    testWidgets('a folder holding a session can be renamed, not deleted', (
      tester,
    ) async {
      await openLibrary(tester, state: withFolders(const ['Gigs']));
      await longPressChip(tester, 'Gigs');

      await tester.tap(find.byKey(const Key('fx_option_delete')));
      await tester.pumpAndSettle();
      verifyNever(() => session.deleteFolder(any()));

      await tester.tap(find.byKey(const Key('fx_option_rename')));
      await tester.pumpAndSettle();
      await type(tester, 'Shows');
      verify(() => session.renameFolder('Gigs', 'Shows')).called(1);
    });

    testWidgets('an empty folder is deleted after asking', (tester) async {
      await openLibrary(tester, state: withFolders(const ['Gigs', 'Spare']));
      await longPressChip(tester, 'Spare');
      await tester.tap(find.byKey(const Key('fx_option_delete')));
      await tester.pumpAndSettle();

      expect(find.text(l10n.libraryDeleteFolderTitle('Spare')), findsOneWidget);
      await tester.tap(find.byKey(const Key('console_confirm_confirm')));
      await tester.pumpAndSettle();
      verify(() => session.deleteFolder('Spare')).called(1);
    });

    testWidgets('All and Unfiled have no options', (tester) async {
      await openLibrary(tester, state: withFolders(const ['Gigs']));
      await longPressChip(tester, 'unfiled');
      expect(find.byKey(const Key('fx_options_sheet')), findsNothing);
    });

    testWidgets('a folder name shaped like an id is answered in the sheet', (
      tester,
    ) async {
      when(() => session.createFolder(any())).thenAnswer((_) async {});
      await openLibrary(tester, state: withFolders(const ['Gigs']));
      await openMore(tester);
      await tester.tap(find.byKey(const Key('fx_option_move')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('fx_option_\u0000new')));
      await tester.pumpAndSettle();
      await type(tester, 's-20261006-120000');

      expect(find.text(l10n.sessionNameInvalid), findsOneWidget);
      verifyNever(() => session.createFolder(any()));
    });

    testWidgets('a chip whose folder went away puts All down', (tester) async {
      await openLibrary(
        tester,
        state: withFolders(const ['Gigs']),
        states: states.stream,
      );
      await tester.tap(find.byKey(const Key('library_folder_Gigs')));
      await tester.pumpAndSettle();
      expect(row('s-cur'), findsNothing);

      states.add(
        SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.folderRenamed,
          currentSessionId: 's-cur',
          sessions: _catalog,
          folders: const ['Shows'],
        ),
      );
      await tester.pumpAndSettle();

      expect(row('s-cur'), findsOneWidget);
    });
  });

  group('More on another session', () {
    testWidgets('its Save rows name the open session they save', (
      tester,
    ) async {
      when(session.save).thenAnswer((_) async {});
      await openLibrary(tester);
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('library_more')));
      await tester.pumpAndSettle();

      expect(
        find.text(l10n.libraryManageSaveOpen('Evening loop')),
        findsOneWidget,
      );
      expect(
        find.text(l10n.libraryManageSaveOpenAs('Evening loop')),
        findsOneWidget,
      );
      expect(find.text(l10n.sessionSave), findsNothing);
      await tester.tap(find.byKey(const Key('fx_option_save')));
      await tester.pumpAndSettle();
      verify(session.save).called(1);
    });

    testWidgets('with no open session they name the current session', (
      tester,
    ) async {
      await openLibrary(tester, state: SessionState(sessions: _catalog));
      await tester.tap(row('s-gig'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('library_more')));
      await tester.pumpAndSettle();

      expect(
        find.text(l10n.libraryManageSaveOpen(l10n.libraryCurrentLoop)),
        findsOneWidget,
      );
    });
  });
}

/// Storage reporting one drive.
class _OneDrive extends Fake implements StorageRepository {
  new(this.drive);

  final RemovableVolume drive;

  @override
  List<RemovableVolume> get current => [drive];

  @override
  Stream<List<RemovableVolume>> get volumes => const Stream.empty();
}
