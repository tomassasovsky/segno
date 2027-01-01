import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart'
    hide AuditionStart, AuditionState, EngineResult, LooperMode, TempoSource;
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/testing.dart';
import 'package:wav_codec/wav_codec.dart';

import 'helpers/bundle_files.dart';
import 'helpers/fake_session_engine.dart';

void main() {
  late Directory root;
  var clock = DateTime(2026, 10, 6, 12);

  setUp(() {
    root = Directory.systemTemp.createTempSync('segno_sessions_root');
    clock = DateTime(2026, 10, 6, 12);
  });
  tearDown(() => root.deleteSync(recursive: true));

  SessionRepository repo({bool withRoot = true, AudioEngine? engine}) =>
      SessionRepository(
        guards: GuardRegistry(),
        engine: engine ?? FakeSessionEngine(),
        sessionsRoot: withRoot ? () async => root.path : null,
        now: () => clock,
        syncDirectory: (_) {},
      );

  /// A chain envelope with [n] entries, the shape the manifest stores.
  String chain(int n) => jsonEncode({
    'chainEnabled': true,
    'entries': [
      for (var i = 0; i < n; i++) {'type': 3, 'params': <double>[]},
    ],
  });

  /// Writes a bundle directory [id] (under [folder] when given) with a
  /// manifest at schema [version]; [name] and [extra] are merged in.
  Directory makeBundle(
    String id, {
    String? folder,
    String? name,
    int version = Session.formatVersion,
    Map<String, Object?> extra = const {},
    DateTime? modifiedAt,
  }) {
    final parent = folder == null ? root.path : '${root.path}/$folder';
    final dir = Directory('$parent/$id')..createSync(recursive: true);
    final manifest = File('${dir.path}/${Session.manifestName}')
      ..writeAsStringSync(
        jsonEncode({
          'version': version,
          'name': ?name,
          'sampleRate': 48000,
          'channels': 1,
          'baseLengthFrames': 0,
          'tracks': <Object>[],
          ...extra,
        }),
      );
    if (modifiedAt != null) manifest.setLastModifiedSync(modifiedAt);
    return dir;
  }

  group('listSessions', () {
    test('lists every bundle at the root and one folder down, skipping folders '
        'and interrupted saves', () async {
      makeBundle('s-a');
      makeBundle('s-b', folder: 'Gigs');
      Directory('${root.path}/Empty folder').createSync();
      // A save that never reached its manifest: layer WAVs, no manifest.
      // It is not a folder either, so a bundle nested in it is not filed.
      Directory('${root.path}/s-interrupted').createSync();
      File('${root.path}/s-interrupted/track0_lane0_L0.wav').createSync();
      makeBundle('s-nested', folder: 's-interrupted');
      // A second level is ignored.
      makeBundle('s-deep', folder: 'Gigs/Nested');
      File('${root.path}/stray.txt').createSync();

      final sessions = await repo().listSessions();

      expect(sessions.map((s) => s.id), unorderedEquals(['s-a', 's-b']));
      expect(sessions.singleWhere((s) => s.id == 's-a').folder, isNull);
      expect(sessions.singleWhere((s) => s.id == 's-b').folder, 'Gigs');
    });

    test('a row carries the looper mode the manifest names, and none for a '
        'name this build does not know (#1921)', () async {
      makeBundle('s-song', extra: {'looperMode': 'song'});
      makeBundle('s-future', extra: {'looperMode': 'orbit'});
      makeBundle('s-none');

      final byId = {for (final s in await repo().listSessions()) s.id: s};

      expect(byId['s-song']!.looperMode, LooperMode.song);
      expect(byId['s-future']!.looperMode, isNull);
      expect(byId['s-none']!.looperMode, isNull);
    });

    test('a row names the instruments in slot order (SEG-309)', () async {
      makeBundle(
        's-keys',
        extra: {
          'instruments': {
            'definitions': [
              {'slot': 2, 'name': 'Lead'},
              {'slot': 0, 'name': 'Bass'},
              {'slot': 1},
              'not one',
            ],
          },
        },
      );
      makeBundle('s-none', extra: {'instruments': 7});

      final byId = {for (final s in await repo().listSessions()) s.id: s};

      expect(byId['s-keys']!.instruments, ['Bass', 'Lead']);
      expect(byId['s-none']!.instruments, isEmpty);
    });

    test('a legacy bundle lists under its directory name', () async {
      makeBundle('Evening loop');

      final summary = (await repo().listSessions()).single;

      expect(summary.id, 'Evening loop');
      expect(summary.name, 'Evening loop');
      expect(summary.unreadable, isFalse);
    });

    test('a bundle with a manifest name lists under that name', () async {
      makeBundle('s-20261006-120000', name: 'Night loop');

      final summary = (await repo().listSessions()).single;

      expect(summary.id, 's-20261006-120000');
      expect(summary.name, 'Night loop');
    });

    test('a blank manifest name falls back to the id', () async {
      makeBundle('s-blank', name: '   ');
      expect((await repo().listSessions()).single.name, 's-blank');
    });

    test('carries tempo, signature, track and FX counts without a full '
        'decode', () async {
      makeBundle(
        's-facts',
        extra: {
          'tempoBpm': 84,
          'tsNum': 3,
          'tsDen': 4,
          'tracks': [
            {'channel': 0},
            {'channel': 2},
          ],
          'laneChains': [
            {'channel': 0, 'lane': 0, 'encoded': chain(3)},
          ],
          'monitors': [
            {'input': 0, 'encoded': chain(2)},
          ],
          'trackChains': [
            {'channel': 0, 'encoded': chain(1)},
          ],
          'outputChains': [
            {
              'bus': 0,
              'encoded': jsonEncode([1, 2, 3, 4]),
            },
          ],
          'allTracksChain': chain(5),
        },
      );

      final summary = (await repo().listSessions()).single;

      expect(summary.tempoBpm, 84);
      expect(summary.tsNum, 3);
      expect(summary.tsDen, 4);
      expect(summary.trackCount, 2);
      expect(summary.populatedChannels, [0, 2]);
      expect(summary.fxCount, 3 + 2 + 1 + 4 + 5);
    });

    test('reads populated channels leniently', () async {
      makeBundle(
        's-odd',
        extra: {
          'tracks': [
            'junk',
            {'channel': 'one'},
            {'channel': 5},
          ],
        },
      );
      makeBundle('s-none', extra: {'tracks': 'not a list'});

      final sessions = await repo().listSessions();

      expect(sessions.singleWhere((s) => s.id == 's-odd').populatedChannels, [
        5,
      ]);
      expect(
        sessions.singleWhere((s) => s.id == 's-none').populatedChannels,
        isEmpty,
      );
    });

    test(
      'a bundle whose manifest does not decode still lists, unreadable',
      () async {
        Directory('${root.path}/s-bad').createSync();
        File('${root.path}/s-bad/${Session.manifestName}')
            .writeAsStringSync('{not json');
        makeBundle('s-future', version: 999);

        final sessions = await repo().listSessions();

        final bad = sessions.singleWhere((s) => s.id == 's-bad');
        expect(bad.unreadable, isTrue);
        expect(bad.name, 's-bad');
        // A newer schema still decodes as JSON: listed, readable as a row,
        // refused only on preview/open.
        final future = sessions.singleWhere((s) => s.id == 's-future');
        expect(future.unreadable, isFalse);
      },
    );

    test('sorts newest save first, unknown dates last, then by name', () async {
      final now = DateTime(2026, 10, 6, 12);
      makeBundle(
        's-old',
        name: 'zebra',
        modifiedAt: now.subtract(const Duration(days: 2)),
      );
      makeBundle('s-new', name: 'apple', modifiedAt: now);
      makeBundle(
        's-mid',
        name: 'Mango',
        modifiedAt: now.subtract(const Duration(days: 1)),
      );

      final names = (await repo().listSessions()).map((s) => s.name).toList();

      expect(names, ['apple', 'Mango', 'zebra']);
    });

    test('is empty when the root does not exist yet', () async {
      final missing = SessionRepository(
        guards: GuardRegistry(),
        engine: FakeSessionEngine(),
        sessionsRoot: () async => '${root.path}/never-created',
        syncDirectory: (_) {},
      );
      expect(await missing.listSessions(), isEmpty);
    });
  });

  group('listFolders', () {
    test(
      'lists folders only, sorted, never bundles or interrupted saves',
      () async {
        Directory('${root.path}/Studio').createSync();
        Directory('${root.path}/gigs').createSync();
        makeBundle('s-a');
        Directory('${root.path}/s-interrupted').createSync();
        File('${root.path}/s-interrupted/${SessionRepository.mixdownName}')
            .createSync();

        expect(await repo().listFolders(), ['gigs', 'Studio']);
      },
    );

    test('is empty when the root does not exist yet', () async {
      final missing = SessionRepository(
        guards: GuardRegistry(),
        engine: FakeSessionEngine(),
        sessionsRoot: () async => '${root.path}/never-created',
        syncDirectory: (_) {},
      );
      expect(await missing.listFolders(), isEmpty);
    });
  });

  group('createFolder and deleteFolder', () {
    test('creates a folder directory under the root', () async {
      await repo().createFolder('Gigs 2026');
      expect(Directory('${root.path}/Gigs 2026').existsSync(), isTrue);
      expect(await repo().listFolders(), ['Gigs 2026']);
    });

    test('refuses a name a folder or bundle already has', () async {
      await repo().createFolder('Taken');
      makeBundle('Bundle');
      await expectLater(
        repo().createFolder('Taken!'), // folds to Taken
        throwsA(isA<SessionNameCollision>()),
      );
      await expectLater(
        repo().createFolder('Bundle'),
        throwsA(isA<SessionNameCollision>()),
      );
    });

    test('refuses a folder name shaped like a session id', () async {
      await expectLater(
        repo().createFolder('s-20261006-120000'),
        throwsArgumentError,
      );
      expect(Directory('${root.path}/s-20261006-120000').existsSync(), isFalse);
    });

    test('refuses an invalid folder name', () async {
      await expectLater(repo().createFolder('  '), throwsArgumentError);
    });

    test('deletes an empty folder and refuses a non-empty one', () async {
      await repo().createFolder('Empty');
      makeBundle('s-a', folder: 'Full');

      await repo().deleteFolder('Empty');
      expect(Directory('${root.path}/Empty').existsSync(), isFalse);

      await expectLater(
        repo().deleteFolder('Full'),
        throwsA(isA<SessionFolderNotEmpty>()),
      );
      expect(Directory('${root.path}/Full/s-a').existsSync(), isTrue);
    });

    test(
      'refuses a folder holding an interrupted save, and keeps it',
      () async {
        await repo().createFolder('Gigs');
        final interrupted = File('${root.path}/Gigs/s-x/track0_lane0_L0.wav')
          ..createSync(recursive: true);

        await expectLater(
          repo().deleteFolder('Gigs'),
          throwsA(isA<SessionFolderNotEmpty>()),
        );
        expect(interrupted.existsSync(), isTrue);
      },
    );

    test('refuses a folder holding any non-empty directory, and deletes one '
        'holding only empty directories', () async {
      await repo().createFolder('Held');
      final kept = File('${root.path}/Held/notes/readme.txt')
        ..createSync(recursive: true);
      await repo().createFolder('Hollow');
      Directory('${root.path}/Hollow/empty').createSync();

      await expectLater(
        repo().deleteFolder('Held'),
        throwsA(isA<SessionFolderNotEmpty>()),
      );
      expect(kept.existsSync(), isTrue);
      await repo().deleteFolder('Hollow');
      expect(Directory('${root.path}/Hollow').existsSync(), isFalse);
    });

    test('deleting a missing folder or a bundle is a no-op', () async {
      makeBundle('s-a');
      await expectLater(repo().deleteFolder('Ghost'), completes);
      await expectLater(repo().deleteFolder('s-a'), completes);
      expect(Directory('${root.path}/s-a').existsSync(), isTrue);
    });
  });

  group('renameFolder', () {
    test(
      'renames the folder; its sessions move with it and keep their ids',
      () async {
        makeBundle('s-a', folder: 'Gigs', name: 'Set');

        await repo().renameFolder('Gigs', 'Shows');

        expect(await repo().listFolders(), ['Shows']);
        final listed = (await repo().listSessions()).single;
        expect(listed.id, 's-a');
        expect(listed.folder, 'Shows');
        expect(await repo().bundlePathOf('s-a'), '${root.path}/Shows/s-a');
      },
    );

    test(
      'refuses a taken name, an id-shaped name and a missing folder',
      () async {
        await repo().createFolder('Gigs');
        await repo().createFolder('Shows');
        makeBundle('s-b');

        await expectLater(
          repo().renameFolder('Gigs', 'Shows'),
          throwsA(isA<SessionNameCollision>()),
        );
        await expectLater(
          repo().renameFolder('Gigs', 's-b'),
          throwsA(isA<SessionNameCollision>()),
        );
        await expectLater(
          repo().renameFolder('Gigs', 's-20261006-120000'),
          throwsArgumentError,
        );
        await expectLater(
          repo().renameFolder('Ghost', 'X'),
          throwsArgumentError,
        );
        expect(await repo().listFolders(), ['Gigs', 'Shows']);
      },
    );

    test('renaming a folder to its own name is a no-op', () async {
      await repo().createFolder('Gigs');
      await expectLater(repo().renameFolder('Gigs', 'Gigs'), completes);
      expect(await repo().listFolders(), ['Gigs']);
    });
  });

  group('moveSession', () {
    test('moves a bundle into a folder and back to Unfiled', () async {
      makeBundle('s-a');
      await repo().createFolder('Gigs');

      await repo().moveSession('s-a', folder: 'Gigs');
      expect(Directory('${root.path}/Gigs/s-a').existsSync(), isTrue);
      expect(Directory('${root.path}/s-a').existsSync(), isFalse);
      expect((await repo().listSessions()).single.folder, 'Gigs');

      await repo().moveSession('s-a');
      expect(Directory('${root.path}/s-a').existsSync(), isTrue);
      expect((await repo().listSessions()).single.folder, isNull);
    });

    test('refuses a folder that does not exist', () async {
      makeBundle('s-a');
      await expectLater(
        repo().moveSession('s-a', folder: 'Nowhere'),
        throwsArgumentError,
      );
      expect(Directory('${root.path}/s-a').existsSync(), isTrue);
    });

    test('a move to the same place or of a missing id is a no-op', () async {
      makeBundle('s-a');
      await expectLater(repo().moveSession('s-a'), completes);
      await expectLater(repo().moveSession('ghost'), completes);
      expect(Directory('${root.path}/s-a').existsSync(), isTrue);
    });
  });

  group('bundlePathOf', () {
    test('resolves an existing bundle wherever it sits', () async {
      makeBundle('s-a');
      makeBundle('s-b', folder: 'Gigs');
      expect(await repo().bundlePathOf('s-a'), '${root.path}/s-a');
      expect(await repo().bundlePathOf('s-b'), '${root.path}/Gigs/s-b');
    });

    test('resolves a new id to the root (Unfiled)', () async {
      expect(await repo().bundlePathOf('s-new'), '${root.path}/s-new');
    });

    test('refuses an id that is not a directory name', () async {
      await expectLater(repo().bundlePathOf(''), throwsArgumentError);
      await expectLater(repo().bundlePathOf('../x'), throwsArgumentError);
      await expectLater(repo().bundlePathOf('a/b'), throwsArgumentError);
    });
  });

  group('newSessionId', () {
    test('stamps the clock and suffixes a same-second collision', () async {
      expect(await repo().newSessionId(), 's-20261006-120000');
      makeBundle('s-20261006-120000');
      expect(await repo().newSessionId(), 's-20261006-120000-2');
      makeBundle('s-20261006-120000-3', folder: 'Gigs');
      expect(await repo().newSessionId(), 's-20261006-120000-4');
      clock = DateTime(2026, 10, 6, 12, 0, 1);
      expect(await repo().newSessionId(), 's-20261006-120001');
    });

    test('reserves the id by creating its directory at the root', () async {
      final id = await repo().newSessionId();

      expect(Directory('${root.path}/$id').existsSync(), isTrue);
      expect(Directory('${root.path}/$id').listSync(), isEmpty);
      // Two ids issued in the same second before either is written (a Save
      // as and a Duplicate) never share a directory.
      expect(await repo().newSessionId(), isNot(id));
    });

    test('treats a folder or an interrupted save named like an id as '
        'taken', () async {
      makeBundle('s-gig', folder: 's-20261006-120000');
      Directory('${root.path}/Gigs/s-20261006-120000-2')
          .createSync(recursive: true);
      File('${root.path}/Gigs/s-20261006-120000-2/track0_lane0_L0.wav')
          .createSync();

      final id = await repo().newSessionId();

      expect(id, 's-20261006-120000-3');
      expect(await repo().bundlePathOf(id), '${root.path}/s-20261006-120000-3');
      expect((await repo().listSessions()).single.id, 's-gig');
    });

    test(
      'a duplicate in the same second as a Save as takes its own id',
      () async {
        await repo().createFolder('Gigs');
        makeBundle('s-a', folder: 'Gigs', name: 'Source');
        final saveAsId = await repo().newSessionId();

        final copyId = await repo().duplicateSession('s-a', 'Copy');

        expect(copyId, isNot(saveAsId));
        expect(Directory('${root.path}/$saveAsId').listSync(), isEmpty);
        expect(
          File('${root.path}/Gigs/$copyId/${Session.manifestName}')
              .existsSync(),
          isTrue,
        );
      },
    );
  });

  group('reservations', () {
    test('a reservation in flight is no folder', () async {
      await repo().newSessionId();

      expect(await repo().listFolders(), isEmpty);
    });

    test('an empty reservation a crash left behind is no folder, and a '
        'folder named like an id that holds something still is', () async {
      Directory('${root.path}/s-20261006-115959').createSync();
      Directory('${root.path}/s-20261006-115959-2').createSync();
      makeBundle('s-gig', folder: 's-20261006-110000');

      expect(await repo().listFolders(), ['s-20261006-110000']);
      expect((await repo().listSessions()).single.folder, 's-20261006-110000');
    });

    test('a leftover reservation is still taken for new ids', () async {
      Directory('${root.path}/s-20261006-120000').createSync();

      expect(await repo().newSessionId(), 's-20261006-120000-2');
    });
  });

  group('releaseSessionId', () {
    test('removes a reservation that nothing was written into', () async {
      final id = await repo().newSessionId();

      await repo().releaseSessionId(id);

      expect(Directory('${root.path}/$id').existsSync(), isFalse);
      expect(await repo().listFolders(), isEmpty);
    });

    test('removes what a failed save wrote into it, so its name is free '
        'again (SEG-106)', () async {
      final id = await repo().newSessionId();
      File('${root.path}/$id/track0_lane0_L0.wav').createSync();
      File('${root.path}/$id/${Session.manifestName}')
          .writeAsStringSync(jsonEncode({'formatVersion': 11, 'name': 'Mine'}));

      await repo().releaseSessionId(id);
      await repo().releaseSessionId('s-ghost');

      expect(Directory('${root.path}/$id').existsSync(), isFalse);
      expect(await repo().listSessions(), isEmpty);
    });
  });

  group('nextAutomaticName', () {
    test('returns the smallest unused number, case-insensitively', () async {
      makeBundle('s-1', name: 'New session 1');
      makeBundle('s-3', name: 'new session 3');
      expect(await repo().nextAutomaticName('New session'), 'New session 2');
      makeBundle('s-2', name: 'New Session 2');
      expect(await repo().nextAutomaticName('New session'), 'New session 4');
    });

    test('starts at 1 on an empty catalog', () async {
      expect(await repo().nextAutomaticName('New session'), 'New session 1');
    });
  });

  group('renameSession', () {
    test(
      'rewrites only the manifest name; every WAV is byte-identical',
      () async {
        final engine = FakeSessionEngine()
          ..seedLayers(0, [
            Float32List.fromList([1, 1, 1, 1]),
            Float32List.fromList([2, 2, 2, 2]),
          ], undoDepth: 1);
        final dir = await repo().bundlePathOf('s-a');
        await repo(engine: engine)
            .save(dir, settings: const SessionSettings(), name: 'Old name');
        final before = {
          for (final f in Directory(dir).listSync().whereType<File>())
            f.path: f.readAsBytesSync(),
        };

        await repo().renameSession('s-a', 'New name');

        expect(Directory(dir).existsSync(), isTrue, reason: 'identity kept');
        for (final entry in before.entries) {
          if (entry.key.endsWith(Session.manifestName)) continue;
          expect(File(entry.key).readAsBytesSync(), entry.value);
        }
        final json = jsonDecode(
          File('$dir/${Session.manifestName}').readAsStringSync(),
        ) as Map<String, dynamic>;
        expect(json['name'], 'New name');
        expect(json['version'], Session.formatVersion);
        expect((await repo().listSessions()).single.name, 'New name');
        // The renamed bundle still loads.
        final bundle = await repo().read(dir);
        expect(bundle.session.name, 'New name');
        expect((await stemsOf(bundle.laneStems))[(0, 0)], hasLength(2));
      },
    );

    test('names a legacy bundle without moving it', () async {
      makeBundle('Evening loop');
      await repo().renameSession('Evening loop', 'Night loop');
      expect(Directory('${root.path}/Evening loop').existsSync(), isTrue);
      final summary = (await repo().listSessions()).single;
      expect(summary.id, 'Evening loop');
      expect(summary.name, 'Night loop');
    });

    test(
      'throws SessionNameCollision when another session has the name',
      () async {
        makeBundle('s-a', name: 'Keep');
        makeBundle('s-b', name: 'Clash');
        await expectLater(
          repo().renameSession('s-a', 'Clash!'), // folds to Clash
          throwsA(
            isA<SessionNameCollision>().having((e) => e.slug, 'slug', 'Clash'),
          ),
        );
        expect(
          (await repo().listSessions()).map((s) => s.name),
          unorderedEquals(['Keep', 'Clash']),
        );
      },
    );

    test('a name differing only by case is not a collision, as on the '
        'case-sensitive appliance', () async {
      makeBundle('s-a', name: 'Keep');
      makeBundle('s-b', name: 'Song');

      await repo().renameSession('s-a', 'song');

      expect(
        (await repo().listSessions()).map((s) => s.name),
        unorderedEquals(['song', 'Song']),
      );
    });

    test(
      'replaces the manifest by rename, never rewriting it in place',
      () async {
        makeBundle('s-a', name: 'Old');
        final manifest = '${root.path}/s-a/${Session.manifestName}';
        final before = File(manifest).readAsBytesSync();
        // A hard link shares the file's data: an in-place write shows through
        // it, a new file renamed over the path does not.
        final linked = '${root.path}/manifest-link';
        expect(Process.runSync('ln', [manifest, linked]).exitCode, 0);

        await repo().renameSession('s-a', 'New');

        expect(File(linked).readAsBytesSync(), before);
        expect((await repo().listSessions()).single.name, 'New');
        expect(File('$manifest.tmp').existsSync(), isFalse);
      },
      skip: Platform.isWindows ? 'needs ln' : null,
    );

    test('a failed manifest write leaves the old manifest intact', () async {
      makeBundle('s-a', name: 'Old');
      final manifest = File('${root.path}/s-a/${Session.manifestName}');
      final before = manifest.readAsBytesSync();
      // A directory where the temp file goes makes the write fail.
      Directory('${manifest.path}.tmp/blocker').createSync(recursive: true);

      await expectLater(
        repo().renameSession('s-a', 'New'),
        throwsA(isA<FileSystemException>()),
      );

      expect(manifest.readAsBytesSync(), before);
    });

    test('renaming to its own name, or a missing id, is a no-op', () async {
      makeBundle('s-a', name: 'Same');
      final manifest = File('${root.path}/s-a/${Session.manifestName}');
      final before = manifest.readAsBytesSync();
      await repo().renameSession('s-a', 'Same');
      expect(manifest.readAsBytesSync(), before);
      await expectLater(repo().renameSession('ghost', 'X'), completes);
    });

    test('throws ArgumentError for an invalid name or id', () async {
      makeBundle('s-a');
      await expectLater(repo().renameSession('s-a', '  '), throwsArgumentError);
      await expectLater(
        repo().renameSession('../s-a', 'X'),
        throwsArgumentError,
      );
    });
  });

  group('duplicateSession', () {
    test('copies the bundle beside its source under a fresh id with the new '
        'name', () async {
      final engine = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      await repo().createFolder('Gigs');
      final dir = '${root.path}/Gigs/s-a';
      await repo(engine: engine)
          .save(dir, settings: const SessionSettings(), name: 'Source');

      final id = await repo().duplicateSession('s-a', 'A Copy');

      expect(id, 's-20261006-120000');
      final copy = Directory('${root.path}/Gigs/$id');
      expect(copy.existsSync(), isTrue);
      expect(Directory(dir).existsSync(), isTrue);
      final copied = await repo().read(copy.path);
      expect(copied.session.name, 'A Copy');
      expect(
        File(layerPath(copy.path)!).readAsBytesSync(),
        File(layerPath(dir)!).readAsBytesSync(),
      );
      final names = (await repo().listSessions()).map((s) => s.name);
      expect(names, unorderedEquals(['Source', 'A Copy']));
    });

    test('throws SessionNameCollision when a session has the name', () async {
      makeBundle('s-a', name: 'Source');
      makeBundle('s-b', name: 'Clash');
      await expectLater(
        repo().duplicateSession('s-a', 'Clash'),
        throwsA(isA<SessionNameCollision>()),
      );
      expect(await repo().listSessions(), hasLength(2));
      await repo().duplicateSession('s-a', 'clash');
      expect(await repo().listSessions(), hasLength(3));
    });

    test('throws StateError when the source is missing', () async {
      await expectLater(
        repo().duplicateSession('ghost', 'New'),
        throwsStateError,
      );
      expect(await repo().listSessions(), isEmpty);
    });

    test(
      'a duplicate carries no orphan layer WAVs from a shrinking re-save',
      () async {
        final dir = await repo().bundlePathOf('s-source');

        // Save a 3-layer history, then re-save single-layer (prunes L1/L2).
        await repo(
          engine: FakeSessionEngine()
            ..seedLayers(
              0,
              [
                Float32List.fromList([1, 1, 1, 1]),
                Float32List.fromList([2, 2, 2, 2]),
                Float32List.fromList([3, 3, 3, 3]),
              ],
              undoDepth: 1,
              redoDepth: 1,
            ),
        ).save(dir, settings: const SessionSettings());
        await repo(
          engine: FakeSessionEngine()
            ..seedTrack(0, Float32List.fromList([9, 9, 9, 9])),
        ).save(dir, settings: const SessionSettings());

        final id = await repo().duplicateSession('s-source', 'Copy');

        final copy = '${root.path}/$id';
        expect(File(layerPath(copy)!).existsSync(), isTrue);
        expect(audioFiles(copy), hasLength(1));
      },
    );

    test(
      'a copy that fails removes what it wrote and leaves the source',
      () async {
        makeBundle('s-a', name: 'Source');
        final unreadable = File('${root.path}/s-a/track0_lane0_L0.wav')
          ..writeAsBytesSync([1, 2, 3]);
        Process.runSync('chmod', ['000', unreadable.path]);
        addTearDown(() => Process.runSync('chmod', ['644', unreadable.path]));

        await expectLater(
          repo().duplicateSession('s-a', 'Copy'),
          throwsA(isA<FileSystemException>()),
        );

        final entries = root.listSync().map((e) => e.path.split('/').last);
        expect(entries, ['s-a']);
        expect(await repo().listFolders(), isEmpty);
        expect((await repo().listSessions()).single.name, 'Source');
      },
      skip: Platform.isWindows ? 'needs chmod' : null,
    );

    test(
      'writes the manifest last, so a copy cut short lists nowhere',
      () async {
        final engine = FakeSessionEngine()
          ..seedLayers(0, [
            Float32List.fromList([1, 1, 1, 1]),
            Float32List.fromList([2, 2, 2, 2]),
          ], undoDepth: 1);
        await repo(engine: engine).save(
          '${root.path}/s-a',
          settings: const SessionSettings(),
          name: 'Source',
        );
        final listedAtEachWrite = <bool>[];
        SessionRepository.debugOnDuplicateWrite = (path) {
          final copy = Directory(path).parent.path;
          listedAtEachWrite.add(
            File('$copy/${Session.manifestName}').existsSync(),
          );
        };
        addTearDown(() => SessionRepository.debugOnDuplicateWrite = null);

        await repo().duplicateSession('s-a', 'Copy');

        // Every layer and the mixdown land before the manifest.
        expect(listedAtEachWrite.length, greaterThan(2));
        expect(listedAtEachWrite.last, isTrue);
        expect(
          listedAtEachWrite.take(listedAtEachWrite.length - 1),
          everyElement(isFalse),
        );
      },
    );

    test('throws ArgumentError when the new name is invalid', () async {
      makeBundle('s-a');
      await expectLater(
        repo().duplicateSession('s-a', '  '),
        throwsArgumentError,
      );
    });
  });

  group('deleteSession', () {
    test('removes the bundle wherever it sits', () async {
      makeBundle('s-a');
      makeBundle('s-b', folder: 'Gigs');
      await repo().deleteSession('s-a');
      await repo().deleteSession('s-b');
      expect(Directory('${root.path}/s-a').existsSync(), isFalse);
      expect(Directory('${root.path}/Gigs/s-b').existsSync(), isFalse);
      expect(Directory('${root.path}/Gigs').existsSync(), isTrue);
    });

    test('is a no-op for a missing session', () async {
      await expectLater(repo().deleteSession('ghost'), completes);
    });

    test('refuses an invalid id', () async {
      await expectLater(repo().deleteSession('..'), throwsArgumentError);
    });
  });

  group('readPreview', () {
    test('derives populated tracks, bars, layers, mutes and FX', () async {
      // 48 kHz, 120 BPM, 4/4: one bar is 96000 frames.
      final engine = FakeSessionEngine()
        ..tempoBpm = 120
        ..tempoSource = le.TempoSource.manual
        ..seedLayers(0, [
          Float32List(96000),
          Float32List(96000),
          Float32List(96000),
        ], undoDepth: 2)
        ..seedTrack(2, Float32List(192000), multiple: 2, muted: true);
      final dir = await repo().bundlePathOf('s-a');
      await repo(engine: engine).save(
        dir,
        settings: const SessionSettings(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
          trackNames: {2: 'Bass'},
        ),
        chains: SessionChains(
          laneChains: [
            SessionLaneChain(channel: 0, lane: 0, encoded: chain(3)),
          ],
          trackChains: [SessionTrackChain(channel: 2, encoded: chain(1))],
          allTracksChain: chain(2),
        ),
        name: 'Evening loop',
      );

      final preview = await repo().readPreview('s-a');

      expect(preview.summary.name, 'Evening loop');
      expect(preview.sampleRate, 48000);
      expect(preview.trackNames, {2: 'Bass'});
      expect(preview.fxCount, 6);
      expect(preview.backingCount, 0);
      expect(preview.tracks.map((t) => t.channel), [0, 2]);
      final first = preview.tracks[0];
      expect(first.bars, 1);
      expect(first.layers, 3);
      expect(first.muted, isFalse);
      expect(first.fxCount, 3);
      expect('$dir/${first.liveLayerFile}', layerPath(dir, layer: 2));
      expect(first.baseLengthFrames, 96000);
      final third = preview.tracks[1];
      expect(third.bars, 2);
      expect(third.layers, 1);
      expect(third.muted, isTrue);
      expect(third.fxCount, 1);
      expect(third.lengthFrames, 192000);
    });

    test('carries the setup: the looper mode and the stored chains by place '
        '(#1921)', () async {
      // Nothing recorded: the session is a setup.
      final engine = FakeSessionEngine()
        ..tempoBpm = 120
        ..tempoSource = le.TempoSource.manual
        ..looperMode = le.LooperMode.song;
      final dir = await repo().bundlePathOf('s-a');
      await repo(engine: engine).save(
        dir,
        settings: const SessionSettings(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
        ),
        chains: SessionChains(
          monitors: [
            SessionMonitor(
              input: 1,
              mode: 'auto',
              outputMask: 1,
              volume: 1,
              muted: false,
              encoded: chain(2),
            ),
            SessionMonitor(
              input: 0,
              mode: 'auto',
              outputMask: 1,
              volume: 1,
              muted: false,
              encoded: chain(1),
            ),
            // An input with no effects is not a chain to name.
            const SessionMonitor(
              input: 2,
              mode: 'auto',
              outputMask: 1,
              volume: 1,
              muted: false,
              encoded: '',
            ),
          ],
          laneChains: [
            SessionLaneChain(channel: 3, lane: 0, encoded: chain(3)),
          ],
          trackChains: [SessionTrackChain(channel: 1, encoded: chain(4))],
          outputChains: [SessionOutputChain(bus: 0, encoded: chain(5))],
          allTracksChain: chain(6),
        ),
      );

      final preview = await repo().readPreview('s-a');

      expect(preview.tracks, isEmpty);
      expect(preview.looperMode, LooperMode.song);
      expect(preview.summary.looperMode, LooperMode.song);
      // Inputs in input order; lanes before tracks.
      expect(preview.inputChains, [chain(1), chain(2)]);
      expect(preview.trackChains, [chain(3), chain(4)]);
      expect(preview.outputChains, [chain(5)]);
      expect(preview.allTracksChain, chain(6));
    });

    test('reports 0 bars without a tempo', () async {
      final engine = FakeSessionEngine()..seedTrack(0, Float32List(1000));
      final dir = await repo().bundlePathOf('s-a');
      await repo(engine: engine).save(dir, settings: const SessionSettings());
      expect((await repo().readPreview('s-a')).tracks.single.bars, 0);
    });

    test('reads a schema-7 bundle from master through its conversion, and '
        'lists its Master chain in the effect count', () async {
      final dir = '${root.path}/s-old';
      Directory(dir).createSync();
      for (final file in Directory(
        'test/fixtures/sessions/v7_master_full',
      ).listSync()) {
        (file as File).copySync('$dir/${file.uri.pathSegments.last}');
      }
      final manifest = File('$dir/${Session.manifestName}').readAsBytesSync();

      final preview = await repo().readPreview('s-old');

      expect(preview.tracks.map((t) => t.channel), [0, 1, 2]);
      expect(preview.tracks.first.layers, 3);
      // Saved before sessions carried names (SEG-252).
      expect(preview.trackNames, isNull);
      // Lane 2, lane 1, track 1, Master and monitor 0: one entry each but
      // lane 0's two.
      expect(preview.fxCount, 6);
      expect(File('$dir/${Session.manifestName}').readAsBytesSync(), manifest);
    });

    test('renames a schema-7 bundle in place and it still previews', () async {
      final dir = '${root.path}/s-old';
      Directory(dir).createSync();
      for (final file in Directory(
        'test/fixtures/sessions/v7_master_full',
      ).listSync()) {
        (file as File).copySync('$dir/${file.uri.pathSegments.last}');
      }

      await repo().renameSession('s-old', 'Old gig');

      final listed = (await repo().listSessions()).single;
      expect((listed.id, listed.name), ('s-old', 'Old gig'));
      final json = jsonDecode(
        File('$dir/${Session.manifestName}').readAsStringSync(),
      ) as Map<String, dynamic>;
      // Only the name changed: the manifest stays schema 7, converted on the
      // next read as before.
      expect(json['version'], 7);
      expect(json['name'], 'Old gig');
      final preview = await repo().readPreview('s-old');
      expect(preview.summary.name, 'Old gig');
      expect(preview.tracks.map((t) => t.channel), [0, 1, 2]);
    });

    test('throws the typed refusal for a newer schema and StateError for a '
        'missing id', () async {
      makeBundle('s-future', version: 999);
      await expectLater(
        repo().readPreview('s-future'),
        throwsA(isA<SessionUnsupportedVersion>()),
      );
      await expectLater(repo().readPreview('ghost'), throwsStateError);
    });
  });

  group('without a configured root', () {
    test('the catalog methods throw StateError', () async {
      final noRoot = repo(withRoot: false);
      await expectLater(noRoot.listSessions(), throwsStateError);
      await expectLater(noRoot.listFolders(), throwsStateError);
      await expectLater(noRoot.bundlePathOf('x'), throwsStateError);
      await expectLater(noRoot.renameSession('a', 'b'), throwsStateError);
      await expectLater(noRoot.deleteSession('a'), throwsStateError);
      await expectLater(noRoot.newSessionId(), throwsStateError);
    });
  });

  group('Listen (plan D10)', () {
    test("hands the bundle's mixdown to the audition voice and reports what "
        'it said', () async {
      final engine = FakeSessionEngine()
        ..auditionAnswer = const le.AuditionStart(
          result: le.EngineResult.ok,
          frames: 5760000,
          sourceRate: 44100,
          truncated: true,
        );
      final dir = makeBundle('s-a', folder: 'Gigs');
      File('${dir.path}/${SessionRepository.mixdownName}').createSync();

      var wanted = true;
      final started = await repo(engine: engine)
          .startAudition('s-a', stillWanted: () => wanted);

      expect(engine.auditioned.single, '${dir.path}/mixdown.wav');
      // The caller's check reaches the engine, which asks it before the
      // start (review M-2).
      wanted = false;
      expect(engine.stillWantedChecks.single!(), isFalse);
      expect(started.truncated, isTrue);
      expect(started.frames, 5760000);
    });

    test('a session with no mixdown, or no bundle, is refused without '
        'reaching the engine', () async {
      final engine = FakeSessionEngine();
      makeBundle('s-empty');

      expect(
        (await repo(engine: engine).startAudition('s-empty')).result,
        EngineResult.invalid,
      );
      expect(
        (await repo(engine: engine).startAudition('s-ghost')).result,
        EngineResult.invalid,
      );
      expect(engine.auditioned, isEmpty);
    });

    test('the preview says whether the bundle has a mixdown to play', () async {
      final engine = FakeSessionEngine()..seedTrack(0, Float32List(4800));
      await repo(engine: engine).save(
        await repo().bundlePathOf('s-a'),
        settings: const SessionSettings(),
      );
      // An empty rig saves no mixdown.
      await repo().save(
        await repo().bundlePathOf('s-b'),
        settings: const SessionSettings(),
      );
      final r = repo();

      expect((await r.readPreview('s-a')).hasMixdown, isTrue);
      expect((await r.readPreview('s-b')).hasMixdown, isFalse);
    });

    test('stop and state go straight to the engine', () {
      final engine = FakeSessionEngine()
        ..auditionNow = const le.AuditionState(
          frames: 100,
          position: 40,
          outputs: 0x3,
        );
      final r = repo(engine: engine);

      expect(r.auditionState().position, 40);
      expect(r.stopAudition(), EngineResult.ok);
      expect(engine.auditionStops, 1);
    });
  });

  group('readPeaks (plan D11)', () {
    const track = SessionPreviewTrack(
      channel: 2,
      lengthFrames: 96000,
      baseLengthFrames: 96000,
      bars: 0,
      layers: 1,
      muted: false,
      fxCount: 0,
      liveLayerFile: 'track2_lane0_L0.wav',
    );

    test('reads the lane-0 live layer', () async {
      final engine = FakeSessionEngine()
        ..peaksAnswer = Float32List.fromList([0.5, 1]);
      final dir = makeBundle('s-a');
      File('${dir.path}/track2_lane0_L0.wav').createSync();

      final peaks = await repo(engine: engine)
          .readPeaks('s-a', track, buckets: 2);

      expect(peaks, [0.5, 1]);
      final read = engine.peakReads.single;
      expect(read.path, '${dir.path}/track2_lane0_L0.wav');
      expect(read.buckets, 2);
    });

    test('a missing layer, a name that is not a layer, or a missing bundle '
        'reads nothing', () async {
      final engine = FakeSessionEngine();
      makeBundle('s-a');
      final r = repo(engine: engine);

      expect(await r.readPeaks('s-a', track), isNull);
      expect(
        await r.readPeaks(
          's-a',
          const SessionPreviewTrack(
            channel: 0,
            lengthFrames: 1,
            baseLengthFrames: 1,
            bars: 0,
            layers: 1,
            muted: false,
            fxCount: 0,
            liveLayerFile: 'session.json',
          ),
        ),
        isNull,
      );
      expect(await r.readPeaks('s-ghost', track), isNull);
      expect(engine.peakReads, isEmpty);
    });
  });

  group('the mixdown in Library > Audio (#1178 Part 7)', () {
    test("reads a mixdown's length, rate and size from its header", () async {
      final dir = makeBundle('s-a');
      final wav = WavCodec.encodeFloat32(
        samples: Float32List(4800),
        sampleRate: 48000,
        channels: 1,
      );
      File('${dir.path}/mixdown.wav').writeAsBytesSync(wav);

      final mixdown = await repo().mixdownOf('s-a');

      expect(
        mixdown,
        SessionMixdown(frames: 4800, sampleRate: 48000, bytes: wav.length),
      );
      expect(mixdown!.duration, const Duration(milliseconds: 100));
      expect('$mixdown', contains('4800'));
      expect(
        mixdown.hashCode,
        SessionMixdown(
          frames: 4800,
          sampleRate: 48000,
          bytes: wav.length,
        ).hashCode,
      );
    });

    test('none without a mixdown, a bundle, or a header that reads', () async {
      makeBundle('s-a');
      final b = makeBundle('s-b');
      File('${b.path}/mixdown.wav').writeAsBytesSync([1, 2, 3]);
      final c = makeBundle('s-c');
      File('${c.path}/mixdown.wav').writeAsBytesSync(Uint8List(44));
      final d = makeBundle('s-d');
      final header = WavCodec.encodeFloat32(
        samples: Float32List(0),
        sampleRate: 48000,
        channels: 1,
      );
      ByteData.sublistView(header).setUint16(22, 0, Endian.little);
      File('${d.path}/mixdown.wav').writeAsBytesSync(header);
      final r = repo();

      for (final id in ['s-a', 's-b', 's-c', 's-d', 's-ghost']) {
        expect(await r.mixdownOf(id), isNull, reason: id);
      }
      expect(
        const SessionMixdown(frames: 1, sampleRate: 0, bytes: 1).duration,
        Duration.zero,
      );
    });

    test("peaks the mixdown through the engine's decoder", () async {
      final engine = FakeSessionEngine()
        ..peaksAnswer = Float32List.fromList([0.5, 1]);
      final dir = makeBundle('s-a');
      File('${dir.path}/mixdown.wav').createSync();
      makeBundle('s-b');
      final r = repo(engine: engine);

      expect(await r.readMixdownPeaks('s-a', buckets: 2), [0.5, 1]);
      expect(engine.peakReads.single.path, '${dir.path}/mixdown.wav');
      expect(await r.readMixdownPeaks('s-b'), isNull);
      expect(await r.readMixdownPeaks('s-ghost'), isNull);
      expect(engine.peakReads, hasLength(1));
    });
  });

  group('the sessions kept off the Sessions face (#1921)', () {
    File faceFile() => File('${root.path}/${SessionRepository.faceListName}');

    test('is empty before any session was hidden', () async {
      makeBundle('s-a');

      expect(await repo().readHiddenFromFace(), isEmpty);
    });

    test('reads back what was written, and the file does not list as a '
        'session or a folder', () async {
      makeBundle('s-a');
      makeBundle('s-b', folder: 'Gigs');
      makeBundle('s-c');
      final r = repo();

      await r.writeHiddenFromFace({'s-b', 's-a'});

      expect(await r.readHiddenFromFace(), {'s-a', 's-b'});
      expect((await r.listSessions()).map((s) => s.id), {'s-a', 's-b', 's-c'});
      expect(await r.listFolders(), ['Gigs']);
    });

    test('creates the root for the first write', () async {
      root.deleteSync(recursive: true);

      await repo().writeHiddenFromFace(const {});

      expect(faceFile().existsSync(), isTrue);
    });

    test('a renamed and a moved session stay hidden', () async {
      makeBundle('s-a', name: 'One');
      makeBundle('s-b', name: 'Two');
      final r = repo();
      await r.createFolder('Gigs');
      await r.writeHiddenFromFace({'s-a', 's-b'});

      await r.renameSession('s-a', 'Uno');
      await r.moveSession('s-b', folder: 'Gigs');

      expect(await r.readHiddenFromFace(), {'s-a', 's-b'});
    });

    test('a deleted session, an id with no bundle and an entry that is no '
        'id are left out', () async {
      makeBundle('s-a');
      makeBundle('s-b');
      final r = repo();
      faceFile().writeAsStringSync(
        jsonEncode({
          'version': 1,
          'hidden': ['s-ghost', 's-a', 7, '../s-a', 's-b', 's-a'],
        }),
      );

      await r.deleteSession('s-b');

      expect(await r.readHiddenFromFace(), {'s-a'});
    });

    test('a file that does not read hides nothing', () async {
      makeBundle('s-a');
      final r = repo();

      faceFile().writeAsStringSync('not json');
      expect(await r.readHiddenFromFace(), isEmpty);
      faceFile().writeAsStringSync(jsonEncode(['s-a']));
      expect(await r.readHiddenFromFace(), isEmpty);
      faceFile().writeAsStringSync(jsonEncode({'hidden': 's-a'}));
      expect(await r.readHiddenFromFace(), isEmpty);
    });

    test('a write that fails leaves the file as it was', () async {
      makeBundle('s-a');
      makeBundle('s-b');
      final r = repo();
      await r.writeHiddenFromFace({'s-a'});
      SessionRepository.debugOnWriteFaceList = (_) =>
          throw const FileSystemException('rename failed');
      addTearDown(() => SessionRepository.debugOnWriteFaceList = null);

      await expectLater(
        r.writeHiddenFromFace({'s-a', 's-b'}),
        throwsA(isA<FileSystemException>()),
      );

      expect(await r.readHiddenFromFace(), {'s-a'});
      expect(File('${faceFile().path}.tmp').existsSync(), isFalse);
    });
  });

  group('the setlists (SEG-309)', () {
    File setlistsFile() =>
        File('${root.path}/${SessionRepository.setlistsName}');

    const gig = Setlist(
      id: 'setlist-1',
      name: 'Friday gig',
      songs: [
        SetlistSong(session: 's-b'),
        SetlistSong(session: 's-a', savedLoops: true),
      ],
    );

    test('are none before one was made', () async {
      expect(await repo().readSetlists(), const SavedSetlists());
    });

    test('read back in order with the song being played, and the file does '
        'not list as a session or a folder', () async {
      makeBundle('s-a');
      makeBundle('s-b', folder: 'Gigs');
      final r = repo();
      const saved = SavedSetlists(
        setlists: [
          gig,
          Setlist(id: 'setlist-2', name: 'Ed covers'),
        ],
        playing: SetlistPosition(setlist: 'setlist-1', song: 's-a'),
      );

      await r.writeSetlists(saved);

      expect(await r.readSetlists(), saved);
      expect((await r.listSessions()).map((s) => s.id), {'s-a', 's-b'});
      expect(await r.listFolders(), ['Gigs']);
    });

    test('leave out a song whose session was deleted, and end the set that '
        'was on it', () async {
      makeBundle('s-a');
      makeBundle('s-b');
      final r = repo();
      await r.writeSetlists(
        const SavedSetlists(
          setlists: [gig],
          playing: SetlistPosition(setlist: 'setlist-1', song: 's-b'),
        ),
      );

      await r.deleteSession('s-b');

      expect(
        await r.readSetlists(),
        SavedSetlists(
          setlists: [
            gig.copyWith(songs: [gig.songs.last]),
          ],
        ),
      );
    });

    test('a file that does not read holds none, and a bad entry is left '
        'out', () async {
      makeBundle('s-a');
      final r = repo();

      setlistsFile().writeAsStringSync('not json');
      expect(await r.readSetlists(), const SavedSetlists());
      setlistsFile().writeAsStringSync(jsonEncode(['s-a']));
      expect(await r.readSetlists(), const SavedSetlists());
      setlistsFile().writeAsStringSync(
        jsonEncode({
          'setlists': [
            7,
            {'id': 'setlist-1'},
            {
              'id': 'setlist-2',
              'name': 'Two',
              'songs': [
                'x',
                {'session': '../s-a', 'savedLoops': true},
                {'session': 's-a', 'savedLoops': false},
                {'session': 's-a', 'savedLoops': true},
              ],
            },
            {'id': 'setlist-2', 'name': 'Again', 'songs': <Object>[]},
          ],
        }),
      );
      expect(
        await r.readSetlists(),
        const SavedSetlists(
          setlists: [
            Setlist(
              id: 'setlist-2',
              name: 'Two',
              songs: [SetlistSong(session: 's-a')],
            ),
          ],
        ),
      );
    });

    test('a file that cannot be read is not taken for none', () async {
      // Bytes that are no text are refused by the read, as a failed disk is.
      setlistsFile().writeAsBytesSync([0xff, 0xfe, 0xff]);
      await expectLater(
        repo().readSetlists(),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('a write that fails leaves the file as it was', () async {
      final r = repo();
      const one = SavedSetlists(
        setlists: [Setlist(id: 'l', name: 'One')],
      );
      await r.writeSetlists(one);
      SessionRepository.debugOnWriteSetlists = (_) =>
          throw const FileSystemException('rename failed');
      addTearDown(() => SessionRepository.debugOnWriteSetlists = null);

      await expectLater(
        r.writeSetlists(const SavedSetlists()),
        throwsA(isA<FileSystemException>()),
      );

      expect(await r.readSetlists(), one);
      expect(File('${setlistsFile().path}.tmp').existsSync(), isFalse);
    });
  });
}
