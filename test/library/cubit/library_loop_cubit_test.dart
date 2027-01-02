import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/library/cubit/library_loop_cubit.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:session_repository/session_repository.dart';

class _MockLooper extends Mock implements LooperRepository;

class _MockPerformance extends Mock implements PerformanceRepository;

class _MockSessions extends Mock implements SessionRepository;

const _part = CapturePart(
  stream: 0,
  index: 1,
  file: 'master-001.wav',
  frames: 480,
  bytes: 2,
);

LibraryRecording _recording({int parts = 1}) => LibraryRecording(
  CaptureSummary(
    path: '/takes/a',
    name: 'Groove idea',
    durationFrames: 480,
    sampleRate: 48000,
    parts: List.filled(parts, _part),
  ),
);

void main() {
  group(LibraryLoopCubit, () {
    late _MockLooper looper;
    late _MockPerformance performance;
    late _MockSessions sessions;
    late GuardRegistry guards;
    final item = _recording();
    const timing = AdaptTiming(bars: 4);

    setUpAll(() {
      registerFallbackValue(timing);
      registerFallbackValue(item.capture);
      registerFallbackValue(
        const TrackImportFile(path: '', sampleRate: 1, frames: 1),
      );
    });

    setUp(() {
      looper = _MockLooper();
      performance = _MockPerformance();
      sessions = _MockSessions();
      guards = GuardRegistry();
      when(() => performance.listeningParts(any())).thenReturn(const [_part]);
    });

    LibraryLoopCubit build() => LibraryLoopCubit(
      looper: looper,
      performance: performance,
      sessions: sessions,
      guards: guards,
    );

    /// Has an import call [during], then end in [outcome].
    void importing(
      TrackImportOutcome Function(
        void Function(double fraction) onProgress,
        bool Function() cancelled,
      )
      during,
    ) =>
        when(
          () => looper.importIntoTrack(
            any(),
            any(),
            track: any(named: 'track'),
            cancelled: any(named: 'cancelled'),
            onProgress: any(named: 'onProgress'),
          ),
        ).thenAnswer(
          (call) async => during(
            call.namedArguments[#onProgress] as void Function(double),
            call.namedArguments[#cancelled] as bool Function(),
          ),
        );

    LibraryLoopLoading loading({
      double fraction = 0,
      bool cancelling = false,
    }) => LibraryLoopLoading(
      item.key,
      track: 1,
      name: 'Groove idea',
      fraction: fraction,
      cancelling: cancelling,
    );

    blocTest<LibraryLoopCubit, LibraryLoopState>(
      'load puts the file on its track, holding it meanwhile',
      setUp: () => importing((onProgress, _) {
        expect(
          guards.active.single.scope,
          GuardScope.internal(item: item.capture.path),
        );
        onProgress(0.5);
        return const TrackImportLanded();
      }),
      build: build,
      act: (cubit) => cubit.load(item, track: 1, timing: timing),
      expect: () => [
        loading(),
        loading(fraction: 0.5),
        LibraryLoopLoaded(item.key, track: 1),
      ],
      verify: (_) {
        verify(
          () => looper.importIntoTrack(
            const TrackImportFile(
              path: '/takes/a/master-001.wav',
              sampleRate: 48000,
              frames: 480,
            ),
            timing,
            track: 1,
            cancelled: any(named: 'cancelled'),
            onProgress: any(named: 'onProgress'),
          ),
        ).called(1);
        expect(guards.active, isEmpty);
      },
    );

    blocTest<LibraryLoopCubit, LibraryLoopState>(
      "load reads a session export from the session's bundle",
      setUp: () {
        importing((_, _) => const TrackImportLanded());
        when(() => sessions.bundlePathOf('s-gig'))
            .thenAnswer((_) async => '/sessions/gig');
      },
      build: build,
      act: (cubit) => cubit.load(
        const LibraryMixdown(
          SessionSummary(id: 's-gig', name: 'Gig'),
          SessionMixdown(frames: 441, sampleRate: 44100, bytes: 4),
        ),
        track: 1,
        timing: timing,
      ),
      verify: (_) => verify(
        () => looper.importIntoTrack(
          const TrackImportFile(
            path: '/sessions/gig/${SessionRepository.mixdownName}',
            sampleRate: 44100,
            frames: 441,
          ),
          timing,
          track: 1,
          cancelled: any(named: 'cancelled'),
          onProgress: any(named: 'onProgress'),
        ),
      ).called(1),
    );

    blocTest<LibraryLoopCubit, LibraryLoopState>(
      'cancel stops the load and leaves nothing to say',
      setUp: () => importing((_, _) => const TrackImportLanded()),
      build: build,
      act: (cubit) {
        importing((_, cancelled) {
          expect(cancelled(), isFalse);
          cubit.cancel();
          expect(cancelled(), isTrue);
          return const TrackImportCancelled();
        });
        return cubit.load(item, track: 1, timing: timing);
      },
      expect: () => [
        loading(),
        loading(cancelling: true),
        const LibraryLoopIdle(),
      ],
    );

    for (final (name, outcome, trackTaken) in [
      (
        'the file is damaged',
        const TrackImportFailed(EngineResult.invalid),
        false,
      ),
      (
        'the rig changed',
        const TrackImportRefused(TrackImportRefusal.otherTiming),
        false,
      ),
      (
        'the track got audio first',
        const TrackImportRefused(TrackImportRefusal.trackNotEmpty),
        true,
      ),
    ]) {
      blocTest<LibraryLoopCubit, LibraryLoopState>(
        'load fails when $name',
        setUp: () => importing((_, _) => outcome),
        build: build,
        act: (cubit) => cubit.load(item, track: 1, timing: timing),
        expect: () => [
          loading(),
          LibraryLoopFailed(item.key, track: 1, trackTaken: trackTaken),
        ],
      );
    }

    void verifyNotImported() => verifyNever(
      () => looper.importIntoTrack(
        any(),
        any(),
        track: any(named: 'track'),
        cancelled: any(named: 'cancelled'),
        onProgress: any(named: 'onProgress'),
      ),
    );

    blocTest<LibraryLoopCubit, LibraryLoopState>(
      'load fails when the take is in parts',
      build: build,
      act: (cubit) =>
          cubit.load(_recording(parts: 2), track: 1, timing: timing),
      expect: () => [loading(), LibraryLoopFailed(item.key, track: 1)],
      verify: (_) => verifyNotImported(),
    );

    blocTest<LibraryLoopCubit, LibraryLoopState>(
      'load fails while a session opens',
      setUp: () => guards.enter(
        GuardKind.sessionApply,
        const GuardScope.internal(),
        purpose: 'opening',
      ),
      build: build,
      act: (cubit) => cubit.load(item, track: 1, timing: timing),
      expect: () => [loading(), LibraryLoopFailed(item.key, track: 1)],
      verify: (_) => verifyNotImported(),
    );

    blocTest<LibraryLoopCubit, LibraryLoopState>(
      'load does nothing while another file loads',
      build: build,
      seed: loading,
      act: (cubit) => cubit.load(item, track: 2, timing: timing),
      expect: () => const <LibraryLoopState>[],
      verify: (_) => verifyNotImported(),
    );

    blocTest<LibraryLoopCubit, LibraryLoopState>(
      'load reports an error it did not expect',
      setUp: () => importing((_, _) => throw StateError('gone')),
      build: build,
      act: (cubit) => cubit.load(item, track: 1, timing: timing),
      expect: () => [loading(), LibraryLoopFailed(item.key, track: 1)],
      errors: () => [isStateError],
      verify: (_) => expect(guards.active, isEmpty),
    );

    blocTest<LibraryLoopCubit, LibraryLoopState>(
      "dismiss drops the end of its own file's load only",
      build: build,
      seed: () => const LibraryLoopLoaded('a', track: 1),
      act: (cubit) => cubit
        ..dismiss('b')
        ..dismiss(null)
        ..dismiss('a'),
      expect: () => [const LibraryLoopIdle()],
    );
  });
}
