import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno_engine/segno_engine.dart' hide EngineResult;

import 'helpers/fake_performance_engine.dart';
import 'helpers/fake_storage_io.dart';

/// The Library's view of finished recordings (#1178 Part 7): the listing,
/// the parts of #1198's format, the DAW package, Delete and Preview.
void main() {
  late Directory tempDir;
  late String root;
  late FakePerformanceEngine engine;
  late GuardRegistry guards;
  late PerformanceRepository repo;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('segno_capture_library');
    root = '${tempDir.path}/exports';
    Directory(root).createSync();
    engine = FakePerformanceEngine();
    guards = GuardRegistry();
    repo = PerformanceRepository(
      bootId: () => '',
      storageIo: fakeStorageIo,
      guards: guards,
      engine: engine,
      exportsRoot: () async => root,
    );
  });

  tearDown(() {
    repo.dispose();
    tempDir.deleteSync(recursive: true);
  });

  /// Writes a take at `<root>/<under>/<name>` with sidecar [slug] and
  /// returns its directory. [parts] is the sidecar's `parts` array (#1198);
  /// [files] are written with the given byte counts.
  String take(
    String name, {
    String? slug,
    bool finalized = true,
    String under = '',
    Object? parts,
    int captureFrames = 4800,
    List<int> capturedInputs = const [],
    Map<String, int> files = const {},
    String? stoppedEarly,
  }) {
    final dir = under.isEmpty ? '$root/$name' : '$root/$under/$name';
    Directory(dir).createSync(recursive: true);
    File('$dir/performance.json').writeAsStringSync(
      jsonEncode({
        'slug': slug ?? name,
        'sample_rate': 48000,
        'capture_frames': captureFrames,
        'channel_layout': {
          'master_channels': 2,
          'captured_inputs': capturedInputs,
        },
        'parts': ?parts,
        'finalized': finalized,
        'stopped_early': ?stoppedEarly,
      }),
    );
    for (final entry in files.entries) {
      File('$dir/${entry.key}')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(Uint8List(entry.value));
    }
    return dir;
  }

  Map<String, Object> part(
    int stream,
    int index,
    String file, {
    int frames = 1000,
    int bytes = 8084,
  }) => {
    'stream': stream,
    'index': index,
    'file': file,
    'frames': frames,
    'bytes': bytes,
    'overs': 0,
  };

  test('stoppedEarlyAt gives the length of a take that stopped by itself '
      'alone', () {
    final full = take('perf-20261006-201500', stoppedEarly: 'disk_full');
    final stopped = take('perf-20261006-201600');

    expect(repo.stoppedEarlyAt(full), const Duration(milliseconds: 100));
    expect(repo.stoppedEarlyAt(stopped), isNull);
  });

  group('listCaptures', () {
    test('lists finished takes newest first, with the recovered ones kept '
        'and marked', () async {
      take('perf-20261006-201500');
      take('perf-20261006-221500');
      take('perf-20261005-090000', under: 'recovered');

      final list = await repo.listCaptures();

      expect(list.map((c) => c.name), [
        'perf-20261006-221500',
        'perf-20261006-201500',
        'perf-20261005-090000',
      ]);
      expect(list.map((c) => c.recovered), [false, false, true]);
      expect(list.last.path, '$root/recovered/perf-20261005-090000');
      expect(list.first.startedAt, DateTime(2026, 10, 6, 22, 15));
    });

    test('names a renamed take by its directory and dates it by the slug it '
        'was armed under', () async {
      take('Evening loop', slug: 'perf-20261006-201500');

      final only = (await repo.listCaptures()).single;

      expect(only.name, 'Evening loop');
      expect(only.startedAt, DateTime(2026, 10, 6, 20, 15));
    });

    test('leaves out unfinalized takes, salvage output that has not moved, '
        'unreadable sidecars and loose files', () async {
      take('perf-20261006-201500', finalized: false);
      final stranded = take('perf-20261006-201600');
      File('$stranded/${PerformanceRepository.recoveryMarkerName}')
          .writeAsStringSync('');
      Directory('$root/broken').createSync();
      File('$root/broken/performance.json').writeAsStringSync('{');
      Directory('$root/empty').createSync();
      File('$root/loose.wav').writeAsStringSync('');
      take('perf-20261006-201700');

      final list = await repo.listCaptures();

      expect(list.map((c) => c.name), ['perf-20261006-201700']);
    });

    test('lists nothing when the exports root does not exist', () async {
      Directory(root).deleteSync(recursive: true);
      expect(await repo.listCaptures(), isEmpty);
    });

    test('throws when the exports root is there and does not read', () async {
      take('perf-20261006-201700');
      Process.runSync('chmod', ['000', root]);
      addTearDown(() => Process.runSync('chmod', ['755', root]));
      await expectLater(
        repo.listCaptures(),
        throwsA(isA<FileSystemException>()),
      );
    });

    test(
      'a recovered folder that does not read keeps the other takes',
      () async {
        take('perf-20261006-201700');
        final recovered = Directory('$root/recovered')..createSync();
        Process.runSync('chmod', ['000', recovered.path]);
        addTearDown(() => Process.runSync('chmod', ['755', recovered.path]));
        expect(await repo.listCaptures(), hasLength(1));
      },
    );

    test("reads #1198's parts in stream and index order, the raw inputs' "
        "(#1805) last, and sums the main output's frames", () async {
      take(
        'perf-20261006-201500',
        parts: [
          part(PerfTarget.rawStreamBase, 1, 'input-raw-0-001.wav', frames: 30),
          part(1, 1, 'input-0-001.wav', frames: 30),
          part(0, 2, 'master-002.wav', frames: 200),
          part(0, 1, 'master-001.wav'),
        ],
      );

      final only = (await repo.listCaptures()).single;

      expect(only.parts.map((p) => p.file), [
        'master-001.wav',
        'master-002.wav',
        'input-0-001.wav',
        'input-raw-0-001.wav',
      ]);
      expect(only.masterParts, hasLength(2));
      expect(only.durationFrames, 1200);
      expect(only.sampleRate, 48000);
      expect(only.duration, const Duration(milliseconds: 25));
    });

    test('a parts list that does not read gives no parts, and the length '
        'from the capture count', () async {
      take(
        'perf-20261006-201500',
        captureFrames: 9600,
        parts: [
          {'stream': 0, 'index': 1, 'file': '../escape.wav'},
        ],
      );

      final only = (await repo.listCaptures()).single;

      expect(only.parts, isEmpty);
      expect(only.durationFrames, 9600);
    });

    test(
      'a take written before the parts format reads its single files',
      () async {
        take(
          'perf-20261006-201500',
          capturedInputs: [3, 1],
          files: {
            'master.wav': 100,
            'live-input-1.wav': 60,
            // Input 3's file is missing: it is left out, not guessed at.
          },
        );

        final only = (await repo.listCaptures()).single;

        expect(only.parts, const [
          CapturePart(
            stream: 0,
            index: 1,
            file: 'master.wav',
            frames: 4800,
            bytes: 100,
          ),
          CapturePart(
            stream: 2,
            index: 1,
            file: 'live-input-1.wav',
            frames: 4800,
            bytes: 60,
          ),
        ]);
        expect(only.durationFrames, 4800);
      },
    );

    test('lists the finished September takes, whose arm snapshot was '
        'written before capture destinations, and a start leaves them as '
        'they are (#1853)', () async {
      // The console's own manifests, byte for byte, beside stand-ins for
      // the single files those takes hold.
      final manifests = <String, String>{};
      for (final e in Directory('test/fixtures/september').listSync()) {
        if (e is! File || !e.path.endsWith('.performance.json')) continue;
        final text = e.readAsStringSync();
        final slug = (jsonDecode(text) as Map<String, dynamic>)['slug'];
        final dir = '$root/$slug';
        Directory(dir).createSync();
        File('$dir/performance.json').writeAsStringSync(text);
        for (final file in [
          'master.wav',
          'live-input-0.wav',
          'live-input-1.wav',
          'project.als',
        ]) {
          File('$dir/$file').writeAsBytesSync(Uint8List(64));
        }
        manifests[dir] = text;
      }
      expect(manifests, hasLength(17));

      await repo.runBootRecovery();
      final listed = await repo.listCaptures();

      expect(listed.map((c) => c.path), unorderedEquals(manifests.keys));
      for (final capture in listed) {
        final native =
            jsonDecode(manifests[capture.path]!) as Map<String, dynamic>;
        expect(capture.durationFrames, native['capture_frames']);
        expect(capture.sampleRate, 96000);
        expect(capture.masterParts.single.file, 'master.wav');
        expect(capture.parts, hasLength(3));
        expect(capture.hasDawProject, isTrue);
        expect(
          File('${capture.path}/performance.json').readAsStringSync(),
          manifests[capture.path],
        );
      }
      expect(repo.unrecoveredTakes, isEmpty);
    });

    test('says whether the DAW project is in the bundle', () async {
      take('perf-20261006-201500', files: {'project.als': 10});
      take('perf-20261006-201600');

      final list = await repo.listCaptures();

      expect(list.map((c) => c.hasDawProject), [false, true]);
    });
  });

  group('CapturePart.fromJson', () {
    test('refuses every malformed field', () {
      final good = part(0, 1, 'master-001.wav');
      expect(CapturePart.fromJson(good).file, 'master-001.wav');
      for (final bad in <Map<String, Object>>[
        {...good, 'stream': -1},
        {...good, 'stream': 'x'},
        {...good, 'index': 0},
        {...good, 'file': ''},
        {...good, 'file': 'a/b.wav'},
        {...good, 'file': r'a\b.wav'},
        {...good, 'frames': -1},
        {...good, 'bytes': -1},
      ]) {
        expect(
          () => CapturePart.fromJson(bad),
          throwsFormatException,
          reason: '$bad',
        );
      }
    });
  });

  group('dawPackageFiles', () {
    test(
      'lists the parts, the rendered stems, the lane loops and the '
      'project files that exist, keeping their paths in the bundle',
      () async {
        take(
          'perf-20261006-201500',
          parts: [
            part(0, 1, 'master-001.wav'),
            part(0, 2, 'master-002.wav'),
            part(1, 1, 'input-0-001.wav'),
            part(PerfTarget.rawStreamBase, 1, 'input-raw-0-001.wav'),
          ],
          files: {
            'master-001.wav': 10,
            'input-0-001.wav': 10,
            'input-raw-0-001.wav': 10,
            'stems/wet/track1.wav': 4,
            'stems/wet/track0.wav': 4,
            'stems/dry/track0.wav': 4,
            'stems/dry/notes.txt': 4,
            'loops/track0-lane1.wav': 4,
            'loops/track0-lane0-heard.wav': 4,
            'project.als': 4,
            'events.log': 4,
          },
        );
        final capture = (await repo.listCaptures()).single;

        expect(repo.dawPackageFiles(capture), [
          'master-001.wav',
          'input-0-001.wav',
          'input-raw-0-001.wav',
          'stems/dry/track0.wav',
          'stems/wet/track0.wav',
          'stems/wet/track1.wav',
          'loops/track0-lane0-heard.wav',
          'loops/track0-lane1.wav',
          'project.als',
        ]);
      },
    );
  });

  test(
    'dawPackageFiles of a take not rendered yet is its audio alone',
    () async {
      take(
        'perf-20261006-201500',
        parts: [part(0, 1, 'master-001.wav')],
        files: {'master-001.wav': 10},
      );
      final capture = (await repo.listCaptures()).single;

      expect(repo.dawPackageFiles(capture), ['master-001.wav']);
    },
  );

  group('renameCapture', () {
    test('moves the whole take under the new name, and keeps when it was '
        'recorded', () async {
      const files = {
        'master.wav': 10,
        'stems/stems.json': 2,
        'stems/lane-1.wav': 4,
        'events.log': 3,
        'project.als': 5,
      };
      take('perf-20261006-201500', files: files);
      final capture = (await repo.listCaptures()).single;

      final renamed = await repo.renameCapture(capture, 'My Take!');

      expect(renamed.path, '$root/My Take');
      expect(renamed.name, 'My Take');
      expect(renamed.startedAt, DateTime(2026, 10, 6, 20, 15));
      expect(await repo.listCaptures(), [renamed]);
      expect(Directory(capture.path).existsSync(), isFalse);
      for (final MapEntry(:key, :value) in files.entries) {
        expect(File('${renamed.path}/$key').lengthSync(), value, reason: key);
      }
      expect(guards.active, isEmpty);
    });

    test('only the case of the name can change', () async {
      take('my take', files: {'master.wav': 1});
      final capture = (await repo.listCaptures()).single;

      final renamed = await repo.renameCapture(capture, 'My Take');

      expect(renamed.name, 'My Take');
      expect((await repo.listCaptures()).single.name, 'My Take');
    });

    test('a very long name is cut, so the take can still be deleted', () async {
      take('perf-20261006-201500');
      final capture = (await repo.listCaptures()).single;

      final renamed = await repo.renameCapture(capture, 'x' * 250);

      expect(renamed.name, 'x' * performanceCaptureSlugLength);
      await repo.deleteCapture(renamed);
      expect(await repo.listCaptures(), isEmpty);
    });

    test('a recovered take stays in the recovered area', () async {
      take('perf-20261005-090000', under: 'recovered');
      final capture = (await repo.listCaptures()).single;

      final renamed = await repo.renameCapture(capture, 'Rescued');

      expect(renamed.path, '$root/recovered/Rescued');
      expect(renamed.recovered, isTrue);
    });

    test('the name it has changes nothing', () async {
      take('perf-20261006-201500');
      final capture = (await repo.listCaptures()).single;

      expect(await repo.renameCapture(capture, capture.name), capture);
      expect(Directory(capture.path).existsSync(), isTrue);
    });

    test('refuses a name another take has, recovered or not, and leaves both '
        'as they were', () async {
      take('perf-20261006-201500', files: {'master.wav': 1});
      take('Taken', files: {'master.wav': 2});
      take('Rescued', under: 'recovered', files: {'master.wav': 3});
      final capture = (await repo.listCaptures()).firstWhere(
        (c) => c.name == 'perf-20261006-201500',
      );

      for (final name in ['Taken', 'Rescued']) {
        await expectLater(
          repo.renameCapture(capture, name),
          throwsA(
            isA<PerformanceNameCollision>()
                .having((e) => e.slug, 'slug', name)
                .having((e) => e.toString(), 'toString', contains(name)),
          ),
        );
      }
      expect(File('${capture.path}/master.wav').lengthSync(), 1);
      expect(File('$root/Taken/master.wav').lengthSync(), 2);
      expect(File('$root/recovered/Rescued/master.wav').lengthSync(), 3);
    });

    // A take named so would become the recovered area, on a volume that
    // ignores case too (#679 r5).
    for (final name in ['!!!', 'recovered', 'Recovered', '  recovered  ']) {
      test('refuses "$name"', () async {
        take('perf-20261006-201500');
        final capture = (await repo.listCaptures()).single;

        await expectLater(
          repo.renameCapture(capture, name),
          throwsArgumentError,
        );
        expect(await repo.listCaptures(), [capture]);
      });
    }

    test('refuses a take that is not finished', () async {
      final dir = take('perf-20261006-201500', finalized: false);

      await expectLater(
        repo.renameCapture(
          CaptureSummary(
            path: dir,
            name: 'x',
            durationFrames: 0,
            sampleRate: 48000,
            parts: const [],
          ),
          'Encore',
        ),
        throwsArgumentError,
      );
      expect(Directory(dir).existsSync(), isTrue);
    });

    test('is refused while a render or a copy uses the take', () async {
      take('perf-20261006-201500');
      final capture = (await repo.listCaptures()).single;
      engine.renderProgress = const PerformanceRenderProgress(
        done: false,
        progressPercent: 40,
      );
      await expectLater(
        repo.renameCapture(capture, 'Encore'),
        throwsA(isA<PerformanceCaptureBusy>()),
      );

      engine.renderProgress = PerformanceRenderProgress.empty;
      guards.enter(
        GuardKind.transfer,
        GuardScope.internal(item: capture.path),
        purpose: 'Exporting',
      );
      await expectLater(
        repo.renameCapture(capture, 'Encore'),
        throwsA(isA<GuardRefused>()),
      );
      expect(await repo.listCaptures(), [capture]);
    });
  });

  group('deleteCapture', () {
    test('deletes a finished take, recovered or not', () async {
      take('perf-20261006-201500');
      take('perf-20261005-090000', under: 'recovered');

      for (final capture in await repo.listCaptures()) {
        await repo.deleteCapture(capture);
      }

      expect(await repo.listCaptures(), isEmpty);
      expect(Directory(root).existsSync(), isTrue);
      expect(Directory('$root/recovered').existsSync(), isTrue);
    });

    test('refuses anything that is not a finished take', () async {
      final dir = take('perf-20261006-201500', finalized: false);
      final outside = Directory('${tempDir.path}/elsewhere')..createSync();
      // A finished take, but not one of this repository's.
      final foreign = '${outside.path}/perf-20261006-201500';
      Directory(foreign).createSync();
      File('$root/perf-20261006-201500/performance.json')
          .copySync('$foreign/performance.json');
      File('$foreign/performance.json').writeAsStringSync(
        File('$foreign/performance.json')
            .readAsStringSync()
            .replaceFirst('"finalized":false', '"finalized":true'),
      );
      CaptureSummary at(String path) => CaptureSummary(
        path: path,
        name: 'x',
        durationFrames: 0,
        sampleRate: 48000,
        parts: const [],
      );

      for (final path in [
        dir,
        outside.path,
        foreign,
        '$root/recovered',
        root,
      ]) {
        await expectLater(
          repo.deleteCapture(at(path)),
          throwsArgumentError,
          reason: path,
        );
      }
      expect(Directory(dir).existsSync(), isTrue);
      expect(outside.existsSync(), isTrue);
      expect(Directory(foreign).existsSync(), isTrue);
    });

    test('is refused while a render may be writing into a bundle', () async {
      take('perf-20261006-201500');
      final capture = (await repo.listCaptures()).single;
      engine.renderProgress = const PerformanceRenderProgress(
        done: false,
        progressPercent: 40,
      );

      await expectLater(
        repo.deleteCapture(capture),
        throwsA(isA<PerformanceCaptureBusy>()),
      );
      expect(Directory(capture.path).existsSync(), isTrue);
    });

    test('is refused by the guard table during a shutdown, and holds its '
        'guard only while it deletes', () async {
      take('perf-20261006-201500');
      final capture = (await repo.listCaptures()).single;
      final restart = guards.enter(
        GuardKind.restart,
        const GuardScope.internal(),
        purpose: 'restart',
      );

      await expectLater(
        repo.deleteCapture(capture),
        throwsA(isA<GuardRefused>()),
      );
      expect(Directory(capture.path).existsSync(), isTrue);

      restart.release();
      await repo.deleteCapture(capture);
      expect(guards.active, isEmpty);
    });
  });

  group('deleteCapture, atomically (#1265 review)', () {
    test('takes the whole take out of the listing in one rename, and is '
        'refused while an export reads it', () async {
      take('perf-20261006-201500', files: {'master.wav': 10});
      final capture = (await repo.listCaptures()).single;
      final export = guards.enter(
        GuardKind.transfer,
        GuardScope.internal(item: capture.path),
        purpose: 'Exporting',
      );

      await expectLater(
        repo.deleteCapture(capture),
        throwsA(
          isA<GuardRefused>().having(
            (e) => e.blockers.single.purpose,
            'blocker',
            'Exporting',
          ),
        ),
      );
      expect(Directory(capture.path).existsSync(), isTrue);

      export.release();
      PerformanceRepository.debugBeforeDeleting = (doomed) {
        // Hidden whole before any file goes.
        expect(Directory(capture.path).existsSync(), isFalse);
        expect(File('$doomed/master.wav').existsSync(), isTrue);
        expect(File('$doomed/performance.json').existsSync(), isTrue);
      };
      addTearDown(() => PerformanceRepository.debugBeforeDeleting = null);
      await repo.deleteCapture(capture);
      expect(Directory(root).listSync(), isEmpty);
    });

    test('a delete a cut left half done is hidden, and the next boot '
        'finishes it', () async {
      take('perf-20261006-201600');
      // A cut part-way: the hidden take may still hold its finished sidecar.
      final half = Directory(
        take(
          '.perf-20261006-201500${PerformanceRepository.deletingSuffix}',
          slug: 'perf-20261006-201500',
          files: {'master.wav': 1},
        ),
      );
      final recoveredHalf = Directory(
        '$root/recovered/.perf-x${PerformanceRepository.deletingSuffix}',
      )..createSync(recursive: true);

      expect((await repo.listCaptures()).map((c) => c.name), [
        'perf-20261006-201600',
      ]);

      await repo.runBootRecovery();

      expect(half.existsSync(), isFalse);
      expect(recoveredHalf.existsSync(), isFalse);
      expect(Directory('$root/perf-20261006-201600').existsSync(), isTrue);
    });

    test(
      'a leftover of an earlier delete of the same name is cleared first',
      () async {
        take('perf-20261006-201500');
        Directory(
          '$root/.perf-20261006-201500${PerformanceRepository.deletingSuffix}',
        ).createSync();
        final capture = (await repo.listCaptures()).single;

        await repo.deleteCapture(capture);

        expect(Directory(root).listSync(), isEmpty);
      },
    );
  });

  test('rendering says whether the render slot is busy', () {
    expect(repo.rendering, isFalse);
    engine.renderProgress = const PerformanceRenderProgress(
      done: false,
      progressPercent: 10,
    );
    expect(repo.rendering, isTrue);
  });

  group('Preview', () {
    test("plays the main output's first part", () async {
      take(
        'perf-20261006-201500',
        parts: [
          part(1, 1, 'input-0-001.wav'),
          part(0, 2, 'master-002.wav'),
          part(0, 1, 'master-001.wav'),
        ],
        files: {'master-001.wav': 10, 'master-002.wav': 10},
      );
      final capture = (await repo.listCaptures()).single;

      final started = await repo.startAudition(capture);

      expect(started.result, EngineResult.ok);
      expect(engine.auditionPaths, ['${capture.path}/master-001.wav']);
    });

    test('is heard and drawn from its listening copy, while a DAW gets the '
        'take as it was played', () async {
      take(
        'perf-20261006-201500',
        parts: [part(0, 1, 'master-001.wav'), part(1, 1, 'input-0-001.wav')],
        files: {
          'master-001.wav': 10,
          'input-0-001.wav': 10,
          'listening/master-001.wav': 8,
        },
      );
      final capture = (await repo.listCaptures()).single;
      engine.peaksOf = (_, buckets) => Float32List(buckets);

      await repo.startAudition(capture);
      await repo.readPeaks(capture, buckets: 8);

      final copy = '${capture.path}/listening/master-001.wav';
      expect(engine.auditionPaths, [copy]);
      expect(engine.peaksRequests.map((r) => r.$1), [copy]);
      final heard = repo.listeningParts(capture).single;
      expect(heard.frames, capture.masterParts.single.frames);
      expect(heard.bytes, 8);
      expect(repo.dawPackageFiles(capture), [
        'master-001.wav',
        'input-0-001.wav',
      ]);
    });

    test('a listening copy that lacks a part, holds a link or is not named '
        'yet is not used', () async {
      final parts = [
        part(0, 1, 'master-001.wav'),
        part(0, 2, 'master-002.wav'),
      ];
      const one = 'listening/master-001.wav';
      take('perf-20261006-201500', parts: parts, files: {one: 8});
      final linked = take(
        'perf-20261006-201600',
        parts: parts,
        files: {one: 8, 'elsewhere.wav': 8},
      );
      Link('$linked/listening/master-002.wav')
          .createSync('$linked/elsewhere.wav');
      take(
        'perf-20261006-201700',
        parts: parts,
        files: {
          'listening.part/master-001.wav': 8,
          'listening.part/master-002.wav': 8,
        },
      );

      for (final capture in await repo.listCaptures()) {
        expect(repo.listeningParts(capture), capture.masterParts);
      }
    });

    test(
      'a take without a main-output file is refused before the engine',
      () async {
        take('perf-20261006-201500', parts: [part(0, 1, 'master-001.wav')]);
        take('perf-20261006-201600', parts: [part(1, 1, 'input-0-001.wav')]);

        for (final capture in await repo.listCaptures()) {
          final started = await repo.startAudition(capture);
          expect(started.result, EngineResult.invalid);
        }
        expect(engine.auditionPaths, isEmpty);
      },
    );

    test('the waveform spans every main-output part, each in proportion to '
        'its length', () async {
      take(
        'perf-20261006-201500',
        parts: [
          part(0, 1, 'master-001.wav', frames: 3000),
          part(0, 2, 'master-002.wav'),
        ],
        files: {'master-001.wav': 10, 'master-002.wav': 10},
      );
      final capture = (await repo.listCaptures()).single;
      engine.peaksOf = (path, buckets) => Float32List.fromList(
        List.filled(buckets, path.endsWith('001.wav') ? 0.25 : 0.5),
      );

      final peaks = await repo.readPeaks(capture, buckets: 8);

      expect(engine.peaksRequests.map((r) => r.$2), [6, 2]);
      expect(peaks, [0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.5, 0.5]);
    });

    test('no waveform when a part does not read or there is none', () async {
      take(
        'perf-20261006-201500',
        parts: [part(0, 1, 'master-001.wav'), part(0, 2, 'master-002.wav')],
        files: {'master-001.wav': 10},
      );
      take('perf-20261006-201600', parts: <Object>[]);
      engine.peaksOf = (_, buckets) => Float32List(buckets);

      for (final capture in await repo.listCaptures()) {
        expect(await repo.readPeaks(capture, buckets: 8), isNull);
      }
    });
  });
}
