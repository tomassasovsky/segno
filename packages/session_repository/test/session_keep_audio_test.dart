import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:session_repository/session_repository.dart';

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
    expect(kept.laneStems[(0, 0)]!.single, [1, 1, 1, 1]);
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
}
