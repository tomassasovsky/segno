import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart'
    hide EngineResult;
import 'package:segno_engine/segno_engine.dart'
    show EngineResult, PerformanceRenderProgress;

import 'helpers/fake_performance_engine.dart';
import 'helpers/fake_storage_io.dart';
import 'helpers/native_capture_fixture.dart';

/// An engine whose work on a listening copy ends when the test says so.
class _Engine extends FakePerformanceEngine {
  /// The takes a copy was begun for, by the name of their folder.
  final begun = <String>[];

  /// The take in hand, and its files.
  (String, List<String>)? running;

  /// Whether a stop is asked for and not yet obeyed.
  bool stopping = false;

  /// Whether a stop is obeyed at once.
  bool stopsAtOnce = true;

  EngineResult _last = EngineResult.ok;

  @override
  EngineResult listeningCopyBegin(String captureDir, List<String> files) {
    if (running != null) return EngineResult.alreadyRunning;
    begun.add(captureDir.split('/').last);
    running = (captureDir, files);
    return EngineResult.ok;
  }

  @override
  EngineResult? listeningCopyResult() => running == null ? _last : null;

  @override
  void listeningCopyCancel() {
    if (running == null) return;
    stopping = true;
    if (stopsAtOnce) end(EngineResult.notReady);
  }

  /// Ends the work with [result]; one that is well has written its files.
  void end([EngineResult result = EngineResult.ok]) {
    final (dir, files) = running!;
    if (result == EngineResult.ok) {
      for (final file in files) {
        File('$dir/listening/$file').createSync(recursive: true);
      }
    }
    _last = result;
    running = null;
    stopping = false;
  }
}

