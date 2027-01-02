import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:performance_repository/src/take_recovery.dart'
    show afterCheckpointFolder;
import 'package:segno_engine/segno_engine.dart' hide EngineResult;
import 'package:segno_engine/segno_engine.dart' as native show EngineResult;

import 'helpers/fake_performance_engine.dart';
import 'helpers/fake_storage_io.dart';
import 'helpers/native_capture_fixture.dart';

void main() {
  late Directory tempDir;
  late FakePerformanceEngine engine;
  late PerformanceRepository repo;
  late String bootId;
  late DateTime clock;
  late List<String> logged;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('segno_recovery');
    engine = FakePerformanceEngine();
    bootId = 'boot-a';
    logged = [];
    clock = DateTime(2026, 11, 3, 18);
    repo = PerformanceRepository(
      storageIo: fakeStorageIo,
      guards: GuardRegistry(),
      engine: engine,
      exportsRoot: () async => '${tempDir.path}/exports',
      now: () => clock,
      bootId: () => bootId,
      log: logged.add,
    );
  });

  tearDown(() {
    repo.dispose();
    tempDir.deleteSync(recursive: true);
  });

  /// [count] stereo frames whose samples are all different and exact in
  /// float32, starting at frame [from].
  Float32List stereo(int count, {int from = 0}) => Float32List.fromList([
    for (var i = 2 * from; i < 2 * (from + count); i++) i / 4096,
  ]);

  String seed(String slug) {
    final dir = '${tempDir.path}/exports/$slug';
    Directory(dir).createSync(recursive: true);
    return dir;
  }

  Map<String, dynamic> manifestOf(String dir) =>
      jsonDecode(File('$dir/performance.json').readAsStringSync())
          as Map<String, dynamic>;

  List<TakePart> partsOf(String dir) => [
    for (final p in manifestOf(dir)['parts'] as List<dynamic>)
      TakePart.fromJson(p as Map<String, dynamic>),
  ];

  Uint8List payloadBytes(String path) =>
      Uint8List.sublistView(File(path).readAsBytesSync(), 84);

  Float32List payload(String path) =>
      Float32List.view(Uint8List.fromList(payloadBytes(path)).buffer);

  Map<String, dynamic> openEntry(int index, int frames, {int channels = 2}) => {
    'index': index,
    'file': 'master-${index.toString().padLeft(3, '0')}.wav',
    'frames': frames,
    'bytes': 84 + frames * 4 * channels,
    'overs': 0,
  };

  void checkpoint(
    String dir, {
    required List<Map<String, dynamic>> master,
    String boot = 'boot-a',
    int generation = -1,
    int slot = 0,
    int sequence = 1,
    int eventsBytes = 0,
    int logOverruns = 0,
    List<Map<String, dynamic>> layers = const [],
  }) => writeCheckpointSlot(
    dir,
    digest: fakeDigest,
    streams: [(stream: 0, channels: 2, parts: master)],
    bootId: boot,
    volumeGeneration: generation,
    slot: slot,
    sequence: sequence,
    eventsBytes: eventsBytes,
    logOverruns: logOverruns,
    layers: layers,
  );

  group('a stopped take', () {
    test('keeps the parts the drain sealed, as recorded, and changes no '
        'other file', () async {
      await repo.arm();
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
      final dir = repo.armedDirectory!;
      final recorded = <Map<String, dynamic>>[];
      for (final (index, frames) in [(1, 3), (2, 3), (3, 1)]) {
        final file = 'master-00$index.wav';
        writeSealedPart('$dir/$file', stereo(frames), index: index);
        recorded.add({
          'stream': 0,
          'index': index,
          'file': file,
          'frames': frames,
          'bytes': 84 + frames * 8,
          'overs': index - 1,
          // Not the stand-in digest of the bytes: a kept record is not
          // recomputed.
          'sha256': '$index' * 64,
        });
      }
      writeNativeSidecar(dir, captureFrames: 7);
      final sidecar = manifestOf(dir)..['parts'] = recorded;
      File('$dir/performance.json').writeAsStringSync(jsonEncode(sidecar));
      checkpoint(
        dir,
        master: [for (final r in recorded) Map<String, dynamic>.of(r)],
      );
      Map<String, List<int>> others() => {
        for (final f in Directory(dir).listSync())
          if (f is File &&
              !f.path.endsWith('/performance.json') &&
              !f.path.endsWith('/arm-snapshot.json'))
            f.path: f.readAsBytesSync(),
      };
      final before = others();

      await repo.disarm();

      expect(manifestOf(dir)['finalized'], isTrue);
      expect([for (final p in partsOf(dir)) p.toJson()], recorded);
      expect(manifestOf(dir)['overs'], 3);
      expect(manifestOf(dir)['capture_frames'], 7);
      expect(others(), before);
    });

    test('whose last write failed keeps only the frames that reached the '
        'file, digested again', () async {
      await repo.arm();
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
      final dir = repo.armedDirectory!;
      // Sealed for five frames; only three reached the file.
      writeSealedPart('$dir/master-001.wav', stereo(5));
      File('$dir/master-001.wav').openSync(mode: FileMode.append)
        ..truncateSync(84 + 3 * 8)
        ..closeSync();
      writeNativeSidecar(dir, captureFrames: 5);
      final sidecar = manifestOf(dir)
        ..['parts'] = [
          {
            'stream': 0,
            'index': 1,
            'file': 'master-001.wav',
            'frames': 5,
            'bytes': 84 + 5 * 8,
            'overs': 0,
            'sha256': 'f' * 64,
          },
        ]
        ..['stopped_early'] = 'disk_full';
      File('$dir/performance.json').writeAsStringSync(jsonEncode(sidecar));

      await repo.disarm();

      final part = partsOf(dir).single;
      expect((part.frames, part.bytes), (3, 84 + 24));
      expect(part.sha256, fakeDigest(payloadBytes('$dir/master-001.wav')));
      expect(partSizes('$dir/master-001.wav'), (84 - 8 + 24, 24));
      expect(manifestOf(dir)['capture_frames'], 3);
      expect(manifestOf(dir)['stopped_early'], 'disk_full');
    });
  });

  test('a Stop ends every stream at the frame the shortest one holds, and '
      'drops a part wholly past it', () async {
    await repo.arm();
    clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
    final dir = repo.armedDirectory!;
    writeSealedPart('$dir/master-001.wav', stereo(3));
    writeSealedPart('$dir/master-002.wav', stereo(2, from: 3), index: 2);
    writeSealedPart('$dir/input-0-001.wav', stereo(3), stream: 1);
    writeNativeSidecar(dir, captureFrames: 5, capturedInputs: [0]);

    await repo.disarm();

    expect(manifestOf(dir)['capture_frames'], 3);
    expect(payload('$dir/master-001.wav'), stereo(3));
    expect(File('$dir/master-002.wav').existsSync(), isFalse);
  });

  group('recovery', () {
    /// A stereo take whose checkpoint says 1000 frames while its open part
    /// holds 1500.
    String seedAhead(String slug, {int generation = -1}) {
      final dir = seed(slug);
      writeOpenPart('$dir/master-001.wav', stereo(1500));
      writeNativeSidecar(dir, captureFrames: 1500);
      checkpoint(dir, master: [openEntry(1, 1000)], generation: generation);
      return dir;
    }

    test('after a restart of the console trusts only the checkpoint', () async {
      final dir = seedAhead('perf-power-cut');
      bootId = 'boot-b';

      await repo.recoverCapture(dir);

      expect(File('$dir/master-001.wav').lengthSync(), 84 + 8 * 1000);
      expect(partSizes('$dir/master-001.wav'), (84 - 8 + 8000, 8000));
      expect(payload('$dir/master-001.wav'), stereo(1000));
      final part = partsOf(dir).single;
      expect(part.frames, 1000);
      expect(part.sha256, fakeDigest(payloadBytes('$dir/master-001.wav')));
      expect(manifestOf(dir)['capture_frames'], 1000);
      expect(manifestOf(dir)['finalized'], isTrue);
    });

    test(
      'in the same boot on Internal keeps every frame the files hold',
      () async {
        final dir = seedAhead('perf-app-crash');

        await repo.recoverCapture(dir);

        expect(partSizes('$dir/master-001.wav'), (84 - 8 + 12000, 12000));
        expect(partsOf(dir).single.frames, 1500);
        expect(manifestOf(dir)['capture_frames'], 1500);
      },
    );

    test('in the same boot but on a volume mounted again trusts only the '
        'checkpoint', () async {
      final dir = seedAhead('perf-remounted', generation: 3);

      await repo.recoverCapture(dir);

      expect(partSizes('$dir/master-001.wav'), (84 - 8 + 8000, 8000));
      expect(manifestOf(dir)['finalized'], isTrue);
    });

    test('drops a part opened after the checkpoint and cuts back one sealed '
        'after it, counting its overs again', () async {
      final dir = seed('perf-rollover');
      final first = stereo(1200)
        ..[10] = 1.5
        ..[2100] = -2.0;
      writeSealedPart('$dir/master-001.wav', first);
      writeOpenPart('$dir/master-002.wav', stereo(300, from: 1200), index: 2);
      writeNativeSidecar(dir, captureFrames: 1500);
      checkpoint(dir, master: [openEntry(1, 1000)]);
      bootId = 'boot-b';

      await repo.recoverCapture(dir);

      expect(File('$dir/master-002.wav').existsSync(), isFalse);
      expect(partSizes('$dir/master-001.wav'), (84 - 8 + 8000, 8000));
      expect(
        payload('$dir/master-001.wav'),
        Float32List.sublistView(first, 0, 2000),
      );
      final part = partsOf(dir).single;
      expect((part.index, part.frames, part.overs), (1, 1000, 1));
      expect(part.sha256, fakeDigest(payloadBytes('$dir/master-001.wav')));
      expect(manifestOf(dir)['overs'], 1);
    });

    test('ends every stream at the frame the shortest one holds', () async {
      final dir = seed('perf-uneven');
      writeOpenPart('$dir/master-001.wav', stereo(10));
      writeOpenPart('$dir/input-0-001.wav', stereo(7), stream: 1);
      writeNativeSidecar(dir, capturedInputs: const [0], captureFrames: 10);

      await repo.recoverCapture(dir);

      expect(
        [for (final p in partsOf(dir)) (p.file, p.frames)],
        [('master-001.wav', 7), ('input-0-001.wav', 7)],
      );
      expect(manifestOf(dir)['capture_frames'], 7);
    });

    test("ends every stream at the frame the shortest one holds, an input's "
        'raw recording (#1805) included', () async {
      const raw = PerfTarget.rawStreamBase;
      final dir = seed('perf-uneven-raw');
      writeOpenPart('$dir/master-001.wav', stereo(10));
      writeOpenPart('$dir/input-0-001.wav', stereo(9), stream: 1);
      final mono = Float32List.fromList([for (var i = 0; i < 7; i++) -i / 64]);
      writeOpenPart('$dir/input-raw-0-001.wav', mono, channels: 1, stream: raw);
      writeNativeSidecar(
        dir,
        capturedInputs: const [0],
        rawInputs: const [0],
        captureFrames: 10,
      );

      await repo.recoverCapture(dir);

      expect(
        [for (final p in partsOf(dir)) (p.stream, p.file, p.frames, p.bytes)],
        [
          (0, 'master-001.wav', 7, 84 + 7 * 8),
          (1, 'input-0-001.wav', 7, 84 + 7 * 8),
          (raw, 'input-raw-0-001.wav', 7, 84 + 7 * 4),
        ],
      );
      expect(partSizes('$dir/input-raw-0-001.wav'), (84 - 8 + 28, 28));
      expect(payload('$dir/input-raw-0-001.wav'), mono);
      expect(
        partsOf(dir).last.sha256,
        fakeDigest(payloadBytes('$dir/input-raw-0-001.wav')),
      );
      expect(manifestOf(dir)['capture_frames'], 7);
      expect(manifestOf(dir)['finalized'], isTrue);
    });

    test('an input recorded raw only, never monitored (#1805), is kept with '
        'the rest', () async {
      const raw = PerfTarget.rawStreamBase;
      final dir = seed('perf-raw-only');
      writeOpenPart('$dir/master-001.wav', stereo(5));
      writeOpenPart(
        '$dir/input-raw-1-001.wav',
        Float32List(5),
        channels: 1,
        stream: raw + 1,
      );
      writeNativeSidecar(dir, rawInputs: const [1], captureFrames: 5);

      await repo.recoverCapture(dir);

      expect(
        [for (final p in partsOf(dir)) (p.stream, p.file, p.frames)],
        [(0, 'master-001.wav', 5), (raw + 1, 'input-raw-1-001.wav', 5)],
      );
      expect(manifestOf(dir)['finalized'], isTrue);
    });

    test('a take whose sidecar was lost keeps its raw inputs (#1805), from '
        'its checkpoint', () async {
      const raw = PerfTarget.rawStreamBase;
      final dir = seed('perf-no-sidecar-raw');
      writeOpenPart('$dir/master-001.wav', stereo(6));
      writeOpenPart('$dir/input-1-001.wav', stereo(6), stream: 2);
      writeOpenPart(
        '$dir/input-raw-1-001.wav',
        Float32List(6),
        channels: 1,
        stream: raw + 1,
      );
      Map<String, dynamic> entry(String file, int channels) => {
        'index': 1,
        'file': file,
        'frames': 4,
        'bytes': 84 + 4 * 4 * channels,
        'overs': 0,
      };
      writeCheckpointSlot(
        dir,
        digest: fakeDigest,
        streams: [
          (stream: 0, channels: 2, parts: [openEntry(1, 4)]),
          (stream: 2, channels: 2, parts: [entry('input-1-001.wav', 2)]),
          (
            stream: raw + 1,
            channels: 1,
            parts: [entry('input-raw-1-001.wav', 1)],
          ),
        ],
      );
      bootId = 'boot-b';

      await repo.recoverCapture(dir);

      final manifest = manifestOf(dir);
      expect(manifest['finalized'], isTrue);
      expect(manifest['channel_layout'], {
        'master_channels': 2,
        'captured_inputs': [1],
        'raw_inputs': [1],
      });
      expect(
        [for (final p in partsOf(dir)) (p.file, p.frames)],
        [
          ('master-001.wav', 4),
          ('input-1-001.wav', 4),
          ('input-raw-1-001.wav', 4),
        ],
      );
      expect(partSizes('$dir/input-raw-1-001.wav'), (84 - 8 + 16, 16));
    });

    test('cuts the event log and the layers back to the checkpoint when it '
        'trusts only that', () async {
      final dir = seed('perf-log');
      writeOpenPart('$dir/master-001.wav', stereo(20));
      File('$dir/events.log').writeAsBytesSync(List.filled(64, 7));
      writeNativeSidecar(
        dir,
        captureFrames: 20,
        layers: [
          layerEntry('layer-0-1.pcm'),
          layerEntry('layer-1-2.pcm', channel: 1),
        ],
      );
      checkpoint(
        dir,
        master: [openEntry(1, 20)],
        eventsBytes: 40,
        layers: [layerEntry('layer-0-1.pcm')],
      );
      bootId = 'boot-b';

      await repo.recoverCapture(dir);

      expect(File('$dir/events.log').lengthSync(), 40);
      final manifest = manifestOf(dir);
      expect(manifest['layers'], [layerEntry('layer-0-1.pcm')]);
      expect(manifest['layers_dropped'], 1);
    });

    test('describes every layer the checkpoint lists, and the log entries '
        'lost, when the sidecar is older', () async {
      final dir = seed('perf-older-sidecar');
      writeOpenPart('$dir/master-001.wav', stereo(20));
      writeNativeSidecar(
        dir,
        captureFrames: 10,
        layers: [layerEntry('layer-0-1.pcm')],
      );
      final layers = [
        layerEntry('layer-0-1.pcm'),
        layerEntry('restore-0-1.pcm', kind: 1, restoreId: 1, heardMask: 1),
        layerEntry('played-1-9-2.pcm', channel: 1, kind: 2),
      ];
      checkpoint(
        dir,
        master: [openEntry(1, 20)],
        logOverruns: 3,
        layers: layers,
      );
      bootId = 'boot-b';

      await repo.recoverCapture(dir);

      final manifest = manifestOf(dir);
      expect(manifest['layers'], layers);
      expect(manifest['log_overruns'], 3);
      expect(manifest.containsKey('layers_dropped'), isFalse);
    });

    test('ends at the checkpoint when the app was killed in this boot and the '
        'sidecar does not read', () async {
      final dir = seed('perf-torn-sidecar');
      writeOpenPart('$dir/master-001.wav', stereo(20));
      File('$dir/events.log').writeAsBytesSync(List.filled(64, 7));
      File('$dir/performance.json').writeAsStringSync('{"sample_rate": 48');
      checkpoint(
        dir,
        master: [openEntry(1, 12)],
        eventsBytes: 40,
        logOverruns: 2,
        layers: [layerEntry('layer-0-1.pcm')],
      );

      await repo.recoverCapture(dir);

      final manifest = manifestOf(dir);
      expect(manifest['capture_frames'], 12);
      expect(payload('$dir/master-001.wav'), stereo(12));
      expect(File('$dir/events.log').lengthSync(), 40);
      expect(manifest['layers'], [layerEntry('layer-0-1.pcm')]);
      expect(manifest['log_overruns'], 2);
      final aside = '$dir/$afterCheckpointFolder';
      expect(payload('$aside/master-001.wav'), stereo(8, from: 12));
      expect(File('$aside/events.log').lengthSync(), 64);
    });

    test('does not report log entries lost after the checkpoint it ends at, '
        'which the sidecar counted', () async {
      final dir = seed('perf-later-overruns');
      writeOpenPart('$dir/master-001.wav', stereo(20));
      writeNativeSidecar(dir, captureFrames: 20);
      final sidecar = manifestOf(dir)..['log_overruns'] = 3;
      File('$dir/performance.json').writeAsStringSync(jsonEncode(sidecar));
      checkpoint(dir, master: [openEntry(1, 12)]);
      bootId = 'boot-b';

      await repo.recoverCapture(dir);

      expect(manifestOf(dir).containsKey('log_overruns'), isFalse);
    });

    group('a take an older build was recording', () {
      // Its slots are version 1, with only the names of the layer files.
      void oldSlot(String dir) {
        const covered =
            '{"version": 1, "sequence": 4, "layers": ["layer-0-1.pcm"], ';
        final checksum = fakeDigest(utf8.encode(covered));
        File('$dir/checkpoint-a.json')
            .writeAsStringSync('$covered"checksum": "$checksum"}');
      }

      test('is recovered from its files and its sidecar', () async {
        final dir = seed('perf-older-build');
        writeOpenPart('$dir/master-001.wav', stereo(20));
        File('$dir/layer-0-1.pcm').writeAsBytesSync(List.filled(192, 1));
        writeNativeSidecar(
          dir,
          captureFrames: 20,
          layers: [layerEntry('layer-0-1.pcm')],
        );
        oldSlot(dir);
        bootId = 'boot-b';

        await repo.recoverCapture(dir);

        final manifest = manifestOf(dir);
        expect(manifest['finalized'], isTrue);
        expect(manifest['capture_frames'], 20);
        expect(manifest['layers'], [layerEntry('layer-0-1.pcm')]);
        expect(File('$dir/layer-0-1.pcm').existsSync(), isTrue);
      });

      test('is left as it is, whole, when its sidecar was lost too', () async {
        final dir = seed('perf-older-build-bare');
        writeOpenPart('$dir/master-001.wav', stereo(20));
        oldSlot(dir);
        final before = File('$dir/master-001.wav').readAsBytesSync();

        await repo.recoverCapture(dir);

        expect(File('$dir/performance.json').existsSync(), isFalse);
        expect(File('$dir/checkpoint-a.json').existsSync(), isTrue);
        expect(File('$dir/master-001.wav').readAsBytesSync(), before);
        expect(logged.single, contains('not finalized'));
      });
    });

    test('in the same boot keeps the event log and every layer', () async {
      final dir = seed('perf-log-kept');
      writeOpenPart('$dir/master-001.wav', stereo(20));
      File('$dir/events.log').writeAsBytesSync(List.filled(64, 7));
      writeNativeSidecar(
        dir,
        captureFrames: 20,
        layers: [layerEntry('layer-0-1.pcm')],
      );
      checkpoint(dir, master: [openEntry(1, 20)], eventsBytes: 40);

      await repo.recoverCapture(dir);

      expect(File('$dir/events.log').lengthSync(), 64);
      expect(manifestOf(dir)['layers'], hasLength(1));
      expect(manifestOf(dir).containsKey('layers_dropped'), isFalse);
    });

    test('a take whose sidecar was lost is found and recovered from its '
        'checkpoint', () async {
      final dir = seed('perf-no-sidecar');
      writeOpenPart('$dir/master-001.wav', stereo(6));
      checkpoint(
        dir,
        master: [openEntry(1, 4)],
        layers: [layerEntry('layer-0-1.pcm')],
      );
      bootId = 'boot-b';

      expect((await repo.findUnfinalized()).map((c) => c.directory), [dir]);
      await repo.recoverCapture(dir);

      final manifest = manifestOf(dir);
      expect(manifest['finalized'], isTrue);
      expect(manifest['sample_rate'], 48000);
      expect(manifest['channel_layout'], {
        'master_channels': 2,
        'captured_inputs': <int>[],
        'raw_inputs': <int>[],
      });
      expect(manifest['capture_frames'], 4);
      expect(manifest['take_id'], zeroTakeId);
      expect(manifest['layers'], [layerEntry('layer-0-1.pcm')]);
      expect(manifest.containsKey('layers_dropped'), isFalse);
      expect(partsOf(dir).single.frames, 4);
    });

    test('falls back to the older slot when the newer one is torn', () async {
      final dir = seed('perf-torn-slot');
      writeOpenPart('$dir/master-001.wav', stereo(900));
      writeNativeSidecar(dir, captureFrames: 900);
      checkpoint(dir, master: [openEntry(1, 500)]);
      checkpoint(dir, master: [openEntry(1, 800)], slot: 1, sequence: 2);
      final torn = File('$dir/checkpoint-b.json');
      final bytes = torn.readAsBytesSync()..[40] ^= 1;
      torn.writeAsBytesSync(bytes);
      bootId = 'boot-b';

      await repo.recoverCapture(dir);

      expect(partsOf(dir).single.frames, 500);
    });

    test("never touches a file that is not one of the take's parts, and "
        'leaves its stream out', () async {
      final dir = seed('perf-stranger');
      writeOpenPart('$dir/master-001.wav', stereo(8));
      writeOpenPart('$dir/input-0-001.wav', stereo(3), stream: 1);
      // Another take's part under this stream's name.
      final stranger = File('$dir/input-0-001.wav').readAsBytesSync()..[44] = 9;
      File('$dir/input-0-001.wav').writeAsBytesSync(stranger);
      writeNativeSidecar(dir, capturedInputs: const [0], captureFrames: 8);

      await repo.recoverCapture(dir);

      expect(File('$dir/input-0-001.wav').readAsBytesSync(), stranger);
      expect(
        [for (final p in partsOf(dir)) (p.file, p.frames)],
        [('master-001.wav', 8)],
      );
    });

    test(
      'with neither a sidecar nor a checkpoint leaves the take as it is',
      () async {
        final dir = seed('perf-unknown');
        writeOpenPart('$dir/master-001.wav', stereo(4), tornBytes: 3);
        final before = File('$dir/master-001.wav').readAsBytesSync();

        await repo.recoverCapture(dir);

        expect(File('$dir/master-001.wav').readAsBytesSync(), before);
        expect(File('$dir/performance.json').existsSync(), isFalse);
      },
    );

    test(
      'with a checkpoint of another take leaves the take as it is',
      () async {
        final dir = seed('perf-mixed');
        writeOpenPart('$dir/master-001.wav', stereo(4));
        writeNativeSidecar(dir, captureFrames: 4);
        writeCheckpointSlot(
          dir,
          digest: fakeDigest,
          takeId: 'ff' * 16,
          streams: [
            (stream: 0, channels: 2, parts: [openEntry(1, 4)]),
          ],
        );

        await repo.runBootRecovery();

        expect(repo.unrecoveredTakes, [dir]);
        expect(partSizes('$dir/master-001.wav'), (0, 0));
      },
    );
  });

  group('recovery, refused', () {
    for (final (name, captured, raw) in [
      ('names an input twice', const [0], const [0, 0]),
      ('names a negative input', const [0], const [-1]),
      ('lists a captured input twice', const [0, 0], const [0]),
    ]) {
      test('a sidecar whose layout (#1805) $name is left as it is, '
          'reported', () async {
        final dir = seed('perf-raw-layout');
        writeOpenPart('$dir/master-001.wav', stereo(4));
        writeNativeSidecar(
          dir,
          capturedInputs: captured,
          rawInputs: raw,
          captureFrames: 4,
        );

        await repo.runBootRecovery();

        expect(repo.unrecoveredTakes, [dir]);
        expect(partSizes('$dir/master-001.wav'), (0, 0));
      });
    }

    test('a part sealed with frames that never reached it ends its stream; '
        'a later part is not joined on early', () async {
      final dir = seed('perf-short-middle');
      writeSealedPart('$dir/master-001.wav', stereo(5));
      File('$dir/master-001.wav').openSync(mode: FileMode.append)
        ..truncateSync(84 + 3 * 8)
        ..closeSync();
      writeOpenPart('$dir/master-002.wav', stereo(4, from: 5), index: 2);
      writeNativeSidecar(dir, captureFrames: 9);

      await repo.recoverCapture(dir);

      expect(
        [for (final p in partsOf(dir)) (p.file, p.frames)],
        [('master-001.wav', 3)],
      );
      expect(manifestOf(dir)['capture_frames'], 3);
    });

    test('a discarded take is hidden before it is deleted, and a hidden '
        'directory is never found as a take', () async {
      final dir = seed('perf-discarded');
      writeOpenPart('$dir/master-001.wav', stereo(4));
      checkpoint(dir, master: [openEntry(1, 4)]);
      // A discard a cut stopped after the sidecar went: only a slot is left.
      final half = seed('.perf-half${PerformanceRepository.deletingSuffix}');
      checkpoint(half, master: [openEntry(1, 4)]);

      expect((await repo.findUnfinalized()).map((c) => c.directory), [dir]);
      await repo.discardUnfinalized(dir);

      expect(Directory(dir).existsSync(), isFalse);
      expect(
        Directory(
          '${tempDir.path}/exports/.perf-discarded'
          '${PerformanceRepository.deletingSuffix}',
        ).existsSync(),
        isFalse,
      );
      expect(await repo.findUnfinalized(), isEmpty);

      // A leftover of an earlier discard of the same name goes first.
      final again = seed('perf-half');
      await repo.discardUnfinalized(again);
      expect(Directory(again).existsSync(), isFalse);
      expect(Directory(half).existsSync(), isFalse);
    });

    test('a stream the checkpoint does not list leaves the take as it is when '
        'only the checkpoint is trusted', () async {
      final dir = seed('perf-unlisted-stream');
      writeOpenPart('$dir/master-001.wav', stereo(8));
      writeOpenPart('$dir/input-0-001.wav', stereo(8), stream: 1);
      writeNativeSidecar(dir, capturedInputs: const [0], captureFrames: 8);
      checkpoint(dir, master: [openEntry(1, 6)]);
      bootId = 'boot-b';
      final before = File('$dir/master-001.wav').readAsBytesSync();

      await repo.recoverCapture(dir);

      expect(manifestOf(dir)['finalized'], isFalse);
      expect(File('$dir/master-001.wav').readAsBytesSync(), before);
    });

    test(
      'a header naming part 0 is not a part: its stream ends before it',
      () async {
        final dir = seed('perf-index-zero');
        writeOpenPart('$dir/master-001.wav', stereo(4));
        writeOpenPart('$dir/master-002.wav', stereo(4), index: 0);
        writeNativeSidecar(dir, captureFrames: 8);

        await repo.recoverCapture(dir);

        expect(partsOf(dir).single.frames, 4);
        expect(File('$dir/master-002.wav').existsSync(), isTrue);
      },
    );

    test('a take whose sidecar was lost and whose parts are not its own keeps '
        'the length its checkpoint names', () async {
      final dir = seed('perf-lost-all');
      writeOpenPart('$dir/master-001.wav', stereo(4));
      File('$dir/master-001.wav').openSync(mode: FileMode.append)
        ..setPositionSync(44)
        ..writeFromSync([9])
        ..closeSync();
      checkpoint(dir, master: [openEntry(1, 4)]);

      await repo.recoverCapture(dir);

      expect(manifestOf(dir)['capture_frames'], 4);
      expect(manifestOf(dir)['parts'], isEmpty);
    });

    test('a Stop whose finalize fails leaves the repository free to record, '
        'and the take for the next start', () async {
      final unreadable = PerformanceRepository(
        storageIo: unreadableStorageIo,
        guards: GuardRegistry(),
        engine: engine,
        exportsRoot: () async => '${tempDir.path}/exports',
        now: () => clock,
        bootId: () => bootId,
      );
      addTearDown(unreadable.dispose);
      await unreadable.arm();
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
      final dir = unreadable.armedDirectory!;
      writeOpenPart('$dir/master-001.wav', stereo(4));
      writeNativeSidecar(dir, captureFrames: 4);

      await expectLater(
        unreadable.disarm(),
        throwsA(isA<FileSystemException>()),
      );

      expect(unreadable.armedDirectory, isNull);
      expect(manifestOf(dir)['finalized'], isFalse);
      expect(await unreadable.arm(), EngineResult.ok);
      expect(unreadable.armedDirectory, isNot(dir));
    });

    test('a take with no id and no part finalizes as it was, keeping its '
        'length for the stems', () async {
      final dir = seed('perf-no-audio');
      writeNativeSidecar(dir, captureFrames: 4800, takeId: null);

      await repo.recoverCapture(dir);

      final manifest = manifestOf(dir);
      expect(manifest['finalized'], isTrue);
      expect(manifest['capture_frames'], 4800);
      expect(manifest.containsKey('parts'), isFalse);
    });

    test('a take with no id but a part is left as it is: nothing says the '
        'part is its own', () async {
      final dir = seed('perf-no-id');
      writeOpenPart('$dir/master-001.wav', stereo(4), tornBytes: 2);
      writeNativeSidecar(dir, captureFrames: 4, takeId: null);
      final before = File('$dir/master-001.wav').readAsBytesSync();

      await repo.recoverCapture(dir);

      expect(manifestOf(dir)['finalized'], isFalse);
      expect(File('$dir/master-001.wav').readAsBytesSync(), before);
    });

    test('a part whose header does not read ends its stream there, and is '
        'not touched', () async {
      final dir = seed('perf-garbage');
      writeOpenPart('$dir/master-001.wav', stereo(4));
      File('$dir/master-002.wav').writeAsBytesSync(List.filled(100, 1));
      writeNativeSidecar(dir, captureFrames: 4);

      await repo.recoverCapture(dir);

      expect(partsOf(dir).single.frames, 4);
      expect(
        File('$dir/master-002.wav').readAsBytesSync(),
        List.filled(100, 1),
      );
    });

    test('a part that cannot be read back is reported, and the take stays '
        'unfinalized for the next start', () async {
      final unreadable = PerformanceRepository(
        storageIo: unreadableStorageIo,
        guards: GuardRegistry(),
        engine: engine,
        exportsRoot: () async => '${tempDir.path}/exports',
        bootId: () => bootId,
      );
      addTearDown(unreadable.dispose);
      final dir = seed('perf-unreadable');
      writeOpenPart('$dir/master-001.wav', stereo(4));
      writeNativeSidecar(dir, captureFrames: 4);

      await unreadable.runBootRecovery();

      expect(unreadable.unrecoveredTakes, [dir]);
      expect(manifestOf(dir)['finalized'], isFalse);
    });
  });

  group('a take on a USB drive', () {
    const fingerprint = 'SanDisk_4C53-1A2B';
    late String mount;

    RecordingDrive drive({String id = fingerprint, String? at}) =>
        RecordingDrive(
          fingerprint: id,
          label: 'SEGNO USB',
          mountPoint: at ?? mount,
        );

    setUp(() {
      mount = '${tempDir.path}/media/1-SEGNO';
      Directory(mount).createSync(recursive: true);
    });

    /// Arms on the drive, records with [fill] and ends the app there: what a
    /// pull or a power cut leaves. Returns the take's folder and Internal's.
    Future<(String, String)> interrupted(
      void Function(String dir, String mirror) fill,
    ) async {
      await repo.arm(
        root: '$mount/Segno/Performances',
        scope: const GuardScope.removable(1),
        drive: drive(),
      );
      final dir = repo.armedDirectory!;
      final mirror = engine.lastPerfTarget!.mirrorDir!;
      // The fixtures write the zero take id.
      final zero = '${File(mirror).parent.path}/$zeroTakeId';
      Directory(mirror).renameSync(zero);
      fill(dir, zero);
      repo.dispose();
      engine = FakePerformanceEngine();
      repo = PerformanceRepository(
        storageIo: fakeStorageIo,
        guards: GuardRegistry(),
        engine: engine,
        exportsRoot: () async => '${tempDir.path}/exports',
        now: () => clock,
        bootId: () => bootId,
        log: logged.add,
      );
      return (dir, zero);
    }

    Map<String, List<int>> filesOf(String dir) => {
      for (final f in Directory(dir).listSync(recursive: true))
        if (f is File) f.path.substring(dir.length): f.readAsBytesSync(),
    };

    Map<String, dynamic> sealedEntry(String dir, int index, int frames) => {
      ...openEntry(index, frames),
      'sha256': fakeDigest(payloadBytes('$dir/master-00$index.wav')),
    };

    /// Four frames in a sealed part and five in an open one, of which the
    /// checkpoint counts two.
    void twoParts(String dir, String mirror) {
      writeSealedPart('$dir/master-001.wav', stereo(4));
      writeOpenPart('$dir/master-002.wav', stereo(5, from: 4), index: 2);
      writeNativeSidecar(dir);
      File('$dir/events.log').writeAsBytesSync(List.filled(64, 7));
      checkpoint(
        mirror,
        master: [sealedEntry(dir, 1, 4), openEntry(2, 2)],
        eventsBytes: 40,
      );
    }

    test('that ended at a Stop leaves nothing on Internal', () async {
      await repo.arm(
        root: '$mount/Segno/Performances',
        scope: const GuardScope.removable(1),
        drive: drive(),
      );
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
      final dir = repo.armedDirectory!;
      final target = engine.lastPerfTarget!;
      final mirror = target.mirrorDir!;
      expect(jsonDecode(File('$mirror/drive.json').readAsStringSync()), {
        'fingerprint': fingerprint,
        'label': 'SEGNO USB',
        'path': dir.substring(mount.length + 1),
      });
      expect(await repo.hasDriveTakes(fingerprint), isTrue);
      writeNativeSidecar(dir, takeId: mirror.split('/').last);

      await repo.disarm();

      expect(manifestOf(dir)['finalized'], isTrue);
      expect(Directory(mirror).existsSync(), isFalse);
    });

    test('that ended at a Stop on a full drive is whole there, and leaves '
        'nothing on Internal', () async {
      engine.seedLane(0, 0, stereo(4));
      await repo.arm(
        root: '$mount/Segno/Performances',
        scope: const GuardScope.removable(1),
        drive: drive(),
      );
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
      final dir = repo.armedDirectory!;
      final takeId = engine.lastPerfTarget!.mirrorDir!.split('/').last;
      writeSealedPart('$dir/master-001.wav', stereo(3), takeId: takeId);
      writeNativeSidecar(dir, captureFrames: 3, takeId: takeId);
      final end = File('$dir/loops/track0-lane0-end.wav');
      final testZone = Zone.current;

      await IOOverrides.runZoned(
        () async => expect((await repo.disarm()).isOk, isTrue),
        // No room for the manifest while the last loop is there.
        createFile: (path) =>
            path.endsWith('/performance.json.publishing') && end.existsSync()
            ? File('$dir/missing/manifest')
            : testZone.run(() => File(path)),
      );

      expect(manifestOf(dir)['finalized'], isTrue);
      expect(payload('$dir/master-001.wav'), stereo(3));
      expect(File('$dir/loops/track0-lane0.wav').existsSync(), isTrue);
      expect(end.existsSync(), isFalse);
      expect(await repo.hasDriveTakes(fingerprint), isFalse);
    });

    test('is finished on the drive when it comes back, wherever it is '
        'mounted, and keeps the audio past the checkpoint', () async {
      final (dir, mirror) = await interrupted(twoParts);
      final log = File('$dir/events.log').readAsBytesSync();
      final again = '${tempDir.path}/media/7-SEGNO';
      Directory(mount).renameSync(again);
      final now = dir.replaceFirst(mount, again);

      expect(await repo.recoverDriveTakes(drive(at: again)), isTrue);

      expect(manifestOf(now)['finalized'], isTrue);
      expect(manifestOf(now)['capture_frames'], 6);
      expect([for (final p in partsOf(now)) p.frames], [4, 2]);
      expect(payload('$now/master-001.wav'), stereo(4));
      expect(payload('$now/master-002.wav'), stereo(2, from: 4));
      expect(
        payload('$now/$afterCheckpointFolder/master-002.wav'),
        stereo(3, from: 6),
      );
      expect(
        File('$now/$afterCheckpointFolder/events.log').readAsBytesSync(),
        log,
      );
      expect(File('$now/events.log').lengthSync(), 40);
      expect(Directory(mirror).existsSync(), isFalse);
      expect(await repo.hasDriveTakes(fingerprint), isFalse);
    });

    test('is finished by a second recovery when the first was cut after it '
        'had ended a stream', () async {
      final (dir, _) = await interrupted((dir, mirror) {
        // The input was ahead of the master, and is already cut to it.
        writeSealedPart('$dir/master-001.wav', stereo(2));
        writeSealedPart('$dir/input-0-001.wav', stereo(2), stream: 1);
        writeNativeSidecar(dir, capturedInputs: [0]);
        writeCheckpointSlot(
          mirror,
          digest: fakeDigest,
          streams: [
            (stream: 0, channels: 2, parts: [openEntry(1, 2)]),
            (stream: 1, channels: 1, parts: [openEntry(1, 3, channels: 1)]),
          ],
        );
      });

      await repo.recoverDriveTakes(drive());

      expect(manifestOf(dir)['finalized'], isTrue);
      expect(manifestOf(dir)['capture_frames'], 2);
    });

    test(
      'pulled before its first checkpoint keeps what its files hold',
      () async {
        final (dir, _) = await interrupted((dir, mirror) {
          writeOpenPart('$dir/master-001.wav', stereo(3));
          writeNativeSidecar(dir);
        });

        await repo.recoverDriveTakes(drive());

        expect(manifestOf(dir)['finalized'], isTrue);
        expect(payload('$dir/master-001.wav'), stereo(3));
      },
    );

    test('is left alone on any other drive', () async {
      final (dir, mirror) = await interrupted(twoParts);
      final before = filesOf(dir);

      expect(await repo.recoverDriveTakes(drive(id: 'other')), isTrue);
      expect(await repo.recoverDriveTakes(drive(id: '')), isTrue);

      expect(filesOf(dir), before);
      expect(Directory(mirror).existsSync(), isTrue);
    });

    for (final (what, change) in <(String, void Function(String dir))>[
      (
        'a sealed part that is not what was recorded',
        (dir) => writeSealedPart(
          '$dir/master-001.wav',
          Float32List.fromList(List.filled(8, 0.5)),
        ),
      ),
      ('a missing part', (dir) => File('$dir/master-002.wav').deleteSync()),
      (
        'a part shorter than the checkpoint',
        (dir) =>
            writeOpenPart('$dir/master-002.wav', stereo(1, from: 4), index: 2),
      ),
      (
        'another take in its place',
        (dir) => writeNativeSidecar(dir, takeId: 'a' * 32),
      ),
      (
        'a take from before take ids in its place',
        (dir) {
          writeNativeSidecar(dir, captureFrames: 2, takeId: null);
          writeRawPcm('$dir/master.pcm', stereo(2));
        },
      ),
    ]) {
      test('with $what is left as it is, and tried again later', () async {
        final (dir, mirror) = await interrupted(twoParts);
        change(dir);
        final before = filesOf(dir);

        expect(await repo.recoverDriveTakes(drive()), isTrue);

        expect(filesOf(dir), before);
        expect(Directory(mirror).existsSync(), isTrue);
        expect(await repo.hasDriveTakes(fingerprint), isTrue);
      });
    }

    test(
      "ends at the drive's own checkpoint when Internal's is behind",
      () async {
        final (dir, _) = await interrupted((dir, mirror) {
          writeOpenPart('$dir/master-001.wav', stereo(6));
          writeNativeSidecar(dir);
          checkpoint(mirror, master: [openEntry(1, 1)]);
          checkpoint(dir, master: [openEntry(1, 5)], sequence: 9);
        });

        await repo.recoverDriveTakes(drive());

        expect(manifestOf(dir)['capture_frames'], 5);
      },
    );

    test('is remembered until its render ends, and rendered again when the '
        'render was cut', () async {
      final (dir, mirror) = await interrupted(twoParts);
      engine.renderProgressAfterBegin = const PerformanceRenderProgress(
        progressPercent: 10,
        done: false,
      );
      final recovering = repo.recoverDriveTakes(drive());
      while (engine.renderBeginCalls == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(manifestOf(dir)['finalized'], isTrue);
      expect(Directory(mirror).existsSync(), isTrue);
      // The drive leaves during the render.
      Directory(mount).renameSync('$mount-away');
      engine.renderProgress = PerformanceRenderProgress.empty;
      expect(await recovering, isTrue);
      expect(Directory(mirror).existsSync(), isTrue);

      Directory('$mount-away').renameSync(mount);
      engine.renderProgressAfterBegin = null;
      final manifest = File('$dir/performance.json').readAsStringSync();
      expect(await repo.recoverDriveTakes(drive()), isTrue);

      expect(engine.renderBeginCalls, 2);
      expect(File('$dir/performance.json').readAsStringSync(), manifest);
      expect(Directory(mirror).existsSync(), isFalse);
    });

    test(
      'is left as it is once the app stopped during two recoveries',
      () async {
        final (dir, mirror) = await interrupted(twoParts);
        final before = filesOf(dir);
        File('$mirror/${PerformanceRepository.recoveryAttemptName}')
            .writeAsStringSync('2');

        expect(await repo.recoverDriveTakes(drive()), isTrue);

        expect(filesOf(dir), before);
        expect(engine.renderBeginCalls, 0);
        expect(Directory(mirror).existsSync(), isTrue);
      },
    );

    test(
      'that did not match does not count as one the app stopped during',
      () async {
        final (dir, mirror) = await interrupted(twoParts);
        final part = File('$dir/master-002.wav');
        final aside = part.renameSync('$dir/elsewhere');
        for (var i = 0; i < 3; i++) {
          await repo.recoverDriveTakes(drive());
        }
        expect(Directory(mirror).existsSync(), isTrue);

        aside.renameSync(part.path);
        await repo.recoverDriveTakes(drive());

        expect(manifestOf(dir)['finalized'], isTrue);
      },
    );

    test('whose arm failed is not remembered', () async {
      engine.perfArmQueues = true;

      final result = await repo.arm(
        root: '$mount/Segno/Performances',
        scope: const GuardScope.removable(1),
        drive: drive(),
      );

      expect(result.isOk, isFalse);
      expect(await repo.hasDriveTakes(fingerprint), isFalse);
    });

    test('waits while another take records', () async {
      final (dir, _) = await interrupted(twoParts);
      final before = filesOf(dir);
      await repo.arm();

      expect(await repo.recoverDriveTakes(drive()), isFalse);

      expect(filesOf(dir), before);
    });

    test(
      'whose note names a path outside its drive is not looked for',
      () async {
        final (_, mirror) = await interrupted(twoParts);
        File('$mirror/drive.json').writeAsStringSync(
          jsonEncode({'fingerprint': fingerprint, 'path': '../elsewhere'}),
        );

        expect(await repo.hasDriveTakes(fingerprint), isFalse);
      },
    );

    test('still stops when the drive is gone', () async {
      await repo.arm(
        root: '$mount/Segno/Performances',
        scope: const GuardScope.removable(1),
        drive: drive(),
      );
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
      Directory(mount).deleteSync(recursive: true);

      try {
        await repo.disarm();
      } on FileSystemException {
        // The take's files are gone with the drive.
      }

      expect(repo.armedDirectory, isNull);
      expect(await repo.hasDriveTakes(fingerprint), isTrue);
    });

    test('still stops when the drive goes while its loops are saved', () async {
      final pulled = _PulledEngine()
        ..seedLane(0, 0, stereo(4), heard: stereo(8));
      final local = PerformanceRepository(
        storageIo: fakeStorageIo,
        guards: GuardRegistry(),
        engine: pulled,
        exportsRoot: () async => '${tempDir.path}/exports',
        now: () => clock,
        bootId: () => bootId,
      );
      addTearDown(local.dispose);
      await local.arm(
        root: '$mount/Segno/Performances',
        scope: const GuardScope.removable(1),
        drive: drive(),
      );
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
      pulled.onExport = () {
        if (Directory(mount).existsSync()) {
          Directory(mount).renameSync('$mount-away');
        }
      };

      try {
        await local.disarm();
      } on FileSystemException {
        // The take's files are gone with the drive.
      }

      expect(pulled.perfDisarmCalls, 1);
      expect(local.armedDirectory, isNull);
      expect(await local.hasDriveTakes(fingerprint), isTrue);
    });

    /// Records a take on the drive to its Stop, and expects it whole there.
    Future<void> recordsWithoutNote(PerformanceRepository local) async {
      final result = await local.arm(
        root: '$mount/Segno/Performances',
        scope: const GuardScope.removable(1),
        drive: drive(),
      );
      expect(result.isOk, isTrue);
      expect(engine.lastPerfTarget!.mirrorDir, isNull);
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);
      final dir = local.armedDirectory!;
      writeSealedPart('$dir/master-001.wav', stereo(3));
      writeNativeSidecar(dir, captureFrames: 3);

      await local.disarm();

      expect(manifestOf(dir)['finalized'], isTrue);
      expect(payload('$dir/master-001.wav'), stereo(3));
    }

    test('is recorded all the same when Internal cannot hold its note, and '
        'says so', () async {
      Directory('${tempDir.path}/exports').createSync();
      File('${tempDir.path}/exports/.takes').writeAsStringSync('in the way');

      await recordsWithoutNote(repo);

      expect(logged, contains(contains('cannot be recovered if its drive')));
    });

    test('is recorded all the same when Internal is not found', () async {
      final local = PerformanceRepository(
        storageIo: fakeStorageIo,
        guards: GuardRegistry(),
        engine: engine,
        exportsRoot: () async => throw const FileSystemException('no home'),
        now: () => clock,
        bootId: () => bootId,
        log: logged.add,
      );
      addTearDown(local.dispose);

      await recordsWithoutNote(local);

      expect(logged, contains(contains('will not be remembered')));
    });

    test('that the engine refused is not remembered, and leaves nothing on '
        'the drive', () async {
      engine.perfArmResult = native.EngineResult.device;

      await repo.arm(
        root: '$mount/Segno/Performances',
        scope: const GuardScope.removable(1),
        drive: drive(),
      );

      expect(engine.lastPerfTarget!.mirrorDir, isNotNull);
      expect(await repo.hasDriveTakes(fingerprint), isFalse);
      expect(filesOf(mount), isEmpty);
    });

    test('that is not on its drive is remembered, and finished once it is '
        'there again', () async {
      final (dir, mirror) = await interrupted(twoParts);
      Directory(dir).renameSync('$dir-moved');

      expect(await repo.recoverDriveTakes(drive()), isTrue);

      expect(logged, contains(contains('it is not on its drive')));
      expect(Directory(dir).existsSync(), isFalse);
      expect(Directory(mirror).existsSync(), isTrue);

      Directory('$dir-moved').renameSync(dir);
      await repo.recoverDriveTakes(drive());
      expect(manifestOf(dir)['finalized'], isTrue);
      expect(Directory(mirror).existsSync(), isFalse);
    });

    test('is finished when the note of another does not read, and that note '
        'is kept', () async {
      final (dir, mirror) = await interrupted(twoParts);
      final torn = File('${File(mirror).parent.path}/${'b' * 32}/drive.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"finger');

      expect(await repo.recoverDriveTakes(drive()), isTrue);

      expect(manifestOf(dir)['finalized'], isTrue);
      expect(torn.readAsStringSync(), '{"finger');
    });

    test('whose note cannot be removed stays finished, and is not finished '
        'again', () async {
      final (dir, mirror) = await interrupted(twoParts);
      final notes = File(mirror).parent.path;
      Process.runSync('chmod', ['555', notes]);
      addTearDown(() => Process.runSync('chmod', ['755', notes]));

      expect(await repo.recoverDriveTakes(drive()), isTrue);

      expect(Directory(mirror).existsSync(), isTrue);
      final files = filesOf(dir);
      expect(manifestOf(dir)['finalized'], isTrue);

      Process.runSync('chmod', ['755', notes]);
      await repo.recoverDriveTakes(drive());
      expect(filesOf(dir), files);
    });

    test('keeps once what a recovery that was cut had set aside', () async {
      final (dir, _) = await interrupted(twoParts);
      final aside = '$dir/$afterCheckpointFolder';
      Directory(aside).createSync();
      writeSealedPart('$aside/master-002.wav', stereo(3, from: 6), index: 2);

      await repo.recoverDriveTakes(drive());

      expect(manifestOf(dir)['finalized'], isTrue);
      expect(
        filesOf(aside).keys,
        unorderedEquals(['/master-002.wav', '/events.log']),
      );
      expect(payload('$aside/master-002.wav'), stereo(3, from: 6));
    });

    test('never replaces another file of that name set aside', () async {
      final (dir, _) = await interrupted(twoParts);
      final aside = '$dir/$afterCheckpointFolder';
      Directory(aside).createSync();
      writeSealedPart('$aside/master-002.wav', stereo(1), index: 2);

      await repo.recoverDriveTakes(drive());

      expect(payload('$aside/master-002.wav'), stereo(1));
      expect(payload('$aside/2-master-002.wav'), stereo(3, from: 6));
    });

    test('whose drive stops giving data while audio is set aside is not cut, '
        'and is tried again', () async {
      final (dir, mirror) = await interrupted(twoParts);
      final local = PerformanceRepository(
        storageIo: _shrinkingStorageIo,
        guards: GuardRegistry(),
        engine: engine,
        exportsRoot: () async => '${tempDir.path}/exports',
        now: () => clock,
        bootId: () => bootId,
        log: logged.add,
      );
      addTearDown(local.dispose);
      final log = File('$dir/events.log').readAsBytesSync();

      expect(await local.recoverDriveTakes(drive()), isTrue);

      expect(logged, contains(contains('left as it is')));
      expect(manifestOf(dir)['finalized'], isFalse);
      expect(payload('$dir/master-001.wav'), stereo(4));
      expect(File('$dir/events.log').readAsBytesSync(), log);
      expect(filesOf('$dir/$afterCheckpointFolder'), isEmpty);
      expect(Directory(mirror).existsSync(), isTrue);
    });
  });
}

/// Runs [onExport] once a track's loops are written.
class _PulledEngine extends FakePerformanceEngine {
  void Function()? onExport;

  @override
  void releaseHold(int hold) {
    super.releaseHold(hold);
    onExport?.call();
  }
}

StorageIo _shrinkingStorageIo() => _ShrinkingStorageIo();

/// Once it has checked the first part, the second gives only the frames up
/// to the checkpoint and one more.
class _ShrinkingStorageIo extends FakeStorageIo {
  @override
  FileDigest digestFile(String path, {int offset = 0, int? length}) {
    final digest = super.digestFile(path, offset: offset, length: length);
    if (path.endsWith('/master-001.wav')) {
      File(path.replaceFirst('-001', '-002')).openSync(mode: FileMode.append)
        ..truncateSync(84 + 3 * 8)
        ..closeSync();
    }
    return digest;
  }
}
