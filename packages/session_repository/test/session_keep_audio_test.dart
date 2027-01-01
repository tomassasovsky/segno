import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/testing.dart';

import 'helpers/bundle_files.dart';
import 'helpers/fake_session_engine.dart';

/// [SessionRepository.saveKeepingAudio] tells what the rig still has of the
/// bundle by the engine's image keys, never by the audio (SEG-138).
void main() {
  late Directory root;
  late FakeSessionEngine engine;

  setUp(() {
    root = Directory.systemTemp.createTempSync('segno_keep_audio');
    engine = FakeSessionEngine()
      ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
  });
  tearDown(() {
    SessionRepository.debugOnSaveWrite = null;
    SessionRepository.debugOnDirectorySync = null;
    root.deleteSync(recursive: true);
  });

  SessionRepository repository() => SessionRepository(
    guards: GuardRegistry(),
    engine: engine,
    sessionsRoot: () async => root.path,
    syncDirectory: (_) {},
  );

  String bundle(String id) => '${root.path}/$id';

  Future<Session> save(SessionRepository repository, String id) =>
      repository.save(bundle(id), settings: const SessionSettings());

  Future<Session?> saveKeeping(SessionRepository repository, String id) =>
      repository.saveKeepingAudio(
        bundle(id),
        settings: const SessionSettings(),
      );

  test('the rig last saved there is written in place', () async {
    final sessions = repository();
    await save(sessions, 's-a');

    expect(await saveKeeping(sessions, 's-a'), isNotNull);
    expect(await saveKeeping(sessions, 's-a'), isNotNull);
  });

  test('a take of the same length recorded over the saved one is not '
      'written', () async {
    final sessions = repository();
    await save(sessions, 's-a');
    engine.seedTrack(0, Float32List.fromList([2, 2, 2, 2]));

    expect(await saveKeeping(sessions, 's-a'), isNull);
    final kept = await sessions.read(bundle('s-a'));
    expect((await stemsOf(kept.laneStems))[(0, 0)]!.single, [1, 1, 1, 1]);
  });

  test('a session this run neither saved nor opened is not written', () async {
    await save(repository(), 's-a');
    final sessions = repository();
    expect(await saveKeeping(sessions, 's-a'), isNull);

    sessions.noteOpened('s-a');
    expect(await saveKeeping(sessions, 's-a'), isNotNull);
  });

  test('a session stays known through a save to another one, as a Save as '
      'that then fails leaves it open', () async {
    final sessions = repository();
    await save(sessions, 's-a');
    await save(sessions, 's-b');
    expect(await saveKeeping(sessions, 's-a'), isNotNull);

    engine.seedTrack(0, Float32List.fromList([2, 2, 2, 2]));
    await save(sessions, 's-b');
    expect(await saveKeeping(sessions, 's-a'), isNull);
    expect(await saveKeeping(sessions, 's-b'), isNotNull);
  });

  test('a save that fails leaves what is known of the bundle', () async {
    final sessions = repository();
    await save(sessions, 's-a');
    engine.seedTrack(0, Float32List.fromList([2, 2, 2, 2]));
    SessionRepository.debugOnSaveWrite = (_) =>
        throw const FileSystemException('disk full');
    await expectLater(
      save(sessions, 's-a'),
      throwsA(isA<FileSystemException>()),
    );
    SessionRepository.debugOnSaveWrite = null;

    expect(await saveKeeping(sessions, 's-a'), isNull);
  });

  test('a session holding no audio has none to lose', () async {
    engine = FakeSessionEngine();
    await save(repository(), 's-a');
    engine.seedTrack(0, Float32List.fromList([1, 1, 1, 1]));

    expect(await saveKeeping(repository(), 's-a'), isNotNull);
  });

  group('over a bundle that is replaced whole (SEG-58)', () {
    Map<String, List<int>> filesOf(String path) => {
      for (final file in Directory(
        path,
      ).listSync(recursive: true).whereType<File>())
        file.path.substring(path.length + 1): file.readAsBytesSync(),
    };

    List<String> entries() => [
      for (final entity in root.listSync())
        entity.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
    ]..sort();

    test('one that is refused writes nothing, there or beside it', () async {
      final sessions = repository();
      await save(sessions, 's-a');
      final before = filesOf(bundle('s-a'));
      engine.seedTrack(0, Float32List.fromList([2, 2, 2, 2]));
      final writes = <String>[];
      SessionRepository.debugOnSaveWrite = writes.add;

      expect(await saveKeeping(sessions, 's-a'), isNull);

      expect(writes, isEmpty);
      expect(filesOf(bundle('s-a')), before);
      expect(entries(), ['s-a']);
    });

    test('one with an overdub on top writes only that, and keeps the take '
        'under it', () async {
      final take = Float32List.fromList([1, 1, 1, 1]);
      engine.seedLayers(0, [take]);
      final sessions = repository();
      await save(sessions, 's-a');
      engine.seedLayers(0, [
        take,
        Float32List.fromList([2, 2, 2, 2]),
      ], undoDepth: 1);
      final writes = <String>[];
      SessionRepository.debugOnSaveWrite = writes.add;

      expect(await saveKeeping(sessions, 's-a'), isNotNull);

      expect(writes.where((path) => path.contains('/audio/')), hasLength(1));
      expect(
        (await stemsOf((await sessions.read(bundle('s-a'))).laneStems))[(0, 0)],
        [
          [1, 1, 1, 1],
          [2, 2, 2, 2],
        ],
      );
    });

    test('one that fails at any write leaves the session whole, and the next '
        'one still writes it in place', () async {
      final take = Float32List.fromList([1, 1, 1, 1]);
      engine.seedLayers(0, [take]);
      final sessions = repository();
      await save(sessions, 's-a');
      final before = filesOf(bundle('s-a'));
      engine.seedLayers(0, [
        take,
        Float32List.fromList([2, 2, 2, 2]),
      ], undoDepth: 1);
      var failAt = 0;
      while (true) {
        var seen = 0;
        SessionRepository.debugOnSaveWrite = (_) {
          if (seen++ == failAt) throw const FileSystemException('disk full');
        };
        try {
          expect(await saveKeeping(sessions, 's-a'), isNotNull);
          break;
        } on FileSystemException {
          expect(filesOf(bundle('s-a')), before, reason: 'write $failAt');
          expect(entries(), ['s-a'], reason: 'write $failAt');
        }
        failAt++;
      }

      expect(failAt, greaterThan(3));
      expect(
        (await stemsOf((await sessions.read(bundle('s-a'))).laneStems))[(0, 0)],
        hasLength(2),
      );
    });

    test('one that fails once its bundle is in place knows what is there: '
        'the next one writes in place, or keeps it', () async {
      final take = Float32List.fromList([1, 1, 1, 1]);
      final overdub = Float32List.fromList([2, 2, 2, 2]);
      engine.seedLayers(0, [take]);
      final sessions = repository();
      await save(sessions, 's-a');
      engine.seedLayers(0, [take, overdub], undoDepth: 1);
      SessionRepository.debugOnDirectorySync = (path) {
        if (path == root.path) throw const FileSystemException('sync failed');
      };
      await expectLater(
        saveKeeping(sessions, 's-a'),
        throwsA(isA<FileSystemException>()),
      );
      SessionRepository.debugOnDirectorySync = null;
      final placed = await sessions.read(bundle('s-a'));
      expect((await stemsOf(placed.laneStems))[(0, 0)], hasLength(2));

      expect(await saveKeeping(sessions, 's-a'), isNotNull);

      // Another overdub in its place: the one that was written is kept.
      engine.seedLayers(0, [
        take,
        Float32List.fromList([3, 3, 3, 3]),
      ], undoDepth: 1);
      SessionRepository.debugOnDirectorySync = (path) {
        if (path == root.path) throw const FileSystemException('sync failed');
      };
      await expectLater(
        save(sessions, 's-a'),
        throwsA(isA<FileSystemException>()),
      );
      SessionRepository.debugOnDirectorySync = null;
      engine.seedLayers(0, [take, overdub], undoDepth: 1);

      expect(await saveKeeping(sessions, 's-a'), isNull);
      expect(
        (await stemsOf(
          (await sessions.read(bundle('s-a'))).laneStems,
        ))[(0, 0)]!.last,
        [3, 3, 3, 3],
      );
    });

    test('a session a power cut left mid-swap is put back, and not written '
        'over', () async {
      await save(repository(), 's-a');
      final before = filesOf(bundle('s-a'));
      Directory(bundle('s-a')).renameSync('${bundle('s-a')}.old');
      engine.seedTrack(0, Float32List.fromList([2, 2, 2, 2]));
      final sessions = repository();

      final saved = await sessions.saveKeepingAudio(
        await sessions.bundlePathOf('s-a'),
        settings: const SessionSettings(),
      );

      expect(saved, isNull);
      expect(filesOf(bundle('s-a')), before);
      expect(entries(), ['s-a']);
    });

    test('one whose recording is damaged on disk writes it again from the '
        'rig', () async {
      final sessions = repository();
      await save(sessions, 's-a');
      final file = File(layerPath(bundle('s-a'))!);
      final good = file.readAsBytesSync();
      file.writeAsBytesSync([...good]..[good.length - 1] ^= 1);

      expect(await saveKeeping(sessions, 's-a'), isNotNull);

      expect(File(layerPath(bundle('s-a'))!).readAsBytesSync(), good);
    });
  });
}
