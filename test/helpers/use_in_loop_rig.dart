import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:backing_repository/backing_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno_engine/segno_engine.dart'
    show AudioProbe, MockAudioEngine;
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import 'backing_fixture.dart';
import 'save_audio_rig.dart';

/// Reads the files [UseInLoopRig.pumpOnUsb] writes, with a drawn waveform.
class _UsbDecoder extends ContentAudioDecoder {
  @override
  Future<AudioProbe> probe(
    String path, {
    int buckets = 512,
    bool Function()? cancelled,
  }) async => AudioProbe(
    info: await measure(path),
    peaks: Float32List.fromList([
      for (var i = 0; i < buckets; i++) 0.2 + (i * 37 % 60) / 100,
    ]),
  );
}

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

  /// Opens the Library on the files of [drive], which holds the drawn ones
  /// unless it is [empty]. The console keeps the [imported] ones of them, each
  /// with when it came.
  Future<void> pumpOnUsb(
    WidgetTester tester, {
    required FakeDrive drive,
    Locale? locale,
    bool empty = false,
    List<(String, DateTime)> imported = const [],
  }) async {
    for (final (name, content) in [
      if (!empty) ...[
        ('Clave 96.wav', 'frames=${48000 * 10}'),
        ('Groove idea.mp3', 'frames=${48000 * 8.3 ~/ 1}'),
        ('Old take.wav', 'fail=invalid'),
        ('Shaker loop.wav', 'frames=${48000 * 4}'),
        ('Strings pad.wav', 'frames=${48000 * 23}'),
        ('Verse chords.m4a', ''),
      ],
    ]) {
      File('${drive.mount}/$name')
        ..createSync(recursive: true)
        ..writeAsStringSync('$content;'.padRight(100));
    }
    _audio.backingRepository = BackingRepository.forEngine(
      MockAudioEngine(),
      decoder: decoder,
      store: files = BackingAssetStore(
        root: () async => '${drive.mount}-console',
        decoder: decoder,
        copier: (_, _) => throw UnsupportedError('nothing else is copied'),
        digester: fakeBackingDigest,
        syncDirectory: (_) {},
      ),
    );
    for (final (name, at) in imported) {
      final staged = File('${await files.staging()}/$name')
        ..createSync(recursive: true);
      File('${drive.mount}/$name').copySync(staged.path);
      await files.keep(staged.path, name: name, importedAt: at);
    }
    await pump(tester, storage: drive, locale: locale);
    await tester.ensureVisible(
      find.byKey(const Key('library_audio_folder_drive')),
    );
    await tester.pumpAndSettle();
    await pressKey(tester, 'library_audio_folder_drive');
  }

  /// Opens the sheet on the drive's `Groove idea.mp3`, and loads it into the
  /// second track.
  Future<void> loadFromUsb(WidgetTester tester, FakeDrive drive) async {
    await selectOnUsb(tester, drive, 'Groove idea.mp3');
    await pressKey(tester, 'library_audio_main');
    await pressKey(tester, 'use_in_loop_track_1');
    await pressKey(tester, 'use_in_loop_load');
  }

  /// Selects the file [name] on [drive].
  Future<void> selectOnUsb(WidgetTester tester, FakeDrive drive, String name) =>
      pressKey(tester, 'library_audio_row_${drive.mount}/$name');

  /// Reads the drive's files.
  final ContentAudioDecoder decoder = _UsbDecoder();

  /// What the console keeps of the drive's files, once [pumpOnUsb] ran.
  late BackingAssetStore files;
}
