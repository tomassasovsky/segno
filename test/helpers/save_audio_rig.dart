import 'dart:async';
import 'dart:typed_data';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/backing/application/backing_player.dart';
import 'package:segno/library/cubit/library_backing_cubit.dart';
import 'package:segno/library/cubit/library_loop_cubit.dart';
import 'package:segno/library/view/library_page.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/session/session.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

import 'mock_backing_player.dart';
import 'mock_storage_cubit.dart';
import 'mock_tracks_cubit.dart';
import 'pump_app.dart';
import 'test_backing.dart';

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockSessions extends Mock implements SessionRepository;

class _MockPerformance extends Mock implements PerformanceRepository;

class _MockPedal extends Mock implements PedalRepository;

class _MockLooper extends Mock implements LooperRepository;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockJob extends Mock implements RenderJob;

/// The Library's Audio section over a rig of eight tracks, five recorded,
/// with a save that ends when a test says so.
class SaveAudioRig {
  /// Creates the rig; [rig] is what the looper holds.
  new({LooperState? rig}) : rig = rig ?? recordedRig() {
    registerFallbackValue(const SelectedRender(sources: {}));
    when(() => looper.state).thenAnswer((_) => this.rig);
    when(() => looper.looperState).thenAnswer((_) => const Stream.empty());
    when(() => looper.measureRender(any(), maxFrames: any(named: 'maxFrames')))
        .thenAnswer(
          (call) => measure(call.positionalArguments.single as SelectedRender),
        );
    when(() => looper.renderToFile(any(), any()))
        .thenAnswer((_) => (result: EngineResult.ok, job: job));
    when(() => job.progress).thenAnswer((_) => progress.stream);
    when(() => job.outcome).thenAnswer((_) => outcome.future);
    when(job.cancel).thenAnswer(
      (_) => outcome.complete(
        const RenderOutcome(result: EngineResult.ok, cancelled: true),
      ),
    );
    when(() => performance.rendering).thenReturn(false);
    when(performance.listCaptures).thenAnswer((_) async => const []);
    when(performance.listSavedAudio).thenAnswer((_) async => files);
    when(
      () => performance.prepareSavedAudio(any(), frames: any(named: 'frames')),
    ).thenAnswer(
      (call) async => '/saved/${call.positionalArguments.single}.wav',
    );
    when(() => performance.deleteSavedAudio(any())).thenAnswer((_) async {});
    when(
      () => performance.readSavedAudioPeaks(
        any(),
        buckets: any(named: 'buckets'),
      ),
    ).thenAnswer(
      (_) async => Float32List.fromList([
        for (var i = 0; i < 93; i++) 0.2 + (i * 37 % 60) / 100,
      ]),
    );
    when(sessions.listSessions).thenAnswer((_) async => const []);
    when(sessions.stopAudition).thenReturn(EngineResult.ok);
    when(sessions.auditionState).thenReturn(const AuditionState());
  }

  /// What the looper holds.
  final LooperState rig;

  /// The looper.
  final LooperRepository looper = _MockLooper();

  /// The recordings and the saved files.
  final PerformanceRepository performance = _MockPerformance();

  /// The sessions.
  final SessionRepository sessions = _MockSessions();

  /// The files the console keeps, and what reads a drive's.
  BackingRepository backingRepository = testBackingRepository();

  /// What must not run at once.
  final GuardRegistry guards = GuardRegistry();

  /// The save that runs.
  final RenderJob job = _MockJob();

  /// The save's progress.
  final StreamController<RenderProgress> progress =
      StreamController<RenderProgress>.broadcast();

  /// The save's end.
  final Completer<RenderOutcome> outcome = Completer<RenderOutcome>();

  /// The saved files.
  List<SavedAudio> files = [];

