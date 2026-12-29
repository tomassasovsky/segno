import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:storage_repository/storage_repository.dart';

import 'helpers/harness.dart';

/// `exportToDrive` on the real [StorageRepository], not the FakeDrive the
/// rest of its tests use: the export lease that fails with `volumeLost` the
/// moment the drive goes while the export keeps running, and each copy's own
/// `copy` lease and `.part` file.
void main() {
  late Harness h;
  late StorageRepository repo;

  const folder = 'Segno/Performances';

  setUp(() => h = Harness());
  tearDown(() async {
    await repo.dispose();
    h.dispose();
  });

  String mount() => h.mountPoint(1);

  /// The hidden staging and aside entries an export keeps in [folder].
  List<String> hidden() {
    final directory = Directory('${mount()}/$folder');
    if (!directory.existsSync()) return const [];
    return [
      for (final entity in directory.listSync())
        if (entity.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .last
            .startsWith(StorageRepository.exportStagingPrefix))
          entity.path,
    ];
  }

  Future<String> export(DriveExportPlan plan) => repo.exportToDrive(
    plan,
    generation: 1,
    policy: ConflictPolicy.ask,
    purpose: WritePurpose.export,
  );

  test("puts a loose set in place through the repository's copies, under "
      'an export lease and a copy lease per file, and leaves nothing '
      'hidden', () async {
    final first = h.source('master-001.wav', 3000);
    final second = h.source('master-002.wav', 5000);
    final leases = <String>[];
    repo = h.build(
      initial: [h.record(1)],
      copyBytes: (from, part, shouldAbort) async {
        leases.add(repo.leases.map((l) => l.purpose.name).join(' '));
        expect(part.path, contains('.part'));
        await part.writeAsBytes(await from.readAsBytes(), flush: true);
      },
    );
    await pumpEventQueue();

    final at = await export(
      DriveExportPlan(
        name: 'Evening loop',
        folder: folder,
        files: [
          DriveExportFile(first.path, '{name} · Part 001.wav'),
          DriveExportFile(second.path, '{name} · Part 002.wav'),
        ],
      ),
    );

    expect(at, '$folder/Evening loop · Part 001.wav');
    expect(h.filesUnder(mount()), [
      '$folder/Evening loop · Part 001.wav',
      '$folder/Evening loop · Part 002.wav',
    ]);
    expect(
      File('${mount()}/$folder/Evening loop · Part 002.wav').lengthSync(),
      5000,
    );
    expect(leases, ['export copy', 'export copy']);
    expect(repo.leases, isEmpty);
    expect(hidden(), isEmpty);
    expect(h.volumeSyncs, isNotEmpty);
  });

  test('reports a titled export on exports as it goes and once when it '
      'ends (SEG-230)', () async {
    final first = h.source('a.wav', 3000);
    final second = h.source('b.wav', 1000);
    repo = h.build(initial: [h.record(1)]);
    await pumpEventQueue();
    final seen = <DriveExportProgress>[];
    final subscription = repo.exports.listen(seen.add);
    addTearDown(subscription.cancel);
    final told = <double>[];

    await repo.exportToDrive(
      DriveExportPlan(
        name: 'session-1',
        title: 'Evening loop',
        folder: folder,
        package: true,
        files: [
          DriveExportFile(first.path, 'a.wav'),
          DriveExportFile(second.path, 'b.wav'),
        ],
      ),
      generation: 1,
      policy: ConflictPolicy.ask,
      purpose: WritePurpose.backup,
      onProgress: told.add,
    );

    // The caller is told each step too.
    expect(told, [0.75, 1]);
    expect(seen.map((p) => p.title).toSet(), {'Evening loop'});
    expect(seen.map((p) => p.purpose).toSet(), {WritePurpose.backup});
    expect(seen.map((p) => p.fraction), [0, 0.75, 1, 1]);
    expect(seen.map((p) => p.ended), [false, false, false, true]);
  });

  test('an export with no title is not reported', () async {
    final first = h.source('a.wav', 3000);
    repo = h.build(initial: [h.record(1)]);
    await pumpEventQueue();
    final seen = <DriveExportProgress>[];
    final subscription = repo.exports.listen(seen.add);
    addTearDown(subscription.cancel);

    await export(
      DriveExportPlan(
        name: 'Evening loop',
        folder: folder,
        files: [DriveExportFile(first.path, '{name}.wav')],
      ),
    );

    expect(seen, isEmpty);
  });

  test('puts a package in place as one directory, with its empty '
      'folders', () async {
    final master = h.source('master-001.wav', 3000);
    final project = h.source('project.als', 200);
    repo = h.build(initial: [h.record(1)]);
    await pumpEventQueue();

    final at = await export(
      DriveExportPlan(
        name: 'Evening loop',
        folder: folder,
        package: true,
        files: [
          DriveExportFile(master.path, 'master-001.wav'),
          DriveExportFile(project.path, 'project.als'),
        ],
        folders: const ['Ableton Project Info'],
      ),
    );

    expect(at, '$folder/Evening loop');
    expect(h.filesUnder(mount()), [
      '$folder/Evening loop/master-001.wav',
      '$folder/Evening loop/project.als',
    ]);
    expect(
      Directory('${mount()}/$folder/Evening loop/Ableton Project Info')
          .existsSync(),
      isTrue,
    );
    expect(hidden(), isEmpty);
  });

  test('a drive pulled mid-export fails it volumeLost, and the export left '
      'running recreates no staging or aside', () async {
    final first = h.source('master-001.wav', 3000);
    final second = h.source('master-002.wav', 3000);
    final third = h.source('master-003.wav', 3000);
    var copies = 0;
    final aborted = Completer<void>();
    repo = h.build(
      initial: [h.record(1)],
      copyBytes: (from, part, shouldAbort) async {
        copies++;
        final bytes = await from.readAsBytes();
        await part.writeAsBytes(bytes.sublist(0, 100), flush: true);
        if (copies == 2) {
          h.client.detach(1);
          await pumpEventQueue();
        }
        if (shouldAbort()) {
          if (copies == 2) aborted.complete();
          throw const FileSystemException('aborted');
        }
        await part.writeAsBytes(bytes, flush: true);
      },
    );
    await pumpEventQueue();

    await expectLater(
      export(
        DriveExportPlan(
          name: 'Evening loop',
          folder: folder,
          files: [
            DriveExportFile(first.path, '{name} · Part 001.wav'),
            DriveExportFile(second.path, '{name} · Part 002.wav'),
            DriveExportFile(third.path, '{name} · Part 003.wav'),
          ],
        ),
      ),
      throwsA(const StorageFailure.volumeLost(1)),
    );
    // The body the lease left running reaches its own failure once the
    // second copy has aborted.
    await aborted.future;
    await pumpEventQueue();

    expect(copies, 2, reason: 'no copy starts on a drive that is gone');
    expect(hidden(), isEmpty);
    expect(h.filesUnder(mount()), isEmpty);
    expect(repo.leases, isEmpty);
  });
}
