import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

import 'helpers/harness.dart';

class _Folder extends Fake implements Directory {
  new(this._entries);

  final List<FileSystemEntity> _entries;

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => Stream.fromIterable(_entries);
}

void main() {
  group(StorageRepository, () {
    group('listAudioFiles', () {
      late Harness h;
      late StorageRepository repo;

      setUp(() => h = Harness());

      tearDown(() async {
        await repo.dispose();
        h.dispose();
      });

      Future<void> plugIn({
        RemovableVolumeRecordStatus status = .mounted,
        Duration grace = const Duration(seconds: 2),
      }) async {
        repo = h.build(
          initial: [h.record(1, status: status)],
          volumeLossGrace: grace,
        );
        await pumpEventQueue();
      }

      String file(String path) =>
          (File('${h.mountPoint(1)}/$path')..createSync(recursive: true)).path;

      Future<List<String>> list() =>
          repo.listAudioFiles(1, extensions: const {'.wav', '.mp3'});

      test('finds the audio in every folder, by file name', () async {
        await plugIn();
        final groove = file('Loops/2026/groove.mp3');
        final beat = file('Beat.WAV');
        final also = file('Loops/beat.wav');
        file('notes.txt');
        file('wav');

        expect(await list(), equals([beat, also, groove]));
      });

      test('leaves out hidden, deleted and linked files', () async {
        await plugIn();
        final kept = file('kept.wav');
        file('._kept.wav');
        file('.Trashes/501/gone.wav');
        file(r'$RECYCLE.BIN/S-1/gone.wav');
        file('System Volume Information/gone.wav');
        Directory('${h.mountPoint(1)}/folder.wav').createSync();
        Link('${h.mountPoint(1)}/again').createSync(h.mountPoint(1));

        expect(await list(), equals([kept]));
      });

      test('reads a read-only drive', () async {
        await plugIn(status: .readOnly);
        final beat = file('beat.wav');

        expect(await list(), equals([beat]));
      });

      test('lists nothing on a drive that cannot be read', () async {
        await plugIn(status: .ejected);
        file('beat.wav');

        expect(await list(), isEmpty);
        expect(
          await repo.listAudioFiles(2, extensions: const {'.wav'}),
          isEmpty,
        );
      });

      test('leaves out a folder that cannot be read', () async {
        await plugIn();
        final beat = file('beat.wav');
        file('locked/other.wav');
        final locked = '${h.mountPoint(1)}/locked';
        Process.runSync('chmod', ['a-r', locked]);
        addTearDown(() => Process.runSync('chmod', ['u+r', locked]));

        expect(await list(), equals([beat]));
      });

      // A folder that is gone once its name has been read.
      Future<List<String>> listWithAFolderGone() {
        final entries = [
          File(file('beat.wav')),
          Directory('${h.mountPoint(1)}/gone'),
        ];
        return IOOverrides.runZoned(
          list,
          createDirectory: (_) => _Folder(entries),
        );
      }

      test('lists nothing when the drive is pulled meanwhile', () async {
        await plugIn();

        final listing = listWithAFolderGone();
        // The reads fail before the drive's record goes.
        unawaited(
          Future<void>.delayed(
            const Duration(milliseconds: 50),
            () => h.client.detach(1),
          ),
        );

        expect(await listing, isEmpty);
        expect(repo.readersOn(1), isEmpty);
      });

      test(
        'leaves out a folder that is gone from a drive that stays',
        () async {
          await plugIn(grace: const Duration(milliseconds: 20));

          expect(
            await listWithAFolderGone(),
            equals(['${h.mountPoint(1)}/beat.wav']),
          );
          expect(repo.readersOn(1), isEmpty);
        },
      );

      test('gives way to an eject', () async {
        await plugIn();
        for (var i = 0; i < 50; i++) {
          file('$i/beat.wav');
        }

        final listing = list();
        expect(repo.readersOn(1).single.purpose, equals(ReadPurpose.audioList));
        final eject = repo.eject(1);

        expect(await listing, isEmpty);
        expect(repo.readersOn(1), isEmpty);
        h.client.detach(1);
        await eject;
      });

      test('lets go of the drive once it has listed it', () async {
        await plugIn();
        file('beat.wav');

        await list();

        expect(repo.readersOn(1), isEmpty);
      });
    });

    group('withWriteLease for ${WritePurpose.audioImport}', () {
      const drive = StorageDestination.removable(1);

      late Harness h;
      late StorageRepository repo;

      setUp(() async {
        h = Harness();
        repo = h.build(initial: [h.record(1, status: .readOnly)]);
        await pumpEventQueue();
      });

      tearDown(() async {
        await repo.dispose();
        h.dispose();
      });

      test('holds a read-only drive, and its eject names the copy', () async {
        final copied = Completer<String>();
        final copy = repo.withWriteLease(
          drive,
          WritePurpose.audioImport,
          (root) => copied.future.then((name) => '$root/$name'),
        );

        await expectLater(
          repo.eject(1),
          throwsA(
            isA<EjectRefused>().having(
              (refused) => refused.holders.single.purpose,
              'purpose',
              equals(WritePurpose.audioImport),
            ),
          ),
        );

        copied.complete('beat.wav');
        expect(await copy, equals('${h.mountPoint(1)}/beat.wav'));
        expect(repo.leases, isEmpty);
      });

      test('ends with $StorageVolumeLost when the drive is pulled', () async {
        final copy = repo.withWriteLease(
          drive,
          WritePurpose.audioImport,
          (_) => Completer<String>().future,
        );
        unawaited(pumpEventQueue().then((_) => h.client.detach(1)));

        await expectLater(copy, throwsA(const StorageFailure.volumeLost(1)));
        expect(repo.leases, isEmpty);
      });
    });
  });
}
