import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart'
    hide EngineResult;
import 'package:segno_engine/segno_engine.dart'
    show EngineResult, PerformanceRenderProgress, VolumeSpace;

import 'helpers/fake_performance_engine.dart';
import 'helpers/fake_storage_io.dart';
import 'helpers/native_capture_fixture.dart';

/// An engine whose work on a remade sound ends when the test says so.
class _Engine extends FakePerformanceEngine {
  /// The names of the sounds that were begun ([_remake]).
  final begun = <String>[];

  /// The work in hand.
  ({String dir, String name, String out})? running;

  /// Whether a stop is asked for and not yet obeyed.
  bool stopping = false;

  /// Whether a stop is obeyed at once.
  bool stopsAtOnce = true;

  /// What [remakeBegin] answers.
  EngineResult beginResult = EngineResult.ok;

  /// How much space is free now, when it changes with the files.
  int Function()? freeNow;

  EngineResult _last = EngineResult.ok;

  @override
  VolumeSpace? volumeSpace(String path) {
    freeBytes = freeNow?.call() ?? freeBytes;
    return super.volumeSpace(path);
  }

  @override
  EngineResult remakeBegin(
    String captureDir, {
    required String spec,
    required String out,
  }) {
    if (running != null) return EngineResult.alreadyRunning;
    final name = String.fromCharCode(
      ((jsonDecode(spec) as Map)['lanes'] as List)
              .cast<Map<String, Object?>>()
              .single['lane']!
          as int,
    );
    begun.add(name);
    if (beginResult != EngineResult.ok) return beginResult;
    running = (dir: captureDir, name: name, out: out);
    remakeReady = 0;
    File('$out.part').writeAsBytesSync(Uint8List(44));
    return EngineResult.ok;
  }

  @override
  EngineResult? remakeResult() => running == null ? _last : null;

  @override
  void remakeCancel() {
    if (running == null) return;
    stopping = true;
    if (stopsAtOnce) end(EngineResult.notReady);
  }

  /// Ends the work with [result]; one that is well is a file of [bytes].
  void end([EngineResult result = EngineResult.ok, int bytes = 44 + 48000]) {
    final part = File('${running!.out}.part');
    if (result == EngineResult.ok) {
      part.openSync(mode: FileMode.append)
        ..truncateSync(bytes)
        ..closeSync();
      part.renameSync(running!.out);
    } else {
      part.deleteSync();
    }
    _last = result;
    running = null;
    stopping = false;
  }
}

/// Something else for each [name] of one letter.
TrackRemake _remake(String name, {int channel = 0}) => TrackRemake(
  channel: channel,
  lanes: [RemakeLane(lane: name.codeUnitAt(0), effects: const [])],
);

