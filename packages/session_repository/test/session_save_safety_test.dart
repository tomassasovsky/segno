import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/testing.dart';

import 'helpers/bundle_files.dart';
import 'helpers/fake_session_engine.dart';

/// A save over an existing bundle is written beside it and swapped in, so a
/// failure at any write leaves the previous save as it was (rule 2; Part 3
/// review, finding 1).
void main() {
  late Directory root;
  late FakeSessionEngine engine;

  setUp(() {
    root = Directory.systemTemp.createTempSync('segno_save_safety');
    engine = FakeSessionEngine();
  });
  tearDown(() {
    SessionRepository.debugOnSaveWrite = null;
    SessionRepository.debugOnDirectorySync = null;
    root.deleteSync(recursive: true);
  });

  SessionRepository repo() => SessionRepository(
    guards: GuardRegistry(),
    engine: engine,
    sessionsRoot: () async => root.path,
    syncDirectory: (_) {},
  );

  String bundle() => '${root.path}/s-a';

  /// Where a save over the bundle there now is staged.
  String stagePath() {
    final manifest = File('${bundle()}/${Session.manifestName}');
    final mark = const NativeStorageIo()
        .digestBytes(manifest.readAsBytesSync())
        .substring(0, 16);
    return '${bundle()}.$mark.next';
  }

  Map<String, List<int>> snapshotOf(String path) => {
    for (final file in Directory(
      path,
    ).listSync(recursive: true).whereType<File>())
      file.path.substring(path.length + 1): file.readAsBytesSync(),
  };

  List<String> rootEntries() =>
      root
          .listSync()
          .map((e) => e.uri.pathSegments.lastWhere((s) => s.isNotEmpty))
          .toList()
        ..sort();

  /// Saves a 4-frame take as `Old`, then arms an 8-frame take for the next
  /// save.
  Future<Map<String, List<int>>> savedOldThenEdited() async {
    engine.seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
    await repo().save(bundle(), settings: const SessionSettings(), name: 'Old');
    final before = snapshotOf(bundle());
    engine.seedTrack(0, Float32List.fromList([2, 2, 2, 2, 2, 2, 2, 2]));
    return before;
  }

  test(
    'a write-back failing at any write leaves the previous save whole',
    () async {
      final before = await savedOldThenEdited();
      // Count the writes of a whole save, then fail at each one in turn.
      final writes = <String>[];
      SessionRepository.debugOnSaveWrite = writes.add;
      final probe = Directory('${root.path}/probe');
      await repo().save(
        probe.path,
        settings: const SessionSettings(),
        name: 'Probe',
      );
      probe.deleteSync(recursive: true);
      // A new bundle is written where it goes; a write-back takes its name in
      // two renames, each a step of its own.
      final steps = writes.length + 2;
      expect(steps, greaterThan(3));

      for (var failAt = 0; failAt < steps; failAt++) {
        var seen = 0;
        SessionRepository.debugOnSaveWrite = (_) {
          if (seen++ == failAt) throw const FileSystemException('disk full');
        };

        await expectLater(
          repo().save(bundle(), settings: const SessionSettings(), name: 'New'),
          throwsA(isA<FileSystemException>()),
          reason: 'fails at write $failAt',
        );

        expect(snapshotOf(bundle()), before, reason: 'write $failAt');
        expect(rootEntries(), ['s-a'], reason: 'nothing left beside it');
        final listed = (await repo().listSessions()).single;
        expect(listed.name, 'Old');
        final read = await repo().read(bundle());
        expect((await stemsOf(read.laneStems))[(0, 0)]!.single, hasLength(4));
      }
    },
  );

  test('a failed second rename puts the previous save back at once', () async {
    final before = await savedOldThenEdited();
    SessionRepository.debugOnSaveWrite = (path) {
      // Called with the stage just before it is renamed into place.
      if (path.endsWith('.next')) {
        expect(Directory(bundle()).existsSync(), isFalse);
        expect(Directory('${bundle()}.old').existsSync(), isTrue);
        throw const FileSystemException('rename refused');
      }
    };

    await expectLater(
      repo().save(bundle(), settings: const SessionSettings(), name: 'New'),
      throwsA(isA<FileSystemException>()),
    );

    // Back before any catalog read runs recovery.
    expect(rootEntries(), ['s-a']);
    expect(snapshotOf(bundle()), before);
  });

  test('catalog reads on every turn of a write-back never break it', () async {
    for (var round = 0; round < 20; round++) {
      engine.seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      await repo().save(bundle(), settings: const SessionSettings(), name: 'A');
      engine.seedTrack(0, Float32List.fromList([2, 2, 2, 2, 2, 2, 2, 2]));
      var done = false;
      final save = repo()
          .save(bundle(), settings: const SessionSettings(), name: 'B')
          .whenComplete(() => done = true);
      while (!done) {
        await repo().listSessions();
        await Future<void>.delayed(Duration.zero);
      }
      await expectLater(save, completes, reason: 'round $round');
      expect((await repo().read(bundle())).session.name, 'B');
    }
  });

  test('a write-back that lands replaces the bundle whole', () async {
    await savedOldThenEdited();
    File('${bundle()}/notes.txt').writeAsStringSync('kept');

    await repo().save(bundle(), settings: const SessionSettings(), name: 'New');

    expect(rootEntries(), ['s-a']);
    final read = await repo().read(bundle());
    expect(read.session.name, 'New');
    expect((await stemsOf(read.laneStems))[(0, 0)]!.single, hasLength(8));
    // A file a save does not write itself is carried through.
    expect(File('${bundle()}/notes.txt').readAsStringSync(), 'kept');
  });

  test(
    'the swap is made durable before the previous save is retired',
    () async {
      await savedOldThenEdited();
      final stage = stagePath();
      final seen = <String>[];
      final synced = <String>[];
      SessionRepository.debugOnDirectorySync = (path) =>
          seen.add('$path: ${rootEntries().join(', ')}');

      await SessionRepository(
        guards: GuardRegistry(),
        engine: engine,
        sessionsRoot: () async => root.path,
        syncDirectory: synced.add,
      ).save(bundle(), settings: const SessionSettings(), name: 'New');

      // The fsync of the root ran with the new bundle in place and the
      // previous one still beside it: retiring it comes after. The injected
      // sync is what makes that durable; the debug hook only observes it.
      expect(seen.last, '${root.path}: s-a, s-a.old');
      // Everything the new bundle holds is on the device before that.
      expect(synced, [stage, '$stage/audio', stage, root.path]);
      expect(rootEntries(), ['s-a']);
    },
  );

  test('a catalog read during a write-back leaves its stage alone', () async {
    await savedOldThenEdited();
    Future<List<SessionSummary>>? listing;
    SessionRepository.debugOnSaveWrite = (_) {
      listing ??= repo().listSessions();
    };

    await repo().save(bundle(), settings: const SessionSettings(), name: 'New');
    final listed = await listing;

    expect((await repo().read(bundle())).session.name, 'New');
    // The stage is never listed as a session of its own.
    expect(listed!.map((s) => s.id), ['s-a']);
  });

  group('unchanged recordings', () {
    test('are not written again', () async {
      engine.seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      await repo().save(bundle(), settings: const SessionSettings());
      final writes = <String>[];
      SessionRepository.debugOnSaveWrite = writes.add;

      await repo().save(bundle(), settings: const SessionSettings());

      expect(writes.where((path) => path.contains('/audio/')), isEmpty);
      expect(
        (await stemsOf(
          (await repo().read(bundle())).laneStems,
        ))[(0, 0)]!.single,
        [1, 1, 1, 1],
      );
    });

    test('a bundle that names them by place moves to audio/', () async {
      engine.seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      await repo().save(bundle(), settings: const SessionSettings());
      final file = File(layerPath(bundle())!);
      const old = 'track0_lane0_L0.wav';
      final manifest = File('${bundle()}/${Session.manifestName}');
      manifest.writeAsStringSync(
        manifest.readAsStringSync().replaceAll(
          file.path.substring(bundle().length + 1),
          old,
        ),
      );
      file.renameSync('${bundle()}/$old');
      file.parent.deleteSync();
      expect(
        (await stemsOf((await repo().read(bundle())).laneStems))[(0, 0)],
        hasLength(1),
      );
      final writes = <String>[];
      SessionRepository.debugOnSaveWrite = writes.add;

      await repo().save(bundle(), settings: const SessionSettings());

      // Linked from where it was, so nothing is written again.
      expect(writes.where((path) => path.contains('/audio/')), isEmpty);
      expect(File('${bundle()}/$old').existsSync(), isFalse);
      expect(audioFiles(bundle()), hasLength(1));
      expect(
        (await stemsOf((await repo().read(bundle())).laneStems))[(0, 0)],
        hasLength(1),
      );
    });

    test('are written again from the rig when their file is damaged', () async {
      engine.seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      await repo().save(bundle(), settings: const SessionSettings());
      final file = File(layerPath(bundle())!);
      final good = file.readAsBytesSync();
      for (final damage in [
        [...good]..[good.length - 1] ^= 1, // a sample
        [...good]..[22] = 2, // the header
        good.sublist(0, good.length - 4), // cut short
      ]) {
        file.writeAsBytesSync(damage);
        await repo().save(bundle(), settings: const SessionSettings());
        expect(File(layerPath(bundle())!).readAsBytesSync(), good);
      }
    });

    test('that are the same are stored once, mono apart from stereo', () async {
      engine
        ..seedTrack(0, Float32List(8))
        ..seedTrack(1, Float32List(8))
        ..seedTrack(2, Float32List(4))
        ..seedHeard(2, 0, [Float32List(8)]);
      await repo().save(bundle(), settings: const SessionSettings());

      expect(audioFiles(bundle()), hasLength(3));
      expect(layerPath(bundle()), layerPath(bundle(), track: 1));
      final read = await repo().read(bundle());
      expect((await stemsOf(read.heardStems))[(2, 0)]!.single, hasLength(8));
    });
  });

  test('a save that cannot fit writes no audio and keeps the previous one, '
      'counting only what is new', () async {
    final before = await savedOldThenEdited();
    engine.freeBytes = 60;
    final writes = <String>[];
    SessionRepository.debugOnSaveWrite = writes.add;

    await expectLater(
      repo().save(bundle(), settings: const SessionSettings()),
      throwsA(
        isA<FileSystemException>().having(
          (e) => e.osError?.errorCode,
          'errorCode',
          28,
        ),
      ),
    );
    expect(writes, isEmpty);
    expect(snapshotOf(bundle()), before);
    expect(rootEntries(), ['s-a']);

    // The mixdown alone is new: 44 + 16 bytes.
    engine.seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
    await repo().save(bundle(), settings: const SessionSettings());
  });

  test('a session being duplicated is neither saved nor deleted, and other '
      'catalog reads leave the copy alone', () async {
    await savedOldThenEdited();
    final guards = GuardRegistry();
    final shared = SessionRepository(
      guards: guards,
      engine: engine,
      sessionsRoot: () async => root.path,
      syncDirectory: (_) {},
    );

    final copy = shared.duplicateSession('s-a', 'Copy');
    while (guards.active.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    await expectLater(
      shared.deleteSession('s-a'),
      throwsA(isA<GuardRefused>()),
    );
    expect((await shared.listSessions()).map((s) => s.name), contains('Old'));
    final id = await copy;

    expect((await shared.read('${root.path}/$id')).session.name, 'Copy');
    expect(rootEntries(), hasLength(2));
    expect(guards.active, isEmpty);
  });

  test(
    'a delete whose rename cannot be made durable keeps the session',
    () async {
      final before = await savedOldThenEdited();
      final failing = SessionRepository(
        guards: GuardRegistry(),
        engine: engine,
        sessionsRoot: () async => root.path,
        syncDirectory: (_) => throw const FileSystemException('I/O error'),
      );

      await expectLater(
        failing.deleteSession('s-a'),
        throwsA(isA<FileSystemException>()),
      );

      expect((await repo().listSessions()).single.id, 's-a');
      expect(snapshotOf(bundle()), before);
    },
  );

  test('a read-only file does not stop a Duplicate, and the copy is durable '
      'before and after it takes its name', () async {
    await savedOldThenEdited();
    final locked = layerPath(bundle())!;
    Process.runSync('chmod', ['444', locked]);
    final synced = <String>[];

    final id = await SessionRepository(
      guards: GuardRegistry(),
      engine: engine,
      sessionsRoot: () async => root.path,
      syncDirectory: synced.add,
    ).duplicateSession('s-a', 'Copy');

    expect((await repo().read('${root.path}/$id')).session.name, 'Copy');
    expect(synced.sublist(synced.length - 2), [
      '${root.path}/$id.copying.saving',
      root.path,
    ]);
  });

  test('rename, move, duplicate and delete are refused during a shutdown, and '
      'change nothing', () async {
    final before = await savedOldThenEdited();
    await repo().createFolder('Gigs');
    final guards = GuardRegistry()
      ..enter(
        GuardKind.restart,
        const GuardScope.internal(),
        purpose: 'power off',
      );
    final held = SessionRepository(
      guards: guards,
      engine: engine,
      sessionsRoot: () async => root.path,
      syncDirectory: (_) {},
    );
    final refused = throwsA(isA<GuardRefused>());

    await expectLater(held.renameSession('s-a', 'Other'), refused);
    await expectLater(held.duplicateSession('s-a', 'Copy'), refused);
    await expectLater(held.deleteSession('s-a'), refused);
    await expectLater(held.moveSession('s-a', folder: 'Gigs'), refused);

    expect(rootEntries(), ['Gigs', 's-a']);
    expect(snapshotOf(bundle()), before);
  });

  group('after a power cut', () {
    void manifestAt(String path, String name) {
      Directory(path).createSync(recursive: true);
      File('$path/${Session.manifestName}').writeAsStringSync(
        '{"version": ${Session.formatVersion}, "name": "$name", '
        '"sampleRate": 48000, "channels": 1, "baseLengthFrames": 0, '
        '"tracks": []}',
      );
    }

    test('mid-swap in an earlier build, the previous save is put back and the '
        'new one kept as a session of its own', () async {
      manifestAt('${root.path}/s-a.old', 'Old');
      manifestAt('${root.path}/s-a.saving', 'New');

      final listed = await repo().listSessions();

      expect(listed.firstWhere((s) => s.id == 's-a').name, 'Old');
      expect(listed.firstWhere((s) => s.id != 's-a').name, 'New');
      expect(rootEntries(), hasLength(2));
    });

    /// Saves an edit over `Old` and returns the files its stage held, whole,
    /// just before it took the name. The bundle is `Old` again.
    Future<Map<String, List<int>>> stageOf() async {
      await savedOldThenEdited();
      late Map<String, List<int>> stage;
      SessionRepository.debugOnSaveWrite = (path) {
        if (path != bundle()) return;
        stage = snapshotOf(stagePath());
        throw const FileSystemException('power cut');
      };
      await expectLater(
        repo().save(bundle(), settings: const SessionSettings(), name: 'New'),
        throwsA(isA<FileSystemException>()),
      );
      SessionRepository.debugOnSaveWrite = null;
      return stage;
    }

    void lay(String path, Map<String, List<int>> files) {
      for (final MapEntry(key: name, value: bytes) in files.entries) {
        File('$path/$name')
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(bytes);
      }
    }

    test('a finished save is put in place, before the swap', () async {
      final stage = await stageOf();
      lay(stagePath(), stage);

      expect((await repo().listSessions()).single.name, 'New');
      expect(rootEntries(), ['s-a']);
      expect(
        (await stemsOf(
          (await repo().read(bundle())).laneStems,
        ))[(0, 0)]!.single,
        [...List.filled(8, 2)],
      );
    });

    test('a finished save is put in place, mid-swap', () async {
      final stage = await stageOf();
      lay(stagePath(), stage);
      Directory(bundle()).renameSync('${bundle()}.old');

      expect((await repo().listSessions()).single.name, 'New');
      expect(rootEntries(), ['s-a']);
    });

    test(
      'a finished save is kept beside one an earlier build made meanwhile',
      () async {
        final stage = await stageOf();
        final path = stagePath();
        lay(path, stage);
        // The earlier build's save: another manifest, its audio by place.
        manifestAt(bundle(), 'Later');

        final listed = await repo().listSessions();

        expect(listed.firstWhere((s) => s.id == 's-a').name, 'Later');
        final other = listed.firstWhere((s) => s.id != 's-a');
        expect(other.name, 'New');
        final read = await repo().read('${root.path}/${other.id}');
        expect((await stemsOf(read.laneStems))[(0, 0)]!.single, hasLength(8));
        expect(rootEntries(), hasLength(2));
      },
    );

    test('a stage an earlier build saved over is kept', () async {
      final stage = await stageOf();
      final path = stagePath();
      manifestAt(path, 'Edited there');
      File('$path/track0_lane0_L0.wav').writeAsBytesSync(
        stage.entries.firstWhere((e) => e.key.startsWith('audio/')).value,
      );

      final listed = await repo().listSessions();

      final other = listed.firstWhere((s) => s.id != 's-a');
      expect(other.name, 'Edited there');
      expect(
        File('${root.path}/${other.id}/track0_lane0_L0.wav').existsSync(),
        isTrue,
      );
    });

    test('what a rollback starts knows a new session cut short from a folder, '
        'and what it may delete', () async {
      final seen = <String>[];
      SessionRepository.debugOnSaveWrite = (_) {
        seen.addAll(rootEntries());
        // How the build from before SEG-58 tells the two apart.
        expect(File('${bundle()}/mixdown.wav').existsSync(), isTrue);
      };
      engine.seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      await repo().save(bundle(), settings: const SessionSettings());
      expect(seen.toSet(), {'s-a'}, reason: 'never named .saving');

      // It deletes every `.saving`: right for these two.
      final names = <String>{};
      SessionRepository.debugOnSaveWrite = names.add;
      SessionRepository.debugOnDuplicateWrite = (_) =>
          names.addAll(rootEntries());
      addTearDown(() => SessionRepository.debugOnDuplicateWrite = null);
      final id = await repo().duplicateSession('s-a', 'Copy');
      await repo().deleteSession(id);
      expect(names, contains('$id.copying.saving'));
      expect(names, contains('${root.path}/$id.deleting.saving'));
    });

    test('a save cut at any file keeps both the previous save and what it '
        'had recorded', () async {
      final stage = await stageOf();
      final before = snapshotOf(bundle());
      // In the order they are written: a cut leaves a prefix of them.
      final order = [
        ...stage.keys.where((name) => name.startsWith('audio/')),
        SessionRepository.mixdownName,
      ];
      for (var written = 1; written <= order.length; written++) {
        lay(stagePath(), {
          for (final name in order.take(written)) name: stage[name]!,
        });

        final listed = await repo().listSessions();

        expect(listed.single.name, 'Old', reason: '$written written');
        expect(snapshotOf(bundle()), before);
        final kept = rootEntries().where((name) => name != 's-a').single;
        expect(
          snapshotOf('${root.path}/$kept').keys,
          unorderedEquals(order.take(written)),
        );
        expect(await repo().listFolders(), isEmpty);
        Directory('${root.path}/$kept').deleteSync(recursive: true);
      }
    });

    test('a stage whose recordings are the files the session holds is '
        'removed', () async {
      await savedOldThenEdited();
      final file = layerPath(bundle())!;
      final staged = file.replaceFirst(bundle(), stagePath());
      File(staged).parent.createSync(recursive: true);
      expect(const NativeStorageIo().linkFile(file, staged), isTrue);

      expect((await repo().listSessions()).single.name, 'Old');
      expect(rootEntries(), ['s-a']);
    });

    test(
      'so is one whose recordings are equal copies, without links',
      () async {
        await savedOldThenEdited();
        final file = File(layerPath(bundle())!);
        lay(stagePath(), {
          file.path.substring(bundle().length + 1): file.readAsBytesSync(),
        });

        expect((await repo().listSessions()).single.name, 'Old');
        expect(rootEntries(), ['s-a']);
      },
    );

    test(
      'a save cut while its manifest is written lists nothing new',
      () async {
        final stage = await stageOf();
        lay(stagePath(), {
          for (final MapEntry(:key, :value) in stage.entries)
            if (key == Session.manifestName) '$key.tmp': [123] else key: value,
        });

        expect((await repo().listSessions()).single.name, 'Old');
        expect(rootEntries(), hasLength(2));
      },
    );

    test('a good copy of a recording damaged in the session is kept', () async {
      await savedOldThenEdited();
      final file = File(layerPath(bundle())!);
      final good = file.readAsBytesSync();
      final name = file.path.substring(bundle().length + 1);
      lay(stagePath(), {name: good});
      file.writeAsBytesSync(good.sublist(0, good.length - 4));

      await repo().listSessions();

      final kept = rootEntries().where((name) => name != 's-a').single;
      expect(File('${root.path}/$kept/$name').readAsBytesSync(), good);
    });

    test('a Duplicate cut short is removed and its source kept', () async {
      await savedOldThenEdited();
      final before = snapshotOf(bundle());
      lay(
        '${root.path}/s-b.copying.saving',
        {...before}..remove('session.json'),
      );

      expect((await repo().listSessions()).single.id, 's-a');
      expect(rootEntries(), ['s-a']);
      expect(snapshotOf(bundle()), before);
    });

    test('mid-swap, a stage this build cannot read never costs the previous '
        'save', () async {
      final stage = await stageOf();
      final before = snapshotOf(bundle());
      lay(stagePath(), {
        ...stage,
        Session.manifestName: '{"version": 9999}'.codeUnits,
      });
      Directory(bundle()).renameSync('${bundle()}.old');

      final listed = await repo().listSessions();

      expect(listed.firstWhere((s) => s.id == 's-a').name, 'Old');
      expect(snapshotOf(bundle()), before);
      // The other one is kept too, listed as unreadable.
      final other = listed.firstWhere((s) => s.id != 's-a');
      expect(other.unreadable || other.name != 'Old', isTrue);
      expect(audioFiles('${root.path}/${other.id}'), isNotEmpty);
    });

    test('a first save cut short is left where it was written', () async {
      final stage = await stageOf();
      Directory(bundle()).deleteSync(recursive: true);
      lay(bundle(), {...stage}..remove(Session.manifestName));
      final before = snapshotOf(bundle());

      expect(await repo().listSessions(), isEmpty);
      expect(await repo().listFolders(), isEmpty);
      expect(snapshotOf(bundle()), before);
    });

    test(
      'a first save an earlier build staged is kept under its own id',
      () async {
        final stage = await stageOf();
        Directory(bundle()).deleteSync(recursive: true);
        Directory(bundle()).createSync();
        lay('${bundle()}.saving', {...stage}..remove(Session.manifestName));

        expect(await repo().listSessions(), isEmpty);
        expect(rootEntries(), ['s-a']);
        expect(audioFiles(bundle()), hasLength(1));
      },
    );

    test('a delete cut short is finished', () async {
      await savedOldThenEdited();
      Directory(bundle()).renameSync('${bundle()}.deleting.saving');

      expect(await repo().listSessions(), isEmpty);
      expect(rootEntries(), isEmpty);
    });

    test('after the swap, the retired save is removed', () async {
      manifestAt('${root.path}/s-a', 'New');
      manifestAt('${root.path}/s-a.old', 'Old');

      expect((await repo().listSessions()).single.name, 'New');
      expect(rootEntries(), ['s-a']);
    });

    test('a stage with a manifest that replaces nothing is kept as a session '
        'of its own, in its folder', () async {
      manifestAt('${root.path}/Gigs/s-b', 'Gig');
      manifestAt('${root.path}/Gigs/s-b.saving', 'Half');

      final listed = await repo().listSessions();

      expect(listed.map((s) => s.name), unorderedEquals(['Gig', 'Half']));
      expect(listed.map((s) => s.folder).toSet(), {'Gigs'});
      expect(await repo().listFolders(), ['Gigs']);
      expect(Directory('${root.path}/Gigs/s-b.saving').existsSync(), isFalse);
    });
  });
}
