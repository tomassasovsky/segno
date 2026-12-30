import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';

import 'helpers/fake_performance_engine.dart';
import 'helpers/fake_storage_io.dart';

/// The `Saved audio` folder of the exports root (#1202).
void main() {
  late Directory tempDir;
  late String root;
  late String folder;
  late FakePerformanceEngine engine;
  late GuardRegistry guards;
  late PerformanceRepository repo;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('segno_saved_audio');
    root = '${tempDir.path}/exports';
    folder = '$root/Saved audio';
    engine = FakePerformanceEngine();
    guards = GuardRegistry();
    repo = PerformanceRepository(
      bootId: () => '',
      storageIo: fakeStorageIo,
      guards: guards,
      engine: engine,
      exportsRoot: () async => root,
      reserveBytes: 1000,
    );
  });

  tearDown(() {
    repo.dispose();
    tempDir.deleteSync(recursive: true);
  });

  /// A stereo float WAV as the engine writes it.
  File wav(String name, {int frames = 48000, DateTime? at}) {
    final head = ByteData(44);
    void tag(int at, String text) {
      for (var i = 0; i < 4; i++) {
        head.setUint8(at + i, text.codeUnitAt(i));
      }
    }

    tag(0, 'RIFF');
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    head
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 3, Endian.little)
      ..setUint16(22, 2, Endian.little)
      ..setUint32(24, 48000, Endian.little)
      ..setUint16(32, 8, Endian.little)
      ..setUint16(34, 32, Endian.little);
    tag(36, 'data');
    head.setUint32(40, frames * 8, Endian.little);
    final file = File('$folder/$name')
      ..createSync(recursive: true)
      ..writeAsBytesSync(head.buffer.asUint8List());
    if (at != null) file.setLastModifiedSync(at);
    return file;
  }

  test('lists finished files newest first, and nothing else', () async {
    expect(await repo.listSavedAudio(), isEmpty);
    wav('Older.wav', at: DateTime(2026, 12));
    wav('Newer.wav', frames: 96000, at: DateTime(2026, 12, 2));
    wav('Cut.wav.part');
    wav('.hidden.wav');
    File('$folder/Broken.wav').writeAsStringSync('RIFF');

    final files = await repo.listSavedAudio();

    expect(files.map((f) => f.name), ['Newer', 'Older']);
    expect(files.first.duration, const Duration(seconds: 2));
    expect(files.first.savedAt, DateTime(2026, 12, 2));
    expect(await repo.listCaptures(), isEmpty);
    expect(await repo.findUnfinalized(), isEmpty);
  });

  test('leaves out a file it may not read, and lists the rest', () async {
    wav('Evening.wav');
    final locked = wav('Locked.wav');
    Process.runSync('chmod', ['000', locked.path]);

    final files = await repo.listSavedAudio();

    expect(files.map((f) => f.name), ['Evening']);
  });

  test('throws when the folder does not read', () async {
    wav('Evening.wav');
    Process.runSync('chmod', ['000', folder]);
    addTearDown(() => Process.runSync('chmod', ['755', folder]));

    await expectLater(
      repo.listSavedAudio(),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('two readings of one file are equal until the file changes', () async {
    final at = DateTime(2026, 12);
    wav('Evening.wav', at: at);
    final first = (await repo.listSavedAudio()).single;
    final again = (await repo.listSavedAudio()).single;
    expect(again, first);
    expect({first, again}, hasLength(1));
    expect('$first', contains('$folder/Evening.wav'));

    wav('Evening.wav', frames: 96000, at: at);
    expect((await repo.listSavedAudio()).single, isNot(first));
    wav('Evening.wav', at: DateTime(2026, 12, 2));
    expect((await repo.listSavedAudio()).single, isNot(first));
  });

  test('prepares a free name, refuses a taken one in any case and clears '
      'what a power cut left', () async {
    expect(
      await repo.prepareSavedAudio('Evening', frames: 10),
      '$folder/Evening.wav',
    );
    final kept = wav('Evening.wav');
    final cut = wav('Cut.wav.part');

    await expectLater(
      repo.prepareSavedAudio('EVENING', frames: 10),
      throwsA(
        isA<SavedAudioNameTaken>()
            .having((e) => e.name, 'name', 'EVENING')
            .having((e) => '$e', 'message', contains('"EVENING"')),
      ),
    );
    await repo.prepareSavedAudio('Evening 2', frames: 10);

    expect(kept.existsSync(), isTrue);
    expect(cut.existsSync(), isFalse);
  });

  test('refuses a file that would use the space kept for recordings', () async {
    engine.freeBytes = 44 + 10 * 8 + 1000;
    await repo.prepareSavedAudio('Fits', frames: 10);
    engine.freeBytes = 44 + 10 * 8 + 999;
    await expectLater(
      repo.prepareSavedAudio('Fits', frames: 10),
      throwsA(
        isA<SavedAudioNoSpace>().having(
          (e) => '$e',
          'message',
          contains('not enough space'),
        ),
      ),
    );
  });

  test('deletes a file, but not one a copy reads nor one elsewhere', () async {
    final file = wav('Evening.wav');
    final copy = guards.enter(
      GuardKind.transfer,
      GuardScope.internal(item: file.path),
      purpose: 'copying',
    );
    await expectLater(
      repo.deleteSavedAudio(file.path),
      throwsA(isA<GuardRefused>()),
    );
    expect(file.existsSync(), isTrue);
    copy.release();

    await repo.deleteSavedAudio(file.path);
    expect(file.existsSync(), isFalse);
    // A save cancelled before it wrote anything.
    await repo.deleteSavedAudio(file.path);

    final other = File('$root/other.wav')..writeAsStringSync('');
    await expectLater(repo.deleteSavedAudio(other.path), throwsArgumentError);
    expect(other.existsSync(), isTrue);
  });

  test('reads peaks and plays through the engine, not for a missing '
      'file', () async {
    final file = wav('Evening.wav');
    await repo.readSavedAudioPeaks(file.path, buckets: 8);
    expect(engine.peaksRequests, [(file.path, 8)]);
    expect((await repo.auditionSavedAudio(file.path)).result, EngineResult.ok);
    expect(engine.auditionPaths, [file.path]);

    expect(await repo.readSavedAudioPeaks('$folder/none.wav'), isNull);
    expect(
      (await repo.auditionSavedAudio('$folder/none.wav')).result,
      EngineResult.invalid,
    );
  });
}
