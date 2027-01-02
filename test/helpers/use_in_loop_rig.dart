import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:storage_repository/storage_repository.dart';

import 'save_audio_rig.dart';

/// The Library's Audio section over a rig of eight tracks, with a performance,
/// `Groove idea, take 1`, that `Use in loop` can load, and [other]. An import
/// runs until a test ends it.
class UseInLoopRig {
  /// Creates the rig. The tracks in [taken] hold audio, in a loop of [bars]
  /// bars at [bpm]; with no [bpm] there is no tempo.
  new({
    Set<int> taken = const {},
    int bars = 0,
    double? bpm,
    double seconds = 8.3,
    LooperMode mode = LooperMode.multi,
    int sampleRate = 48000,
  }) : take = _take('Groove idea, take 1', seconds, 51, sampleRate),
       _audio = SaveAudioRig(
         rig: state(taken: taken, bars: bars, bpm: bpm, mode: mode),
       ) {
    registerFallbackValue(take);
    registerFallbackValue(const UnchangedTiming());
    registerFallbackValue(
      const TrackImportFile(path: '', sampleRate: 1, frames: 1),
    );
    looperState = _audio.rig;
    when(() => looper.lastState).thenAnswer((_) => looperState);
    when(() => looper.maxLoopSeconds).thenAnswer((_) => maxLoopSeconds);
    when(() => looper.checkImport(any(), any(), track: any(named: 'track')))
        .thenAnswer((call) {
          final timing = call.positionalArguments[1] as TrackImportTiming;
          return switch (refuse(timing)) {
            final refusal? => TrackImportCheck.refused(refusal),
            null => const TrackImportCheck.fits(frames: 48000, seconds: 1),
          };
        });
    when(
      () => looper.importIntoTrack(
        any(),
        any(),
        track: any(named: 'track'),
        cancelled: any(named: 'cancelled'),
        onProgress: any(named: 'onProgress'),
      ),
    ).thenAnswer((call) {
      onProgress =
          call.namedArguments[#onProgress] as void Function(double fraction);
      cancelled = call.namedArguments[#cancelled] as bool Function();
      return import.future;
    });
    when(performance.listCaptures).thenAnswer((_) async => [other, take]);
    when(() => performance.listeningParts(any())).thenReturn(take.masterParts);
    when(() => performance.readPeaks(any(), buckets: any(named: 'buckets')))
        .thenAnswer(
          (_) async => Float32List.fromList([
            for (var i = 0; i < 93; i++) 0.2 + (i * 37 % 60) / 100,
          ]),
        );
  }

  final SaveAudioRig _audio;

  /// The performance.
  final CaptureSummary take;

  /// Another performance.
  final CaptureSummary other = _take('Evening loop, take 1', 83, 40, 48000);

  /// What the looper says now.
  late LooperState looperState;

  /// The maximum loop length.
  double? maxLoopSeconds = 60;

  /// Why the rig refuses a timing.
  TrackImportRefusal? Function(TrackImportTiming timing) refuse = (_) => null;

  /// The import that runs, its progress, and whether it was cancelled.
  final Completer<TrackImportOutcome> import = Completer<TrackImportOutcome>();

  /// Reports the import's progress.
  late void Function(double fraction) onProgress;

  /// Whether the import was told to stop.
  late bool Function() cancelled;

  /// The looper.
  LooperRepository get looper => _audio.looper;

  /// The recordings.
  PerformanceRepository get performance => _audio.performance;

  static CaptureSummary _take(
    String name,
    double seconds,
    int minute,
    int sampleRate,
  ) {
    final frames = (48000 * seconds).round();
    return CaptureSummary(
      path: '/takes/$name',
      name: name,
      durationFrames: frames,
      sampleRate: sampleRate,
      startedAt: DateTime(2026, 12, 21, 22, minute),
      parts: [
        CapturePart(
          stream: 0,
          index: 1,
          file: 'master-001.wav',
          frames: frames,
          bytes: 1,
        ),
      ],
    );
  }

  /// Eight tracks, those in [taken] with audio.
  static LooperState state({
    Set<int> taken = const {},
    int bars = 0,
    double? bpm,
    LooperMode mode = LooperMode.multi,
  }) => LooperState(
    status: const EngineStatus(sampleRate: 48000),
    transport: TransportState(
      tempoBpm: bpm ?? 0,
      tempoSource: bpm == null ? TempoSource.none : TempoSource.derived,
      loopBars: bars,
      looperMode: mode,
    ),
    tracks: [
      for (var channel = 0; channel < 8; channel++)
        if (taken.contains(channel))
          Track(
            channel: channel,
            lengthFrames: 48000,
            state: TrackState.playing,
          )
        else
          Track(channel: channel),
    ],
  );

  /// Opens the Library on the performance.
  Future<void> pump(
    WidgetTester tester, {
    required StorageRepository storage,
    Locale? locale,
  }) async {
    await _audio.pump(
      tester,
      storage: storage,
      locale: locale,
      trackNames: const [
        'GUITAR',
        'BOOM',
        'RC20',
        'VOX',
        'TRACK 5',
        'TRACK 6',
        'TRACK 7',
        'TRACK 8',
      ],
    );
    await pressKey(tester, 'library_audio_row_${take.path}');
  }
}
