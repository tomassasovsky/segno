import 'dart:async';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/library/view/library_page.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/session/session.dart';
import 'package:segno/setlists/setlists.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import 'pump_app.dart';
import 'test_backing.dart';
import 'test_log.dart';
import 'test_storage_cubit.dart';

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockSessionRepository extends Mock implements SessionRepository;

class _MockPerformanceRepository extends Mock implements PerformanceRepository;

class _MockPedalRepository extends Mock implements PedalRepository;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

SessionSummary _song(
  String id,
  String name,
  double bpm,
  DateTime saved, {
  List<String> instruments = const [],
  int tracks = 0,
}) => SessionSummary(
  id: id,
  name: name,
  modifiedAt: saved,
  tempoBpm: bpm,
  trackCount: tracks,
  populatedChannels: [for (var c = 0; c < tracks; c++) c],
  looperMode: LooperMode.multi,
  instruments: instruments,
);

/// The Library over a real [SetlistsCubit], with the drawn setlists: `Friday
/// gig` of five songs, and `Ed covers`.
class SetlistsLibrary {
  /// Creates the rig over the setlists [saved].
  new({SavedSetlists? saved}) : stored = saved ?? drawn {
    registerFallbackValue(const SavedSetlists());
    when(() => sessions.controls).thenReturn(controls);
    when(sessions.readSetlists).thenAnswer((_) async => stored);
    when(() => sessions.writeSetlists(any())).thenAnswer((call) async {
      if (refuseWrites) throw StateError('refused');
      stored = call.positionalArguments.first as SavedSetlists;
    });
    when(() => sessions.readPreview(any()))
        .thenAnswer((call) async => throw StateError('unreadable'));
    controls.commands.listen(asked.add);
    when(session.refreshSessions).thenAnswer((_) async {});
    when(() => looper.looperState).thenAnswer((_) => const Stream.empty());
  }

  /// The setlists as they are drawn.
  static const drawn = SavedSetlists(
    setlists: [
      Setlist(
        id: 'setlist-1',
        name: 'Friday gig',
        songs: [
          SetlistSong(session: 'shape'),
          SetlistSong(session: 'azizam'),
          SetlistSong(session: 'sapphire'),
          SetlistSong(session: 'evening', savedLoops: true),
          SetlistSong(session: 'band'),
        ],
      ),
      Setlist(id: 'setlist-2', name: 'Ed covers'),
    ],
  );

  /// [drawn] while its second song is played.
  static final SavedSetlists running = SavedSetlists(
    setlists: drawn.setlists,
    playing: const SetlistPosition(setlist: 'setlist-1', song: 'azizam'),
  );

  /// The catalog: the five songs, and six more sessions.
  static final List<SessionSummary> catalog = [
    _song(
      'shape',
      'Shape of You',
      96,
      DateTime(2026, 12, 22),
      instruments: const ['Shape marimba'],
      tracks: 4,
    ),
    _song(
      'azizam',
      'Azizam',
      128,
      DateTime(2026, 12, 22),
      instruments: const ['Azizam Bass', 'Azizam Lead'],
      tracks: 3,
    ),
    _song(
      'sapphire',
      'Sapphire',
      130,
      DateTime(2026, 12, 22),
      instruments: const ['Sapphire Bass', 'Sapphire Lead'],
      tracks: 4,
    ),
    _song(
      'evening',
      'Evening loop',
      84,
      DateTime(2026, 12, 21),
      instruments: const ['Electric keys'],
      tracks: 4,
    ),
    _song(
      'band',
      'Band practice',
      120,
      DateTime(2026, 12, 12),
      instruments: const ['Organ'],
    ),
    _song('sunday', 'Sunday rehearsal', 96, DateTime(2026, 12, 20), tracks: 3),
    _song('ambient', 'Ambient set', 70, DateTime(2026, 12, 14), tracks: 8),
    _song('vocal', 'Vocal ideas', 90, DateTime(2026, 12, 9), tracks: 3),
    _song('drum', 'Drum and bass jam', 172, DateTime(2026, 12, 2), tracks: 4),
    _song('covers', 'Covers night', 104, DateTime(2026, 11, 28), tracks: 7),
    _song('untitled', 'Untitled 12', 0, DateTime(2026, 11, 20)),
  ];

  /// What the file holds.
  SavedSetlists stored;

  /// Whether the file refuses a write.
  bool refuseWrites = false;

  /// What the setlists asked of the sessions.
  final List<SessionCommand> asked = [];

  /// The rig's parts.
  final SessionControls controls = SessionControls();

  /// The session layer.
  final SessionCubit session = _MockSessionCubit();

  /// The files.
  final SessionRepository sessions = _MockSessionRepository();

  /// The engine's tracks.
  final LooperRepository looper = _MockLooperRepository();

  /// The setlists, once [pump] built them.
  late SetlistsCubit setlists;

  /// Shows the Library's Setlists section with [open] open, and a loop
  /// playing when [playing].
  Future<void> pump(
    WidgetTester tester, {
    String? open,
    bool playing = false,
    SessionState? state,
    Locale? locale,
    bool largeText = false,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final engine = LooperState(
      tracks: [
        Track(
          state: playing ? TrackState.playing : TrackState.empty,
          lengthFrames: playing ? 48000 : 0,
        ),
      ],
    );
    final bloc = _MockLooperBloc();
    whenListen(bloc, const Stream<LooperState>.empty(), initialState: engine);
    when(() => looper.state).thenReturn(engine);
    whenListen(
      session,
      const Stream<SessionState>.empty(),
      initialState:
          state ?? SessionState(currentSessionId: open, sessions: catalog),
    );
    final pedal = _MockPedalRepository();
    when(() => pedal.events).thenAnswer((_) => const Stream.empty());
    setlists = SetlistsCubit(
      sessions: sessions,
      looper: looper,
      log: silentLog,
    );
    // Not awaited: its futures belong to the test's own clock.
    addTearDown(() => unawaited(setlists.close()));
    await setlists.load();
    await tester.pumpApp(
      locale: locale,
      largeText: largeText,
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<SessionRepository>.value(value: sessions),
          RepositoryProvider<PerformanceRepository>.value(
            value: _MockPerformanceRepository(),
          ),
          RepositoryProvider<LooperRepository>.value(value: looper),
          RepositoryProvider<PedalRepository>.value(value: pedal),
          RepositoryProvider<GuardRegistry>.value(value: GuardRegistry()),
          RepositoryProvider<BackingRepository>(
            create: (_) => testBackingRepository(),
          ),
          RepositoryProvider<StorageRepository>.value(value: NoDrive()),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<SessionCubit>.value(value: session),
            BlocProvider<LooperBloc>.value(value: bloc),
            BlocProvider<SetlistsCubit>.value(value: setlists),
            BlocProvider(create: (_) => testStorageCubit()),
          ],
          child: const LibraryPage(),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('library_tab_setlists')));
    await tester.pumpAndSettle();
  }
}