  /// What the engine says about a choice.
  SelectedRenderMeasurement Function(SelectedRender render) measure = (render) {
    final bars = render.lengthBars ?? 8;
    return (
      result: EngineResult.ok,
      plan: SelectedRenderPlan(
        frames: 96000 * bars,
        seconds: 2.0 * bars,
        commonCycle: render.lengthBars == null,
        bars: bars.toDouble(),
        beats: bars * 4.0,
      ),
    );
  };

  /// Five recorded tracks, one of them overdubbing, at 120.
  static LooperState recordedRig({SpeedFactor speed = SpeedFactor.normal}) =>
      LooperState(
        speed: speed,
        status: const EngineStatus(sampleRate: 48000),
        transport: const TransportState(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
        ),
        tracks: [
          for (var channel = 0; channel < 8; channel++)
            if (channel < 5)
              Track(
                channel: channel,
                lengthFrames: 384000,
                state: channel == 4
                    ? TrackState.overdubbing
                    : TrackState.playing,
              )
            else
              Track(channel: channel),
        ],
      );

  /// A saved file named [name].
  static SavedAudio file(String name, {int seconds = 16, DateTime? at}) =>
      SavedAudio(
        path: '/saved/$name.wav',
        name: name,
        frames: 48000 * seconds,
        sampleRate: 48000,
        savedAt: at ?? DateTime(2026, 12, 21, 23, 4),
      );

  /// Pumps the Library at 1920 x 1080 with its Audio section shown.
  Future<void> pump(
    WidgetTester tester, {
    required StorageRepository storage,
    Locale? locale,
    BackingPlayer? backing,
    List<String> trackNames = const [
      'Beat',
      'Bass',
      'Guitar',
      'Pads',
      'Voice',
      'T6',
      'T7',
      'T8',
    ],
  }) async {
    addTearDown(progress.close);
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = _MockSessionCubit();
    when(session.refreshSessions).thenAnswer((_) async {});
    whenListen(
      session,
      const Stream<SessionState>.empty(),
      initialState: const SessionState(currentSessionName: 'Evening loop'),
    );
    final bloc = _MockLooperBloc();
    whenListen(bloc, const Stream<LooperState>.empty(), initialState: rig);
    final pedal = _MockPedal();
    when(() => pedal.events).thenAnswer((_) => const Stream.empty());
    await tester.pumpApp(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<LooperRepository>.value(value: looper),
          RepositoryProvider<SessionRepository>.value(value: sessions),
          RepositoryProvider<PerformanceRepository>.value(value: performance),
          RepositoryProvider<PedalRepository>.value(value: pedal),
          RepositoryProvider<GuardRegistry>.value(value: guards),
          RepositoryProvider<BackingRepository>(
            create: (_) => backingRepository,
          ),
          RepositoryProvider<StorageRepository>.value(value: storage),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<SessionCubit>.value(value: session),
            BlocProvider<TracksCubit>.value(
              value: mockTracksCubit(names: trackNames),
            ),
            BlocProvider<LooperBloc>.value(value: bloc),
            BlocProvider(
              create: (context) => LibraryBackingCubit(
                player: backing ?? mockBackingPlayer(),
                performance: context.read<PerformanceRepository>(),
                sessions: context.read<SessionRepository>(),
                storage: context.read<StorageRepository>(),
                files: context.read<BackingRepository>().store,
                guards: context.read<GuardRegistry>(),
              ),
            ),
            BlocProvider(
              create: (context) => LibraryLoopCubit(
                looper: context.read<LooperRepository>(),
                performance: context.read<PerformanceRepository>(),
                sessions: context.read<SessionRepository>(),
                storage: context.read<StorageRepository>(),
                files: context.read<BackingRepository>().store,
                guards: context.read<GuardRegistry>(),
              ),
            ),
            BlocProvider<StorageCubit>.value(value: mockStorageCubit()),
          ],
          child: const LibraryPage(),
        ),
      ),
      locale: locale,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('library_tab_audio')));
    await tester.pumpAndSettle();
  }
}

/// Presses the control keyed [key].
Future<void> pressKey(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pumpAndSettle();
}
