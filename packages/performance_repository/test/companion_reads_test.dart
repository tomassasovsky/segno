import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno_engine/segno_engine.dart' hide EngineResult;

import 'helpers/fake_performance_engine.dart';
import 'helpers/fake_storage_io.dart';
import 'helpers/native_capture_fixture.dart';

/// What a phone or tablet reads of the console's takes (SEG-295): when the
/// list changed, a take's id, the files it may have, and its picture.
void main() {
  const rendering = PerformanceRenderProgress(done: false, progressPercent: 40);
  const takeId = '00112233445566778899aabbccddeeff';

  late Directory tempDir;
  late String root;
  late FakePerformanceEngine engine;
  late PerformanceRepository repo;
  late DateTime clock;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('segno_companion_reads');
    root = '${tempDir.path}/exports';
    Directory(root).createSync();
    engine = FakePerformanceEngine();
    clock = DateTime(2026, 10, 6, 20, 15);
    repo = PerformanceRepository(
      bootId: () => '',
      storageIo: fakeStorageIo,
      guards: GuardRegistry(),
      engine: engine,
      exportsRoot: () async => root,
      now: () => clock,
      bootRecoveryPollInterval: const Duration(milliseconds: 1),
    );
  });

  tearDown(() {
    repo.dispose();
    tempDir.deleteSync(recursive: true);
  });

  /// Writes a finished take of a two-part main output, one input as heard and
  /// clean, and [files], each with the given byte count.
  String take(
    String name, {
    String? id = takeId,
    String? slug,
    Map<String, int> files = const {},
  }) {
    final dir = '$root/$name';
    final parts = [
      (0, 1, 'master-001.wav', 3000),
      (0, 2, 'master-002.wav', 1000),
      (1, 1, 'input-0-001.wav', 4000),
      (PerfTarget.rawStreamBase, 1, 'input-raw-0-001.wav', 4000),
    ];
    Directory(dir).createSync(recursive: true);
    for (final (_, _, file, frames) in parts) {
      File('$dir/$file').writeAsBytesSync(Uint8List(frames));
    }
    File('$dir/performance.json').writeAsStringSync(
      jsonEncode({
        'slug': slug ?? name,
        'sample_rate': 48000,
        'capture_frames': 4000,
        'take_id': ?id,
        'parts': [
          for (final (stream, index, file, frames) in parts)
            {
              'stream': stream,
              'index': index,
              'file': file,
              'frames': frames,
              'bytes': frames,
            },
        ],
        'finalized': true,
      }),
    );
    for (final entry in files.entries) {
      File('$dir/${entry.key}')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(Uint8List(entry.value));
    }
    return dir;
  }

  Future<CaptureSummary> only() async => (await repo.listCaptures()).single;

  /// The names a phone knows the files of [capture] by.
  List<String> namesOf(CaptureSummary capture) => [
    for (final file in repo.companionFiles(capture)) file.name,
  ];

  group('capturesChanged', () {
    /// Follows the list as a reader of the stream does: read once, then only
    /// when told.
    late List<List<CaptureSummary>> lists;

    Future<void> follow() async {
      lists = [await repo.listCaptures()];
      final changes = repo.capturesChanged.listen(
        (_) async => lists.add(await repo.listCaptures()),
      );
      addTearDown(changes.cancel);
    }

    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 20));

    test('says a take was finalized, then that its stems are ready', () async {
      await follow();
      await repo.arm();
      final dir = repo.armedDirectory!;
      writeNativeSidecar(dir);
      engine.renderProgressAfterBegin = rendering;
      clock = clock.add(PerformanceRepository.disarmGuardWindow * 2);

      await repo.disarm();
      await settle();

      expect(lists.last.single.path, dir);
      expect(lists.last.single.stemsReady, isFalse);
      expect(repo.renderingTake, dir);

      File('$dir/stems/stems.json')
        ..parent.createSync()
        ..writeAsStringSync('{}');
      engine.renderProgress = PerformanceRenderProgress.empty;
      await settle();

      expect(lists.last.single.stemsReady, isTrue);
      expect(repo.renderingTake, isNull);
    });

    test(
      'says a take was renamed, and keeps quiet for the name it has',
      () async {
        take('perf-20261006-201500');
        await follow();

        await repo.renameCapture(lists.first.single, 'perf-20261006-201500');
        await settle();
        expect(lists, hasLength(1));

        await repo.renameCapture(lists.first.single, 'Evening loop');
        await settle();
        expect(lists.last.single.name, 'Evening loop');
      },
    );

    test('says a take was deleted', () async {
      take('perf-20261006-201500');
      await follow();

      await repo.deleteCapture(lists.first.single);
      await settle();

      expect(lists.last, isEmpty);
    });

    test('says a take too short to keep was discarded', () async {
      final dir = take('perf-20261006-201500');
      await follow();

      await repo.discardUnfinalized(dir);
      await settle();

      expect(lists.last, isEmpty);
    });

    test('says a start recovered a take', () async {
      final dir = take('perf-20261006-201500');
      File('$dir/${PerformanceRepository.recoveryMarkerName}')
          .writeAsStringSync('');
      await follow();
      expect(lists.single, isEmpty);

      await repo.runBootRecovery();
      await settle();

      expect(lists.last.single.recovered, isTrue);
    });

    test('says when a render asked for by hand starts and ends', () async {
      final dir = take('perf-20261006-201500');
      engine.renderProgressAfterBegin = rendering;
      final rendered = <String?>[];
      final changes = repo.capturesChanged.listen(
        (_) => rendered.add(repo.renderingTake),
      );
      addTearDown(changes.cancel);

      final done = repo.renderStems(dir, poll: const Duration(milliseconds: 1));
      await settle();
      expect(rendered, [dir]);

      engine.renderProgress = PerformanceRenderProgress.empty;
      await done;
      await settle();
      expect(rendered, [dir, null]);
    });

    test('says a take got a DAW project, and lost it', () async {
      final dir = take('perf-20261006-201500');
      final sidecar = File('$dir/performance.json');
      final bare = sidecar.readAsStringSync();
      sidecar.writeAsStringSync(
        jsonEncode({
          ...jsonDecode(bare) as Map<String, dynamic>,
          'disarmSnapshot': {
            'tracks': [
              {
                'channel': 0,
                'state': 'playing',
                'volume': 1,
                'muted': false,
                'multiple': 1,
                'lanes': [
                  {
                    'lane': 0,
                    'lenFrames': 1,
                    'deferred': false,
                    'pcmRef': 'loops/track0-lane0.wav',
                  },
                ],
              },
            ],
          },
        }),
      );
      File('$dir/stems/stems.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{}');
      await follow();

      await repo.writeDawProject(dir);
      await settle();
      expect(lists.last.single.hasDawProject, isTrue);
      expect(lists, hasLength(2));

      await repo.writeDawProject(dir);
      await settle();
      expect(lists, hasLength(2));

      sidecar.writeAsStringSync(bare);
      // A take with nothing recorded gets no project.
      for (final part in Directory(dir).listSync().whereType<File>()) {
        if (part.path.endsWith('.wav')) part.deleteSync();
      }
      await repo.writeDawProject(dir);
      await settle();
      expect(lists.last.single.hasDawProject, isFalse);
    });

    test('hears the end of a render that ran before anyone listened', () async {
      final dir = take('perf-20261006-201500');
      engine.renderProgressAfterBegin = rendering;
      final done = repo.renderStems(dir, poll: const Duration(milliseconds: 1));
      await follow();
      await settle();
      expect(lists, hasLength(1));

      engine.renderProgress = PerformanceRenderProgress.empty;
      await done;
      await settle();

      expect(lists, hasLength(2));
    });
  });

  group('takeId', () {
    test("is the sidecar's, whatever the take is called", () async {
      take('perf-20261006-201500');

      final renamed = await repo.renameCapture(await only(), 'Evening loop');

      expect(renamed.takeId, takeId);
      expect(await only(), renamed);
    });

    for (final id in [null, '../../etc/passwd']) {
      test('is made from the armed slug when the sidecar has $id, and a '
          'rename keeps it', () async {
        take('perf-20261006-201500', id: id);
        final before = await only();
        expect(before.takeId, matches(RegExp(r'^[0-9a-f]{32}$')));

        await repo.renameCapture(before, 'Evening loop');

        expect((await only()).takeId, before.takeId);
      });
    }

    test('differs between takes without one, and falls back to the folder '
        'where the sidecar has no slug', () async {
      take('perf-20261006-201500', id: null);
      take('perf-20261006-201600', id: null);
      take('Old take', id: null, slug: '');
      take('Older take', id: null, slug: '');

      final ids = {for (final c in await repo.listCaptures()) c.takeId};

      expect(ids, hasLength(4));
    });
  });

  group('companionFiles', () {
    const stems = {
      'stems/stems.json': 20,
      'stems/wet/track0-lane0.wav': 30,
      'stems/wet/master.wav': 40,
      'stems/heard/track0.wav': 60,
      'stems/dry/track0-lane0.wav': 50,
    };

    test('lists what a tablet may read and nothing else, and the summary '
        'holds its size', () async {
      final dir = take(
        'perf-20261006-201500',
        files: {
          ...stems,
          'events.log': 12,
          'stems/wet/track1-lane0.wav.part': 9,
          'loops/track0-lane0.wav': 9,
          'project.als': 9,
          'arm-snapshot.json': 9,
          'checkpoint-a.json': 9,
          'layer-0-0-0.pcm': 9,
          'unlisted.wav': 9,
        },
      );

      final capture = await only();

      expect(namesOf(capture), [
        'performance.json',
        'events.log',
        'master-001.wav',
        'master-002.wav',
        'input-0-001.wav',
        'stems/stems.json',
        'stems/wet/master.wav',
        'stems/wet/track0-lane0.wav',
        'stems/heard/track0.wav',
        'stems/dry/track0-lane0.wav',
      ]);
      expect(capture.stemsReady, isTrue);
      expect(
        capture.bytes,
        File('$dir/performance.json').lengthSync() +
            12 +
            3000 +
            1000 +
            4000 +
            20 +
            40 +
            30 +
            60 +
            50,
      );
    });

    test('gives the listening copy under the name of the part it is '
        'of', () async {
      take(
        'perf-20261006-201500',
        files: {'listening/master-001.wav': 750, 'listening/master-002.wav': 9},
      );

      final capture = await only();

      expect(repo.companionFiles(capture).skip(1), [
        (name: 'master-001.wav', path: 'listening/master-001.wav'),
        (name: 'master-002.wav', path: 'listening/master-002.wav'),
        (name: 'input-0-001.wav', path: 'input-0-001.wav'),
      ]);
      expect(
        capture.bytes,
        File('${capture.path}/performance.json').lengthSync() + 750 + 9 + 4000,
      );
    });

    test('leaves the stems out until their index says they are all '
        'there', () async {
      take('perf-20261006-201500', files: {'stems/wet/track0-lane0.wav': 30});

      final capture = await only();

      expect(capture.stemsReady, isFalse);
      expect(namesOf(capture).where((f) => f.startsWith('stems')), isEmpty);
    });

    test('leaves the stems out when a render lost one of them', () async {
      final dir = take('perf-20261006-201500', files: stems);
      File('$dir/stems/stems.json').writeAsStringSync(
        '{"version":1,"lanes":[{"channel":0,"lane":0,'
        '"dry":"stems/dry/track0-lane0.wav"}],"partial":true}',
      );

      final capture = await only();

      expect(capture.stemsReady, isFalse);
      expect(namesOf(capture).where((f) => f.startsWith('stems')), isEmpty);
      expect(repo.stemsRendered(dir), isTrue);
    });

    test('leaves the stems out when their index is no text', () async {
      final dir = take('perf-20261006-201500', files: stems);
      File('$dir/stems/stems.json').writeAsBytesSync([0xff, 0xfe, 0xff]);

      expect((await only()).stemsReady, isFalse);
    });

    test('never lists a link, to a file or to a folder', () async {
      final secret = File('${tempDir.path}/secret/a.wav')
        ..createSync(recursive: true);
      final dir = take('perf-20261006-201500', files: {'stems/stems.json': 2});
      File('$dir/master-001.wav').deleteSync();
      Link('$dir/master-001.wav').createSync(secret.path);
      Link('$dir/events.log').createSync(secret.path);
      Link('$dir/stems/wet').createSync(secret.parent.path);
      Directory('$dir/stems/dry').createSync();
      Link('$dir/stems/dry/track0-lane0.wav').createSync(secret.path);

      expect(namesOf(await only()), [
        'performance.json',
        'master-002.wav',
        'input-0-001.wav',
        'stems/stems.json',
      ]);

      Directory('$dir/stems').renameSync('${tempDir.path}/moved');
      Link('$dir/stems').createSync('${tempDir.path}/moved');

      expect(namesOf(await only()), isNot(contains('stems/stems.json')));
    });

    test(
      'a stem folder that does not read leaves only its stems out',
      () async {
        final dir = take('perf-20261006-201500', files: stems);
        Process.runSync('chmod', ['000', '$dir/stems/wet']);
        addTearDown(() => Process.runSync('chmod', ['755', '$dir/stems/wet']));

        expect(namesOf(await only()), contains('stems/dry/track0-lane0.wav'));
      },
    );
  });

  group('takePicture', () {
    setUp(() {
      engine.peaksOf = (path, buckets) => Float32List.fromList(
        // The second part passes 1, as a take may.
        List.filled(buckets, path.endsWith('001.wav') ? 0.5 : 1.5),
      );
    });

    final picture = [...List.filled(384, 128), ...List.filled(128, 255)];

    test('is the peaks of the main output in 512 bytes, kept so that asking '
        'again reads no audio, also after a rename', () async {
      take('perf-20261006-201500');
      final capture = await only();

      expect(await repo.takePicture(capture), picture);
      expect(engine.peaksRequests, hasLength(2));

      final renamed = await repo.renameCapture(capture, 'Evening loop');
      expect(await repo.takePicture(renamed, mayRead: () => false), picture);
      expect(engine.peaksRequests, hasLength(2));
    });

    test('its file is in no export and not on the list for a tablet', () async {
      final dir = take(
        'perf-20261006-201500',
        files: {'project.als': 1, 'stems/stems.json': 2},
      );
      final before = await only();
      final exported = repo.dawPackageFiles(before);
      final lent = namesOf(before);

      await repo.takePicture(before);

      expect(
        File('$dir/${PerformanceRepository.pictureName}').existsSync(),
        isTrue,
      );
      expect(repo.dawPackageFiles(before), exported);
      expect(namesOf(before), lent);
      expect(await only(), before);
    });

    test('is of the listening copy from the moment there is one', () async {
      final dir = take('perf-20261006-201500');
      final capture = await only();
      expect(await repo.takePicture(capture), picture);
      for (final part in ['001', '002']) {
        File('$dir/listening/master-$part.wav').createSync(recursive: true);
      }
      engine
        ..peaksRequests.clear()
        ..peaksOf = (_, buckets) =>
            Float32List.fromList(List.filled(buckets, 0.8));
      final louder = List.filled(PerformanceRepository.pictureColumns, 204);

      expect(await repo.takePicture(capture), louder);
      expect(engine.peaksRequests.map((r) => r.$1), [
        '$dir/listening/master-001.wav',
        '$dir/listening/master-002.wav',
      ]);
      expect(await repo.takePicture(capture, mayRead: () => false), louder);
    });

    test('of a take whose copy came while it was read is not kept for the '
        'copy', () async {
      final dir = take('perf-20261006-201500');
      final capture = await only();
      final peaksOf = engine.peaksOf!;
      engine.peaksOf = (path, buckets) {
        if (path.endsWith('002.wav')) {
          for (final part in ['001', '002']) {
            File('$dir/listening/master-$part.wav').createSync(recursive: true);
          }
        }
        return peaksOf(path, buckets);
      };

      expect(await repo.takePicture(capture), picture);

      expect(
        File('$dir/listening/${PerformanceRepository.pictureName}')
            .existsSync(),
        isFalse,
      );
    });

    test(
      'one is made at a time, and two askers of one take share it',
      () async {
        take('perf-20261006-201500');
        take('perf-20261006-201600');
        final [later, earlier] = await repo.listCaptures();

        final pictures = await Future.wait([
          repo.takePicture(later),
          repo.takePicture(earlier),
          repo.takePicture(later),
        ]);

        expect(pictures, everyElement(picture));
        expect(engine.peaksRequests.map((r) => r.$1), [
          '${later.path}/master-001.wav',
          '${later.path}/master-002.wav',
          '${earlier.path}/master-001.wav',
          '${earlier.path}/master-002.wav',
        ]);
      },
    );

    test('asks whether it may read when its turn comes', () async {
      take('perf-20261006-201500');
      take('perf-20261006-201600');
      final [later, earlier] = await repo.listCaptures();
      var quiet = true;

      final first = repo.takePicture(later, mayRead: () => quiet);
      final second = repo.takePicture(earlier, mayRead: () => quiet);
      expect(await first, picture);
      quiet = false;

      expect(await second, isNull);
      expect(engine.peaksRequests, hasLength(2));

      quiet = true;
      expect(await repo.takePicture(earlier, mayRead: () => quiet), picture);
    });

    test(
      'null when the main output does not read, and nothing is kept',
      () async {
        final dir = take('perf-20261006-201500');
        engine.peaksOf = null;

        expect(await repo.takePicture(await only()), isNull);
        expect(
          File('$dir/${PerformanceRepository.pictureName}').existsSync(),
          isFalse,
        );
      },
    );

    test('a read that throws lets the next one through', () async {
      take('perf-20261006-201500');
      final capture = await only();
      final peaksOf = engine.peaksOf;
      engine.peaksOf = (_, _) {
        engine.peaksOf = peaksOf;
        throw StateError('the decoder is gone');
      };

      final failed = expectLater(repo.takePicture(capture), throwsStateError);
      final next = repo.takePicture(capture);

      await failed;
      expect(await next, picture);
    });

    test('is given even when it cannot be kept', () async {
      final dir = take('perf-20261006-201500');
      final capture = await only();
      // Renamed while its audio is read.
      final peaksOf = engine.peaksOf!;
      engine.peaksOf = (path, buckets) {
        if (path.endsWith('002.wav')) {
          Directory(dir).renameSync('$root/Evening loop');
        }
        return peaksOf(path, buckets);
      };

      expect(await repo.takePicture(capture), picture);
      expect(await repo.takePicture(capture), isNull);
    });

    test('one of the wrong length is made again', () async {
      take(
        'perf-20261006-201500',
        files: {PerformanceRepository.pictureName: 3},
      );

      expect(await repo.takePicture(await only()), picture);
    });
  });
}
