import 'dart:async';
import 'dart:io';

import 'package:backing_repository/backing_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/library/cubit/library_backing_cubit.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/backing_fixture.dart';
import '../../helpers/fake_storage_io.dart';

class _MockPerformance extends Mock implements PerformanceRepository;

class _MockSessions extends Mock implements SessionRepository;

void main() {
  late BackingFixture f;
  late _MockPerformance performance;
  late _MockSessions sessions;
  late GuardRegistry guards;
  late FakeDrive drive;
  late LibraryBackingCubit cubit;

  setUp(() async {
    f = BackingFixture();
    await f.start();
    performance = _MockPerformance();
    sessions = _MockSessions();
    guards = GuardRegistry();
    drive = FakeDrive('${f.temp.path}/usb', storageIo: FakeStorageIo());
    cubit = LibraryBackingCubit(
      player: f.player,
      performance: performance,
      sessions: sessions,
      storage: drive,
      files: f.store,
      guards: guards,
    );
  });
  tearDown(() async {
    await cubit.close();
    await drive.close();
    await f.dispose();
  });

  LibraryRecording take(
    String name, {
    int seconds = 1,
    int parts = 1,
    bool written = true,
  }) {
    final dir = '${f.temp.path}/takes/$name';
    for (var i = 1; written && i <= parts; i++) {
      File('$dir/master-00$i.wav')
        ..createSync(recursive: true)
        ..writeAsStringSync('frames=300;$name$i');
    }
    final recording = LibraryRecording(
      CaptureSummary(
        path: dir,
        name: name,
        durationFrames: 48000 * seconds,
        sampleRate: 48000,
        parts: [
          for (var i = 1; i <= parts; i++)
            CapturePart(
              stream: 0,
              index: i,
              file: 'master-00$i.wav',
              frames: 300,
              bytes: 2,
            ),
        ],
      ),
    );
    when(() => performance.listeningParts(recording.capture))
        .thenReturn(recording.capture.masterParts);
    return recording;
  }

  test('a recording is copied, prepared and loaded, stopped', () async {
    final item = take('Evening loop');

    final using = cubit.use(item);
    expect(cubit.state, LibraryBackingRunning(item.key, name: 'Evening loop'));
    await using;

    expect(cubit.state, LibraryBackingDone(item.key, loaded: true));
    final backing = f.player.state;
    expect(backing.prepared.single.name, 'Evening loop.wav');
    expect(backing.loaded, backing.prepared.single);
    expect(backing.player.playing, isFalse);
    expect(guards.active, isEmpty);
  });

  test('a recording with a listening copy plays that', () async {
    final item = take('Evening loop');
    const file = 'listening/master-001.wav';
    File('${item.capture.path}/$file')
      ..createSync(recursive: true)
      ..writeAsStringSync('frames=300;louder');
    when(() => performance.listeningParts(item.capture)).thenReturn(const [
      CapturePart(stream: 0, index: 1, file: file, frames: 300, bytes: 2),
    ]);

    await cubit.use(item);

    expect(cubit.state, LibraryBackingDone(item.key, loaded: true));
    final copy = await f.player.importFile(
      '${item.capture.path}/$file',
      name: 'copy.wav',
    );
    expect(f.player.state.loaded!.digest, copy.digest);
  });

  test("a session export is read from the session's bundle", () async {
    final bundle = Directory('${f.temp.path}/s-gig')..createSync();
    File('${bundle.path}/mixdown.wav').writeAsStringSync('frames=300;gig');
    when(() => sessions.bundlePathOf('s-gig'))
        .thenAnswer((_) async => bundle.path);

    await cubit.use(
      const LibraryMixdown(
        SessionSummary(id: 's-gig', name: 'A/B'),
        SessionMixdown(frames: 300, sampleRate: 48000, bytes: 4),
      ),
    );

    expect(f.player.state.loaded?.name, 'A-B.wav');
  });

  test('saved audio is copied and loaded, is held meanwhile, and stays in '
      'Backing once it is deleted', () async {
    final file = File('${f.temp.path}/Saved audio/Evening loop.wav')
      ..createSync(recursive: true)
      ..writeAsStringSync('frames=300;saved');
    final item = LibrarySavedAudio(
      SavedAudio(
        path: file.path,
        name: 'Evening loop',
        frames: 300,
        sampleRate: 48000,
        savedAt: DateTime(2026, 12, 21),
      ),
    );
    final scope = GuardScope.internal(item: file.path);
    final gate = Completer<void>();
    f.decoder.beforeDecode = () => gate.future;

    final using = cubit.use(item);
    await pumpQueue();
    expect(guards.blockers(GuardKind.sessionWrite, scope), isNotEmpty);
    gate.complete();
    await using;
    expect(cubit.state, LibraryBackingDone(item.key, loaded: true));
    expect(guards.active, isEmpty);

    // The copy is Backing's own, as a recording's is.
    file.deleteSync();
    expect(f.player.state.loaded?.name, 'Evening loop.wav');
    await f.player.play();
    expect(f.player.state.player.playing, isTrue);
  });

  test('a playing file is stopped only when the performer said so', () async {
    await cubit.use(take('First'));
    await f.player.play();
    final first = cubit.playing!;
    expect(first.name, 'First.wav');
    final second = take('Second');

    await cubit.use(second);
    expect(cubit.state, LibraryBackingDone(second.key, loaded: false));
    expect(f.player.state.loaded?.name, 'First.wav');
    expect(f.player.state.player.playing, isTrue);
    expect(f.player.state.prepared, hasLength(2));

    // First stays selected, so Play / Pause is still about it.
    expect(f.player.state.selected, first.digest);

    // The answer was about another file.
    await cubit.use(second, replacing: 'another');
    expect(f.player.state.loaded?.name, 'First.wav');

    await cubit.use(second, replacing: first.digest);
    expect(cubit.state, LibraryBackingDone(second.key, loaded: true));
    expect(f.player.state.loaded?.name, 'Second.wav');
  });

  test('a file over the cap or in parts is refused before it is '
      'copied', () async {
    final long = take('Long', seconds: 15 * 60 + 1);
    await cubit.use(long);
    expect(
      cubit.state,
      LibraryBackingFailed(long.key, BackingFailureReason.tooLong),
    );
    final parts = take('Parts', parts: 2);
    await cubit.use(parts);
    expect(
      cubit.state,
      LibraryBackingFailed(parts.key, BackingFailureReason.unsupported),
    );
    expect(await f.store.list(), isEmpty);
  });

  test('a file that is gone is reported and prepares nothing', () async {
    final item = take('Gone', written: false);

    await cubit.use(item);

    expect(
      cubit.state,
      LibraryBackingFailed(item.key, BackingFailureReason.missing),
    );
    expect(f.player.state.prepared, isEmpty);
    expect(guards.active, isEmpty);
  });

  test('without an audio interface it is added but not loaded', () async {
    f.decoder.beforeDecode = () =>
        throw const le.EngineException(le.EngineResult.notRunning, 'decode');
    final item = take('Evening loop');

    await cubit.use(item);

    expect(
      cubit.state,
      LibraryBackingFailed(
        item.key,
        BackingFailureReason.notRunning,
        added: true,
      ),
    );
    expect(f.player.state.prepared, hasLength(1));
  });

  test('it holds the take and waits for whatever holds it', () async {
    final item = take('Evening loop');
    final scope = GuardScope.internal(item: item.capture.path);
    final gate = Completer<void>();
    f.decoder.beforeDecode = () => gate.future;
    final using = cubit.use(item);
    await pumpQueue();
    expect(guards.blockers(GuardKind.sessionWrite, scope), isNotEmpty);
    expect(guards.blockers(GuardKind.sessionApply, scope), isNotEmpty);
    gate.complete();
    await using;

    guards.enter(GuardKind.transfer, scope, purpose: 'Exporting');
    await cubit.use(item);
    expect(
      cubit.state,
      LibraryBackingFailed(item.key, BackingFailureReason.busy),
    );
  });

  test('one file is added at a time', () async {
    final first = take('First');
    final using = cubit.use(first);
    await cubit.use(take('Second'));
    expect(cubit.state, LibraryBackingRunning(first.key, name: 'First'));
    await using;
    expect(f.player.state.prepared.map((i) => i.name), ['First.wav']);
  });

  test('it finishes after the cubit has closed', () async {
    final using = cubit.use(take('Evening loop'));
    await cubit.close();
    await using;
    expect(f.player.state.loaded?.name, 'Evening loop.wav');
  });

  test('dismiss drops how the last one ended', () async {
    final item = take('Evening loop');
    await cubit.use(item);
    cubit.dismiss('another');
    expect(cubit.state, LibraryBackingDone(item.key, loaded: true));
    cubit.dismiss(item.key);
    expect(cubit.state, const LibraryBackingIdle());
  });

  test('Play on it while it loads is not a failure', () async {
    final item = take('Evening loop');
    final gate = Completer<void>();
    final decoding = Completer<void>();
    f.decoder.beforeDecode = () {
      if (!decoding.isCompleted) decoding.complete();
      return gate.future;
    };
    final using = cubit.use(item);
    await decoding.future;
    final playing = f.player.play();
    gate.complete();
    await Future.wait([using, playing]);

    expect(cubit.state, LibraryBackingDone(item.key, loaded: true));
    expect(f.player.state.player.playing, isTrue);
  });

  test('a file that begins to play during the load goes on', () async {
    await cubit.use(take('First'));
    final gate = Completer<void>();
    final decoding = Completer<void>();
    f.decoder.beforeDecode = () {
      if (!decoding.isCompleted) decoding.complete();
      return gate.future;
    };
    final second = take('Second');
    final using = cubit.use(second);
    await decoding.future;
    await f.repository.play();
    gate.complete();
    await using;

    expect(cubit.state, LibraryBackingDone(second.key, loaded: false));
    expect(f.player.state.loaded?.name, 'First.wav');
    expect(f.player.state.player.playing, isTrue);
    expect(f.player.state.prepared, hasLength(2));
  });

  test('it is refused while a session opens', () async {
    guards.enter(
      GuardKind.sessionApply,
      const GuardScope.internal(),
      purpose: 'opening',
    );
    final item = take('Evening loop');

    await cubit.use(item);

    expect(
      cubit.state,
      LibraryBackingFailed(item.key, BackingFailureReason.busy),
    );
    expect(f.player.state.prepared, isEmpty);
  });

  group('use of a file on a drive', () {
    LibraryDriveAudio song() {
      final path = '${drive.mount}/Song.mp3';
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync('frames=300;song');
      return LibraryDriveAudio(
        path: path,
        generation: drive.generation,
        drive: drive.label,
        frames: 300,
        sampleRate: 48000,
      );
    }

    test('keeps it as a file from a drive, by its own name, and loads '
        'it', () async {
      final item = song();

      await cubit.use(item);

      expect(cubit.state, equals(LibraryBackingDone(item.key, loaded: true)));
      final kept = (await f.store.list()).single;
      expect(kept.name, equals('Song.mp3'));
      expect(kept.importedAt, isNotNull);
      expect(drive.leasePurposes, equals([WritePurpose.audioImport]));
    });

    test('loads one that was copied before as it is', () async {
      await cubit.use(song());
      final kept = (await f.store.list()).single;
      cubit.dismiss(song().key);

      final item = LibraryImported(kept);
      await cubit.use(item);

      expect(cubit.state, equals(LibraryBackingDone(item.key, loaded: true)));
      expect(f.player.state.loaded?.digest, equals(kept.digest));
      expect(await f.store.list(), equals([kept]));
    });

    test('says that it was not copied when the drive is pulled', () async {
      final item = song();
      drive.present = false;

      await cubit.use(item);

      expect(
        cubit.state,
        equals(
          LibraryBackingFailed(
            item.key,
            BackingFailureReason.storage,
            lostDrive: drive.label,
          ),
        ),
      );
      expect(await f.store.list(), isEmpty);

      // Another file's foot said it.
      cubit.dismiss('/takes/a');
      expect(cubit.state, equals(const LibraryBackingIdle()));
    });
  });
}
