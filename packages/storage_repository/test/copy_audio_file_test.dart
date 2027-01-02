import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:storage_repository/storage_repository.dart';

import 'helpers/harness.dart';

void main() {
  group(StorageRepository, () {
    group('copyAudioFile', () {
      late Harness h;
      late StorageRepository repo;

      setUp(() => h = Harness());

      tearDown(() async {
        await repo.dispose();
        h.dispose();
      });

      String staging() => '${h.root.path}/staging';

      Future<String> copy({
        void Function(double fraction)? onProgress,
        bool Function()? cancelled,
      }) {
        final file = File('${h.mountPoint(1)}/loop.wav')
          ..writeAsBytesSync(List.filled(4096, 7));
        return repo.copyAudioFile(
          generation: 1,
          sourcePath: file.path,
          stagingDirectory: staging(),
          onProgress: onProgress,
          cancelled: cancelled,
        );
      }

      test('copies the file whole, says how far it is, and refuses eject '
          'until it ends', () async {
        Object? refusal;
        repo = h.build(
          initial: [h.record(1, status: .readOnly)],
          copyBytes: (from, part, shouldAbort) async {
            await repo
                .eject(1)
                .then<void>(
                  (_) {},
                  onError: (Object e) {
                    refusal = e;
                  },
                );
            final bytes = from.readAsBytesSync();
            part.writeAsBytesSync(bytes.sublist(0, 1024));
            shouldAbort();
            part.writeAsBytesSync(bytes);
          },
        );
        await pumpEventQueue();
        final progress = <double>[];

        final path = await copy(onProgress: progress.add);

        expect(File(path).lengthSync(), equals(4096));
        expect(progress, equals([0.25, 1]));
        expect(
          refusal,
          isA<EjectRefused>().having(
            (refused) => refused.holders.single.purpose,
            'purpose',
            equals(WritePurpose.audioImport),
          ),
        );
        expect(repo.leases, isEmpty);
      });

      test('leaves nothing and throws $StorageVolumeLost when the drive is '
          'pulled', () async {
        repo = h.build(
          initial: [h.record(1)],
          copyBytes: (from, part, shouldAbort) async {
            part.writeAsBytesSync([1, 2, 3]);
            h.client.detach(1);
            await pumpEventQueue();
            if (shouldAbort()) throw const FileSystemException('aborted');
          },
        );
        await pumpEventQueue();

        await expectLater(copy(), throwsA(const StorageFailure.volumeLost(1)));

        expect(h.filesUnder(staging()), isEmpty);
        expect(repo.leases, isEmpty);
      });

      test(
        'leaves nothing when the drive is pulled after the last write',
        () async {
          repo = h.build(
            initial: [h.record(1)],
            copyBytes: (from, part, shouldAbort) async {
              part.writeAsBytesSync(from.readAsBytesSync());
              h.client.detach(1);
              await pumpEventQueue();
            },
          );
          await pumpEventQueue();

          await expectLater(
            copy(),
            throwsA(const StorageFailure.volumeLost(1)),
          );

          expect(h.filesUnder(staging()), isEmpty);
          expect(repo.leases, isEmpty);
        },
      );

      test('leaves nothing and throws $DriveExportCancelled when it is '
          'cancelled', () async {
        repo = h.build(
          initial: [h.record(1)],
          copyBytes: (from, part, shouldAbort) async {
            part.writeAsBytesSync([1, 2, 3]);
            if (shouldAbort()) throw const FileSystemException('aborted');
          },
        );
        await pumpEventQueue();

        await expectLater(
          copy(cancelled: () => true),
          throwsA(isA<DriveExportCancelled>()),
        );

        expect(h.filesUnder(staging()), isEmpty);
      });

      test(
        'leaves nothing when it is cancelled after its last write',
        () async {
          var cancelled = false;
          repo = h.build(
            initial: [h.record(1)],
            copyBytes: (from, part, shouldAbort) async {
              part.writeAsBytesSync(from.readAsBytesSync());
              cancelled = true;
            },
          );
          await pumpEventQueue();

          await expectLater(
            copy(cancelled: () => cancelled),
            throwsA(isA<DriveExportCancelled>()),
          );

          expect(h.filesUnder(staging()), isEmpty);
        },
      );

      test('removes a copy that a crash left before it was kept', () async {
        repo = h.build(initial: [h.record(1)]);
        await pumpEventQueue();
        File('${staging()}/.audio.0123456789abcdef.part')
          ..createSync(recursive: true)
          ..writeAsStringSync('left');

        final path = await copy();

        expect(h.filesUnder(staging()), equals([path.split('/').last]));
      });

      test('is refused while a performance records to Internal', () async {
        final guards = GuardRegistry();
        repo = h.build(initial: [h.record(1)], guards: guards);
        await pumpEventQueue();
        guards.enter(.capture, const .internal(), purpose: 'take');

        await expectLater(
          copy(),
          throwsA(const StorageFailure.busy(GuardKind.capture)),
        );
      });
    });
  });
}