void main() {
  const rendering = PerformanceRenderProgress(done: false, progressPercent: 40);

  group('makeListeningCopies', () {
    late Directory tempDir;
    late String root;
    late _Engine engine;
    late DateTime clock;
    late List<String> logged;
    late PerformanceRepository repo;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('segno_listening_copies');
      root = '${tempDir.path}/exports';
      Directory(root).createSync();
      engine = _Engine();
      clock = DateTime(2026, 12, 30, 20, 15);
      logged = [];
      repo = PerformanceRepository(
        bootId: () => '',
        storageIo: fakeStorageIo,
        guards: GuardRegistry(),
        engine: engine,
        exportsRoot: () async => root,
        now: () => clock,
        bootRecoveryPollInterval: const Duration(milliseconds: 1),
        log: logged.add,
      );
    });

    tearDown(() {
      repo.dispose();
      tempDir.deleteSync(recursive: true);
    });

    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 20));

    /// Writes a finished take of two main parts and one input, recorded at
    /// [minute] past eight, and [files], and returns its directory.
    String take(int minute, {List<String> files = const []}) {
      final name = 'perf-20261230-20${'$minute'.padLeft(2, '0')}00';
      final dir = '$root/$name';
      final parts = [
        (0, 1, 'master-001.wav', 4000),
        (0, 2, 'master-002.wav', 2000),
        (1, 1, 'input-0-001.wav', 6000),
      ];
      Directory(dir).createSync();
      for (final (_, _, file, bytes) in parts) {
        File('$dir/$file').writeAsBytesSync(Uint8List(bytes));
      }
      for (final file in files) {
        File('$dir/$file').createSync(recursive: true);
      }
      File('$dir/performance.json').writeAsStringSync(
        jsonEncode({
          'slug': name,
          'sample_rate': 48000,
          'capture_frames': 6000,
          'parts': [
            for (final (stream, index, file, bytes) in parts)
              {
                'stream': stream,
                'index': index,
                'file': file,
                'frames': bytes ~/ 8,
                'bytes': bytes,
              },
          ],
          'finalized': true,
        }),
      );
      return dir;
    }

    Future<CaptureSummary> summaryOf(String dir) async =>
        (await repo.listCaptures()).firstWhere((take) => take.path == dir);

    test('makes nothing before it is called', () async {
      final dir = take(10);

      await repo.runBootRecovery();
      await repo.renameCapture(await summaryOf(dir), 'Evening loop');
      await settle();

      expect(engine.begun, isEmpty);
    });

    test('gives every take without a copy one, the newest first, from the '
        'parts of the main output', () async {
      final old = take(10);
      take(20, files: ['listening/master-001.wav', 'listening/master-002.wav']);
      take(30);
      var changes = 0;
      final told = repo.capturesChanged.listen((_) => changes++);
      addTearDown(told.cancel);

      repo.makeListeningCopies();
      await settle();
      expect(engine.running!.$2, ['master-001.wav', 'master-002.wav']);
      engine.end();
      await settle();
      expect(changes, 1);
      engine.end();
      await settle();

      expect(engine.begun, ['perf-20261230-203000', 'perf-20261230-201000']);
      expect(changes, 2);
      expect(repo.listeningParts(await summaryOf(old)).map((p) => p.file), [
        'listening/master-001.wav',
        'listening/master-002.wav',
      ]);
      expect(logged, isEmpty);
    });

    test('removes what a power cut left of one, and makes it again', () async {
      final cut = take(10, files: ['listening.part/master-001.wav']);
      final torn = take(20, files: ['listening/master-001.wav']);

      repo.makeListeningCopies();
      await settle();
      expect(Directory('$torn/listening').existsSync(), isFalse);
      engine.end();
      await settle();

      expect(engine.running!.$1, cut);
      expect(Directory('$cut/listening.part').existsSync(), isFalse);
    });

    test('a new take gets one once its stems are rendered', () async {
      repo.makeListeningCopies();
      await repo.arm();
      final dir = repo.armedDirectory!;
      writeNativeSidecar(dir);
      writeOpenPart('$dir/master-001.wav', Float32List(4));
      engine.renderProgressAfterBegin = rendering;
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
      await repo.disarm();
      await settle();
      expect(engine.begun, isEmpty);

      engine.renderProgress = PerformanceRenderProgress.empty;
      await settle();

      expect(engine.running?.$1, dir);
    });

    test('an arm is never refused and never waits, and stops the work until '
        'the take has ended', () async {
      final old = take(10);
      repo.makeListeningCopies();
      await settle();
      engine.stopsAtOnce = false;

      final arming = repo.arm();
      expect(engine.stopping, isTrue);
      expect((await arming).name, 'ok');
      expect(engine.running, isNotNull);

      engine.end(EngineResult.notReady);
      await settle();
      expect(engine.begun, hasLength(1));

      final dir = repo.armedDirectory!;
      writeNativeSidecar(dir);
      writeOpenPart('$dir/master-001.wav', Float32List(4));
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
      await repo.disarm();
      await settle();
      expect(engine.running!.$1, dir);
      engine.end();
      await settle();
      expect(engine.running!.$1, old);
    });

    test('a render of stems stops the work until it has ended', () async {
      final dir = take(10);
      repo.makeListeningCopies();
      await settle();
      engine.renderProgressAfterBegin = rendering;

      final done = repo.renderStems(dir, poll: const Duration(milliseconds: 1));
      expect(engine.running, isNull);
      await settle();
      expect(engine.begun, hasLength(1));

      engine.renderProgress = PerformanceRenderProgress.empty;
      await done;
      await settle();
      expect(engine.begun, hasLength(2));
    });

    test('a rename waits until the work on that take has stopped, and the '
        'take gets its copy under the new name', () async {
      final dir = take(10);
      repo.makeListeningCopies();
      await settle();
      engine.stopsAtOnce = false;
      var renamed = false;

      final renaming = repo
          .renameCapture(await summaryOf(dir), 'Evening loop')
          .whenComplete(() => renamed = true);
      await settle();
      expect(engine.stopping, isTrue);
      expect(renamed, isFalse);
      expect(Directory(dir).existsSync(), isTrue);

      engine.end(EngineResult.notReady);
      final after = await renaming;
      await settle();
      expect(engine.running!.$1, after.path);
    });

    test('goes on after a rename that is refused', () async {
      take(10);
      final dir = take(20);
      repo.makeListeningCopies();
      await settle();

      await expectLater(
        repo.renameCapture(await summaryOf(dir), 'perf-20261230-201000'),
        throwsA(isA<PerformanceNameCollision>()),
      );
      await settle();

      expect(engine.begun, hasLength(2));
      expect(engine.running!.$1, dir);
    });

    test('a delete and a discard stop the work on that take', () async {
      final kept = take(10);
      take(20);
      final discarded = take(30);
      repo.makeListeningCopies();
      await settle();
      expect(engine.running!.$1, discarded);

      await repo.discardUnfinalized(discarded);
      await settle();
      final deleted = engine.running!.$1;
      await repo.deleteCapture(await summaryOf(deleted));
      await settle();

      expect(engine.running!.$1, kept);
      expect(Directory(root).listSync().map((e) => e.path), [kept]);
    });

    test('a take deleted just as its copy is done has not failed', () async {
      final dir = take(10);
      repo.makeListeningCopies();
      await settle();
      final capture = await summaryOf(dir);

      engine.end();
      await repo.deleteCapture(capture);
      await settle();

      expect(logged, isEmpty);
    });

    test('a rename of another take leaves the work alone', () async {
      final other = take(10);
      take(20);
      repo.makeListeningCopies();
      await settle();

      await repo.renameCapture(await summaryOf(other), 'Evening loop');
      await settle();

      expect(engine.begun, ['perf-20261230-202000']);
      expect(engine.running, isNotNull);
    });

    test('a take that fails keeps the original until the next start, and the '
        'others go on', () async {
      take(10);
      final bad = take(20);
      repo.makeListeningCopies();
      await settle();

      engine.end(EngineResult.device);
      await settle();
      engine.end();
      await settle();
      await repo.renameCapture(await summaryOf(bad), 'Evening loop');
      await settle();

      expect(engine.begun, ['perf-20261230-202000', 'perf-20261230-201000']);
      expect(logged, [contains('has no listening copy: device')]);
    });

    test('takes no space that a new take needs', () async {
      final dir = take(10);
      final needed =
          repo.minimumFreeBytesToArm +
          PerformanceRepository.lowDiskThresholdBytes;
      // 24 bits for each 32 of the 6000 bytes.
      engine.freeBytes = needed + 4499;
      repo.makeListeningCopies();
      await settle();
      expect(engine.begun, isEmpty);

      engine.freeBytes = needed + 4500;
      await repo.renameCapture(await summaryOf(dir), 'Evening loop');
      await settle();
      expect(engine.begun, ['Evening loop']);
    });

    test('ends with the repository', () async {
      take(10);
      take(20);
      repo.makeListeningCopies();
      await settle();

      repo.dispose();
      await settle();

      expect(engine.running, isNull);
      expect(engine.begun, hasLength(1));
      expect(logged, isEmpty);
    });
  });
}