void main() {
  const rendering = PerformanceRenderProgress(done: false, progressPercent: 40);

  group('remadeSound', () {
    late Directory tempDir;
    late String root;
    late String cache;
    late _Engine engine;
    late DateTime clock;
    late List<String> logged;
    late PerformanceRepository repo;

    /// What the lookup of the exports folder waits for, if anything.
    Completer<void>? lookup;

    PerformanceRepository build({Future<String> Function()? cacheRoot}) =>
        PerformanceRepository(
          bootId: () => '',
          storageIo: fakeStorageIo,
          guards: GuardRegistry(),
          engine: engine,
          exportsRoot: () async {
            await lookup?.future;
            return root;
          },
          cacheRoot: cacheRoot ?? () async => cache,
          now: () => clock,
          bootRecoveryPollInterval: const Duration(milliseconds: 1),
          log: logged.add,
        );

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('segno_remade_sounds');
      root = '${tempDir.path}/exports';
      cache = '${tempDir.path}/cache';
      Directory(root).createSync();
      engine = _Engine();
      clock = DateTime(2026, 12, 31, 20, 15);
      logged = [];
      lookup = null;
      repo = build();
    });

    tearDown(() {
      repo.dispose();
      tempDir.deleteSync(recursive: true);
    });

    /// Lets the repository finish its work with files. It goes to the disk
    /// itself, so that a busy machine makes both wait.
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
        await tempDir.list().drain<void>();
      }
    }

    /// Writes a finished take of 6000 frames, recorded at [minute] past eight.
    Future<CaptureSummary> take(int minute) async {
      final name = 'perf-20261231-20${'$minute'.padLeft(2, '0')}00';
      final dir = '$root/$name';
      Directory(dir).createSync();
      File('$dir/master-001.wav').writeAsBytesSync(Uint8List(48));
      File('$dir/performance.json').writeAsStringSync(
        jsonEncode({
          'slug': name,
          'sample_rate': 48000,
          'capture_frames': 6000,
          'parts': [
            {
              'stream': 0,
              'index': 1,
              'file': 'master-001.wav',
              'frames': 6000,
              'bytes': 48,
            },
          ],
          'finalized': true,
        }),
      );
      return (await repo.listCaptures()).firstWhere((t) => t.path == dir);
    }

    /// Asks for the sound [name].
    RemadeSound ask(
      CaptureSummary take,
      String name, {
      String owner = 'tablet',
      int channel = 0,
    }) => repo.remadeSound(take, _remake(name, channel: channel), owner: owner);

    List<String> kept() => [
      if (Directory('$cache/remade').existsSync())
        for (final file in Directory('$cache/remade').listSync()) file.path,
    ];

    const waiting = RemadeSound(state: RemadeSoundState.waiting, total: 6000);
    const failed = RemadeSound(state: RemadeSoundState.failed, total: 6000);

    test('makes a sound in the cache folder and tells how far it is', () async {
      final song = await take(10);

      expect(ask(song, 'a'), waiting);
      await settle();
      final work = engine.running!;
      expect(work.dir, song.path);
      expect(work.name, 'a');
      expect(File(work.out).parent.path, '$cache/remade');
      expect(
        ask(song, 'a'),
        const RemadeSound(state: RemadeSoundState.making, total: 6000),
      );

      engine.remakeReady = 1024;
      final part = ask(song, 'a');
      expect(
        part,
        RemadeSound(
          state: RemadeSoundState.making,
          frames: 1024,
          total: 6000,
          file: '${work.out}.part',
        ),
      );
      expect(File(part.file!).existsSync(), isTrue);

      // Whole, before the queue has looked: the first name is gone.
      engine.end();
      final whole = ask(song, 'a');
      expect(
        whole,
        RemadeSound(
          state: RemadeSoundState.ready,
          frames: 6000,
          total: 6000,
          file: work.out,
        ),
      );
      expect(File(whole.file!).existsSync(), isTrue);
      await settle();
      expect(ask(song, 'a'), whole);
      expect(engine.begun, ['a']);
      expect(logged, isEmpty);
    });

    test('tells how far the next one is after one was stopped', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();
      ask(song, 'b');
      await settle();

      engine.remakeReady = 1024;
      final part = ask(song, 'b');
      expect((part.state, part.frames), (RemadeSoundState.making, 1024));
      expect(part.file, isNotNull);
    });

    test('is as long as the file that was made', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();
      engine.end(EngineResult.ok, 44 + 5990 * 8);
      await settle();

      final whole = ask(song, 'a');
      expect((whole.frames, whole.total), (5990, 5990));
    });

    test('makes one at a time, in the order they were asked for', () async {
      final song = await take(10);
      final other = await take(20);
      ask(song, 'a');
      ask(song, 'a', channel: 1);
      ask(other, 'a');
      await settle();
      expect(engine.begun, hasLength(1));
      expect(ask(other, 'a'), waiting);

      engine.end();
      await settle();
      expect(engine.running!.dir, song.path);
      engine.end();
      await settle();
      expect(engine.running!.dir, other.path);
      engine.end();
      await settle();

      // Three sounds, though they have one name.
      expect(kept(), hasLength(3));
      expect({
        ask(song, 'a').file,
        ask(song, 'a', channel: 1).file,
        ask(other, 'a').file,
      }, hasLength(3));
    });

    test('a newer sound of an owner takes the place of the one in hand and '
        'of one that waits', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();
      engine.stopsAtOnce = false;

      ask(song, 'b');
      expect(engine.stopping, isTrue);
      ask(song, 'c');
      engine.end(EngineResult.notReady);
      await settle();

      expect(engine.begun, ['a', 'c']);
      engine.end();
      await settle();
      expect(engine.begun, ['a', 'c']);
      expect(kept(), [ask(song, 'c').file]);
    });

    test('one that was given up as it became whole leaves no file', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();
      engine.stopsAtOnce = false;

      ask(song, 'b');
      engine.end();
      await settle();

      expect(engine.running!.name, 'b');
      expect(kept(), ['${engine.running!.out}.part']);
    });

    test('one that was given up and is asked for again while the engine '
        'stops is made again', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();
      engine.stopsAtOnce = false;
      ask(song, 'b');

      expect(ask(song, 'a'), waiting);
      engine.end(EngineResult.notReady);
      await settle();

      expect(engine.begun, ['a', 'a']);
      engine.end();
      await settle();
      expect(ask(song, 'a').state, RemadeSoundState.ready);
      expect(engine.begun, ['a', 'a']);
    });

    test('stops no sound of another owner, track or take, and none that '
        'another owner waits for too', () async {
      final song = await take(10);
      final other = await take(20);
      ask(song, 'a');
      ask(song, 'a', owner: 'phone');
      ask(song, 'b', owner: 'tablet unmuted');
      ask(song, 'c', channel: 1);
      ask(other, 'd');
      await settle();

      ask(song, 'e');
      expect(engine.running!.name, 'a');
      for (var i = 0; i < 5; i++) {
        await settle();
        engine.end();
      }
      await settle();

      expect(engine.begun, ['a', 'b', 'c', 'd', 'e']);
    });

    test('keeps a sound that is ready when its owner wants another', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();
      engine.end();
      await settle();
      ask(song, 'b');
      await settle();

      expect(ask(song, 'a').state, RemadeSoundState.ready);
      expect(engine.begun, ['a', 'b']);
    });

    test('an arm is never refused and never waits, and the sound is made '
        'again once the take has its stems', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();
      engine
        ..remakeReady = 1024
        ..stopsAtOnce = false;

      final arming = repo.arm();
      expect(engine.stopping, isTrue);
      expect(ask(song, 'a'), waiting);
      expect((await arming).name, 'ok');
      expect(engine.running, isNotNull);
      engine.end(EngineResult.notReady);
      await settle();
      expect(ask(song, 'a'), waiting);
      await settle();
      expect(engine.begun, ['a']);

      final dir = repo.armedDirectory!;
      writeNativeSidecar(dir);
      writeOpenPart('$dir/master-001.wav', Float32List(4));
      engine.renderProgressAfterBegin = rendering;
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
      await repo.disarm();
      await settle();
      expect(engine.begun, ['a']);

      engine.renderProgress = PerformanceRenderProgress.empty;
      await settle();
      expect(engine.begun, ['a', 'a']);
      expect(logged, isEmpty);
    });

    test('an arm refuses nothing asked for while it records', () async {
      final song = await take(10);
      await repo.arm();

      expect(ask(song, 'a'), waiting);
      await settle();
      expect(engine.begun, isEmpty);
    });

    test('a render of stems stops the work until it has ended', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();
      engine.renderProgressAfterBegin = rendering;

      final done = repo.renderStems(
        song.path,
        poll: const Duration(milliseconds: 1),
      );
      expect(engine.running, isNull);
      await settle();
      expect(engine.begun, hasLength(1));

      engine.renderProgress = PerformanceRenderProgress.empty;
      await done;
      await settle();
      expect(engine.begun, hasLength(2));
    });

    test('a session that opens stops the work until it is open '
        '(SEG-288)', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();

      repo.holdRender();
      expect(engine.running, isNull);
      await settle();
      expect(engine.begun, hasLength(1));

      repo.resumeRender();
      await settle();
      expect(engine.begun, hasLength(2));
    });

    test('begins nothing while a take is finalized', () async {
      final song = await take(10);
      await repo.arm();
      final dir = repo.armedDirectory!;
      writeNativeSidecar(dir);
      writeOpenPart('$dir/master-001.wav', Float32List(4));
      engine.renderProgressAfterBegin = rendering;
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);

      final ending = repo.disarm();
      while (engine.renderProgress != rendering) {
        ask(song, 'a');
        await Future<void>.delayed(Duration.zero);
      }
      await ending;
      expect(engine.begun, isEmpty);

      engine.renderProgress = PerformanceRenderProgress.empty;
      await settle();
      expect(engine.begun, ['a']);
    });

    test('does not make the recorder busy', () async {
      ask(await take(10), 'a');
      await settle();

      expect(engine.running, isNotNull);
      expect(repo.armBusy, isNull);
    });

    test('a rename waits until the work on that take has stopped, and the '
        'sounds go on under the new name', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();
      engine.end();
      await settle();
      final whole = ask(song, 'a');
      ask(song, 'b');
      ask(song, 'c', channel: 1);
      await settle();
      engine.stopsAtOnce = false;
      var renamed = false;

      final renaming = repo
          .renameCapture(song, 'Evening loop')
          .whenComplete(() => renamed = true);
      await settle();
      expect(engine.stopping, isTrue);
      expect(renamed, isFalse);
      expect(Directory(song.path).existsSync(), isTrue);

      engine.end(EngineResult.notReady);
      final after = await renaming;
      await settle();
      expect(engine.running!.dir, after.path);
      expect(engine.running!.name, 'b');
      engine.end();
      await settle();
      expect(engine.running!.dir, after.path);
      expect(engine.running!.name, 'c');
      expect(ask(after, 'a'), whole);
    });

    test('begins nothing on a take whose rename began just before', () async {
      final song = await take(10);
      final looked = Completer<void>();
      var looks = 0;
      repo.dispose();
      repo = build(
        cacheRoot: () async {
          // The first look is for what the last start left.
          if (++looks == 2) await looked.future;
          return cache;
        },
      );
      ask(song, 'a');
      await settle();
      expect(looks, 2);

      lookup = Completer<void>();
      final renaming = repo.renameCapture(song, 'Evening loop');
      looked.complete();
      await settle();
      expect(engine.begun, isEmpty);

      lookup!.complete();
      final after = await renaming;
      await settle();
      expect(engine.running!.dir, after.path);
    });

    test('begins nothing while a take is renamed', () async {
      final song = await take(10);
      lookup = Completer<void>();

      final renaming = repo.renameCapture(song, 'Evening loop');
      ask(song, 'a');
      await settle();
      expect(engine.begun, isEmpty);

      lookup!.complete();
      final after = await renaming;
      await settle();

      expect(engine.running!.dir, after.path);
      expect(engine.begun, hasLength(1));
    });

    test('a rename of another take leaves the work alone', () async {
      final song = await take(10);
      final other = await take(20);
      ask(song, 'a');
      await settle();

      await repo.renameCapture(other, 'Evening loop');
      await settle();

      expect(engine.begun, hasLength(1));
      expect(engine.running, isNotNull);
    });

    test('a delete waits for the work on that take, and removes its sounds '
        'and no others', () async {
      final song = await take(10);
      final other = await take(20);
      ask(other, 'a');
      await settle();
      engine.end();
      await settle();
      ask(song, 'a');
      await settle();
      engine.end();
      await settle();
      ask(song, 'b');
      ask(song, 'c', channel: 1);
      await settle();
      engine.stopsAtOnce = false;

      final deleting = repo.deleteCapture(song);
      await settle();
      expect(engine.stopping, isTrue);
      expect(Directory(song.path).existsSync(), isTrue);
      engine.end();
      await deleting;
      await settle();

      expect(Directory(song.path).existsSync(), isFalse);
      expect(engine.begun, ['a', 'a', 'b']);
      expect(kept(), [ask(other, 'a').file]);
    });

    test('a delete that is refused keeps the sounds', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();
      final hold = repo.holdArm();

      await expectLater(
        repo.deleteCapture(song),
        throwsA(isA<PerformanceCaptureBusy>()),
      );
      hold.release();
      await settle();

      expect(engine.running!.dir, song.path);
      expect(engine.begun, hasLength(2));
    });

    test('a discard removes the sounds of that take', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();
      engine.end();
      await settle();

      await repo.discardUnfinalized(song.path);

      expect(kept(), isEmpty);
    });

    test('one that failed is tried again when it is asked for some seconds '
        'later, and never by itself', () async {
      final song = await take(10);
      ask(song, 'a');
      ask(song, 'b', channel: 1);
      await settle();
      engine.end(EngineResult.invalid);
      await settle();
      expect(engine.running!.name, 'b');
      engine.end();
      await settle();
      expect(logged, [contains('has no remade sound of a track: invalid')]);

      // Asked for all the time.
      for (var i = 0; i < 4; i++) {
        clock = clock.add(const Duration(seconds: 1));
        expect(ask(song, 'a'), failed);
      }
      await settle();
      expect(engine.begun, ['a', 'b']);

      clock = clock.add(const Duration(seconds: 1));
      expect(engine.begun, ['a', 'b']);
      expect(ask(song, 'a'), waiting);
      await settle();
      expect(engine.begun, ['a', 'b', 'a']);
    });

    test('one that failed is tried again when it is asked for after another '
        'take changed', () async {
      final song = await take(10);
      final other = await take(20);
      ask(song, 'a');
      await settle();
      engine.end(EngineResult.device);
      await settle();
      expect(ask(song, 'a'), failed);

      await repo.renameCapture(other, 'Evening loop');
      await settle();
      expect(engine.begun, ['a']);

      expect(ask(song, 'a'), waiting);
      await settle();
      expect(engine.begun, ['a', 'a']);
    });

    test('fails when the engine does not begin it or writes no file', () async {
      final song = await take(10);
      engine.beginResult = EngineResult.invalid;
      ask(song, 'a');
      await settle();
      expect(ask(song, 'a'), failed);

      engine.beginResult = EngineResult.ok;
      ask(song, 'b');
      await settle();
      final out = engine.running!.out;
      engine.end();
      File(out).deleteSync();
      expect(ask(song, 'b'), failed);
    });

    test('fails without a cache folder', () async {
      repo.dispose();
      repo = build(cacheRoot: () async => throw const FileSystemException());
      final song = await take(10);
      ask(song, 'a');
      await settle();

      expect(ask(song, 'a'), failed);
      expect(engine.begun, isEmpty);
    });

    test('takes no space that a new take needs', () async {
      final song = await take(10);
      final needed =
          repo.minimumFreeBytesToArm +
          PerformanceRepository.lowDiskThresholdBytes;
      // The header and 6000 frames of 8 bytes.
      engine.freeBytes = needed + 48043;
      ask(song, 'a');
      await settle();
      expect(
        ask(song, 'a'),
        const RemadeSound(state: RemadeSoundState.noRoom, total: 6000),
      );
      expect(engine.begun, isEmpty);

      engine.freeBytes = needed + 48044;
      clock = clock.add(const Duration(seconds: 5));
      expect(ask(song, 'a'), waiting);
      await settle();
      expect(engine.begun, ['a']);
    });

    test('takes the space of the sounds asked for longest ago', () async {
      final song = await take(10);
      for (final name in ['a', 'b', 'c']) {
        ask(song, name);
        await settle();
        engine.end();
        await settle();
        clock = clock.add(const Duration(seconds: 40));
      }
      final a = File('$cache/remade/0.wav');
      final b = File('$cache/remade/1.wav');
      final c = File('$cache/remade/2.wav');
      final needed =
          repo.minimumFreeBytesToArm +
          PerformanceRepository.lowDiskThresholdBytes +
          48044;

      // Each file that goes leaves its space, and one is enough.
      engine.freeNow = () => a.existsSync() ? needed - 1 : needed;
      ask(song, 'd');
      await settle();
      expect(engine.begun.last, 'd');
      expect((a.existsSync(), b.existsSync()), (false, true));
      engine.end();
      await settle();

      // One that was asked for in the last minute stays.
      engine.freeNow = () => needed - 1;
      ask(song, 'e');
      await settle();
      expect(ask(song, 'e').state, RemadeSoundState.noRoom);
      expect((b.existsSync(), c.existsSync()), (false, true));
    });

    test('makes one again whose file is gone', () async {
      final song = await take(10);
      ask(song, 'a');
      await settle();
      engine.end();
      await settle();
      File(ask(song, 'a').file!).deleteSync();

      expect(ask(song, 'a'), waiting);
      await settle();
      expect(engine.begun, ['a', 'a']);
    });

    test('the start of the app removes the sounds of the last one, and none '
        'of this one', () async {
      File('$cache/remade/0.wav').createSync(recursive: true);
      File('$cache/other').createSync();
      final song = await take(10);

      await repo.runBootRecovery();
      await settle();
      expect(kept(), isEmpty);
      expect(File('$cache/other').existsSync(), isTrue);

      ask(song, 'a');
      await settle();
      engine.end();
      await settle();
      await repo.runBootRecovery();
      await settle();
      expect(kept(), [ask(song, 'a').file]);
    });

    group('above 2 GB', () {
      const gigabyte = 1024 * 1024 * 1024;

      /// Makes the sound [name] of [song], a file of [bytes].
      Future<void> make(CaptureSummary song, String name, int bytes) async {
        ask(song, name);
        await settle();
        engine.end(EngineResult.ok, bytes);
        await settle();
      }

      void later() => clock = clock.add(const Duration(minutes: 1));

      test('removes the sound asked for longest ago', () async {
        final song = await take(10);
        await make(song, 'a', gigabyte);
        await make(song, 'b', gigabyte);
        later();
        final a = ask(song, 'a').file!;
        final b = '${File(a).parent.path}/1.wav';
        expect(kept(), unorderedEquals([a, b]));

        later();
        await make(song, 'c', gigabyte);

        expect(kept(), unorderedEquals([a, ask(song, 'c').file]));
        expect(ask(song, 'b'), waiting);
      });

      test('keeps one that is asked for again and again', () async {
        final song = await take(10);
        await make(song, 'a', gigabyte);
        for (var i = 0; i < 2; i++) {
          clock = clock.add(const Duration(seconds: 50));
          ask(song, 'a');
        }
        engine.freeBytes = 0;

        ask(song, 'b', channel: 1);
        await settle();
        expect(ask(song, 'b', channel: 1).state, RemadeSoundState.noRoom);
        expect(ask(song, 'a').state, RemadeSoundState.ready);
      });

      test('keeps those that were asked for in the last minute', () async {
        final song = await take(10);
        await make(song, 'a', gigabyte);
        clock = clock.add(const Duration(seconds: 59));
        await make(song, 'b', gigabyte);
        await make(song, 'c', gigabyte);

        expect(kept(), hasLength(3));
      });

      test('keeps the only one, and the one that is being made', () async {
        final song = await take(10);
        await make(song, 'a', 3 * gigabyte);
        final a = ask(song, 'a').file!;
        later();
        ask(song, 'b');
        await settle();
        expect(kept(), unorderedEquals([a, '${engine.running!.out}.part']));

        later();
        ask(song, 'c', channel: 1);
        engine.end();
        await settle();
        expect(File(a).existsSync(), isFalse);
      });
    });

    test('ends with the repository', () async {
      final song = await take(10);
      ask(song, 'a');
      ask(song, 'b', channel: 1);
      await settle();

      repo.dispose();
      await settle();

      expect(engine.running, isNull);
      expect(engine.begun, ['a']);
      expect(logged, isEmpty);
    });
  });
}
