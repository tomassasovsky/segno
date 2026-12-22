import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

import 'helpers/harness.dart';

void main() {
  late Harness h;
  late StorageRepository repo;

  const internal = StorageDestination.internal();
  const usb1 = StorageDestination.removable(1);

  setUp(() => h = Harness());
  tearDown(() async {
    await repo.dispose();
    h.dispose();
  });

  /// A copy step that writes half of the source into the part, then does
  /// [midway] (a drive pulled, a disk filling up) and continues or throws.
  CopyBytes halfThen(FutureOr<void> Function(bool Function() abort) midway) {
    return (source, part, shouldAbort) async {
      final bytes = source.readAsBytesSync();
      part.writeAsBytesSync(bytes.sublist(0, bytes.length ~/ 2), flush: true);
      await midway(shouldAbort);
      if (shouldAbort()) throw const FileSystemException('aborted');
      part.writeAsBytesSync(bytes, flush: true);
    };
  }

  group('a copy that completes', () {
    test(
      'writes a hidden part of its own first, renames it into place only '
      'once it is complete, under a copy lease, then syncs the volume',
      () async {
        final source = h.source('take.wav', 300000);
        final seen = <String>[];
        final target = File('${h.exports}/Segno/Performances/take.wav');
        repo = h.build(
          copyBytes: (from, part, shouldAbort) async {
            seen
              ..add('part ${part.path.substring(h.exports.length + 1)}')
              ..add('target exists: ${target.existsSync()}')
              ..add('volume synced: ${h.volumeSyncs.length}')
              ..add('lease: ${repo.leases.map((l) => l.purpose.name).join()}');
            await part.writeAsBytes(await from.readAsBytes(), flush: true);
          },
        );

        final written = await repo.copyFile(
          source.path,
          internal,
          'Segno/Performances/take.wav',
          onConflict: ConflictPolicy.ask,
        );

        expect(written, '${h.exports}/Segno/Performances/take.wav');
        expect(seen, [
          matches(
            RegExp(
              r'^part Segno/Performances/\.take\.wav\.[0-9a-f]{16}\.part$',
            ),
          ),
          'target exists: false',
          'volume synced: 0',
          'lease: copy',
        ]);
        expect(h.volumeSyncs, [h.exports], reason: 'after');
        expect(File(written).readAsBytesSync(), source.readAsBytesSync());
        expect(h.filesUnder(h.exports), ['Segno/Performances/take.wav']);
        expect(repo.leases, isEmpty);
      },
    );

    test('the volume is synced after the rename, not only the directory: on '
        'vfat the new entry reads size 0 until the inode is written back '
        '(#1797)', () async {
      final source = h.source('take.wav', 4096);
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      final atSync = <String>[];
      h.io.onVolumeSync = (_) => atSync.addAll(h.filesUnder(h.mountPoint(1)));

      final written = await repo.copyFile(
        source.path,
        usb1,
        'Segno/Performances/take.wav',
        onConflict: ConflictPolicy.replace,
      );

      expect(h.volumeSyncs, [h.mountPoint(1)]);
      expect(atSync, ['Segno/Performances/take.wav']);
      expect(h.synced, isEmpty, reason: 'the volume sync covers them');
      expect(File(written).lengthSync(), 4096);
    });

    test('publishes with the rename that never replaces: no empty file ever '
        'stands at the final name', () async {
      final source = h.source('take.wav', 100);
      repo = h.build();

      final written = await repo.copyFile(
        source.path,
        internal,
        'take.wav',
        onConflict: ConflictPolicy.keepBoth,
      );

      final rename = h.io.renames.single;
      expect(
        rename.from,
        matches(RegExp(r'/\.take\.wav\.[0-9a-f]{16}\.part$')),
      );
      expect(rename.to, written);
      expect(rename.taken, isFalse);
      expect(File(written).readAsBytesSync(), source.readAsBytesSync());
    });

    test('a volume sync the device refuses fails the copy as io: '
        '"copied" is never claimed for a rename that is not durable, and the '
        'failure says where the complete file is', () async {
      final source = h.source('take.wav', 100);
      repo = h.build();
      h.io.failingSyncs.add(h.exports);

      await expectLater(
        repo.copyFile(
          source.path,
          internal,
          'Segno/take.wav',
          onConflict: ConflictPolicy.ask,
        ),
        throwsA(
          isA<StorageIo>().having(
            (e) => e.writtenTo,
            'writtenTo',
            '${h.exports}/Segno/take.wav',
          ),
        ),
      );
      expect(
        File('${h.exports}/Segno/take.wav').readAsBytesSync(),
        source.readAsBytesSync(),
      );
      expect(repo.leases, isEmpty);
    });

    test('a sync that fails because the drive was pulled is a lost volume, '
        'not an I/O error', () async {
      final source = h.source('take.wav', 100);
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      h.io.failingSyncs.add(h.mountPoint(1));
      // The sync fails with EIO as the drive goes; its record follows.
      h.io.onSyncFailure = () => h.client.detach(1);

      await expectLater(
        repo.copyFile(
          source.path,
          const StorageDestination.removable(1),
          'take.wav',
          onConflict: ConflictPolicy.ask,
        ),
        throwsA(const StorageFailure.volumeLost(1)),
      );
    });

    test('the real copy lands byte for byte on a mounted volume', () async {
      final source = h.source('take.wav', 3 * 1024 * 1024 + 17);
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();

      final written = await repo.copyFile(
        source.path,
        usb1,
        'Segno/take.wav',
        onConflict: ConflictPolicy.ask,
      );

      expect(written, '${h.mountPoint(1)}/Segno/take.wav');
      expect(File(written).readAsBytesSync(), source.readAsBytesSync());
      expect(h.filesUnder(h.mountPoint(1)), ['Segno/take.wav']);
    });
  });

  group('a copy that fails leaves no partial file and the source intact', () {
    test('an interrupted copy (an I/O error midway) is io, with no part and '
        'no target left behind', () async {
      final source = h.source('take.wav', 100000);
      final before = source.readAsBytesSync();
      repo = h.build(
        copyBytes: halfThen((_) => throw osError(71, 'Protocol error')),
      );

      await expectLater(
        repo.copyFile(
          source.path,
          internal,
          'take.wav',
          onConflict: ConflictPolicy.ask,
        ),
        throwsA(const StorageFailure.io('Protocol error')),
      );

      expect(h.filesUnder(h.exports), isEmpty);
      expect(source.readAsBytesSync(), before);
      expect(repo.leases, isEmpty);
    });

    test(
      'a full disk (ENOSPC) is full; a file being replaced stays whole',
      () async {
        final source = h.source('take.wav', 100000);
        repo = h.build(
          copyBytes: halfThen(
            (_) => throw osError(28, 'No space left on device'),
          ),
        );
        File('${h.exports}/take.wav').writeAsStringSync('the old take');

        await expectLater(
          repo.copyFile(
            source.path,
            internal,
            'take.wav',
            onConflict: ConflictPolicy.replace,
          ),
          throwsA(const StorageFailure.full()),
        );

        expect(h.filesUnder(h.exports), ['take.wav']);
        expect(
          File('${h.exports}/take.wav').readAsStringSync(),
          'the old take',
        );
      },
    );

    test('a read-only filesystem (EROFS) is readOnly, even before the part '
        'exists', () async {
      final source = h.source('take.wav', 10);
      repo = h.build(
        copyBytes: (source, part, shouldAbort) async =>
            throw osError(30, 'Read-only file system'),
      );

      await expectLater(
        repo.copyFile(
          source.path,
          internal,
          'take.wav',
          onConflict: ConflictPolicy.ask,
        ),
        throwsA(const StorageFailure.readOnly()),
      );
      expect(h.filesUnder(h.exports), isEmpty);
    });

    test('a volume pulled mid-copy is volumeLost: the copy stops at the next '
        'write and the part goes', () async {
      final source = h.source('take.wav', 100000);
      repo = h.build(
        initial: [h.record(1)],
        copyBytes: halfThen((abort) async {
          h.client.detach(1);
          await pumpEventQueue();
          expect(abort(), isTrue);
        }),
      );
      await pumpEventQueue();

      await expectLater(
        repo.copyFile(
          source.path,
          usb1,
          'take.wav',
          onConflict: ConflictPolicy.ask,
        ),
        throwsA(const StorageFailure.volumeLost(1)),
      );
      expect(h.filesUnder(h.mountPoint(1)), isEmpty);
    });

    test('the real copy tells how much is written, and a cancel stops it '
        'and deletes the part', () async {
      final source = h.source('take.wav', 3 * 1024 * 1024);
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      final written = <int>[];

      await repo.copyFile(
        source.path,
        usb1,
        'take.wav',
        onConflict: ConflictPolicy.ask,
        onWritten: written.add,
      );
      expect(written, [1 << 20, 2 << 20]);

      written.clear();
      await expectLater(
        repo.copyFile(
          source.path,
          usb1,
          'other.wav',
          onConflict: ConflictPolicy.ask,
          onWritten: written.add,
          cancelled: () => written.isNotEmpty,
        ),
        throwsA(isA<DriveExportCancelled>()),
      );
      expect(written, [1 << 20]);
      expect(h.filesUnder(h.mountPoint(1)), ['take.wav']);
    });

    test('the real copy also stops when the volume goes', () async {
      final source = h.source('take.wav', 8 * 1024 * 1024);
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();

      final copy = repo.copyFile(
        source.path,
        usb1,
        'take.wav',
        onConflict: ConflictPolicy.ask,
      );
      h.client.detach(1);

      await expectLater(copy, throwsA(const StorageFailure.volumeLost(1)));
      expect(h.filesUnder(h.mountPoint(1)), isEmpty);
    });

    test('an EIO from a pulled drive is volumeLost when its record goes '
        'within the grace, and io when it does not', () async {
      final source = h.source('take.wav', 1000);
      var pull = true;
      repo = h.build(
        initial: [h.record(1)],
        volumeLossGrace: const Duration(milliseconds: 200),
        copyBytes: halfThen((_) {
          // The write fails first; the helper's record goes a moment later.
          if (pull) {
            Timer(const Duration(milliseconds: 20), () => h.client.detach(1));
          }
          throw osError(5, 'Input/output error');
        }),
      );
      await pumpEventQueue();

      pull = false;
      await expectLater(
        repo.copyFile(
          source.path,
          usb1,
          'a.wav',
          onConflict: ConflictPolicy.ask,
        ),
        throwsA(const StorageFailure.io('Input/output error')),
      );

      pull = true;
      await expectLater(
        repo.copyFile(
          source.path,
          usb1,
          'b.wav',
          onConflict: ConflictPolicy.ask,
        ),
        throwsA(const StorageFailure.volumeLost(1)),
      );
      expect(h.filesUnder(h.mountPoint(1)), isEmpty);
    });

    test('a volume lost after the last byte but before the rename is still '
        'volumeLost, with no file under the final name', () async {
      final source = h.source('take.wav', 1000);
      repo = h.build(
        initial: [h.record(1)],
        copyBytes: (from, part, shouldAbort) async {
          part.writeAsBytesSync(from.readAsBytesSync(), flush: true);
          h.client.detach(1);
          await pumpEventQueue();
        },
      );
      await pumpEventQueue();

      await expectLater(
        repo.copyFile(
          source.path,
          usb1,
          'take.wav',
          onConflict: ConflictPolicy.ask,
        ),
        throwsA(const StorageFailure.volumeLost(1)),
      );
      expect(h.filesUnder(h.mountPoint(1)), isEmpty);
    });
  });

  group('refused before writing', () {
    test('a read-only volume, an absent one, and a path that leaves the '
        'root', () async {
      final source = h.source('take.wav', 10);
      repo = h.build(
        initial: [h.record(1, status: RemovableVolumeRecordStatus.readOnly)],
      );
      await pumpEventQueue();

      Future<String> copyTo(StorageDestination d, String path) =>
          repo.copyFile(source.path, d, path, onConflict: ConflictPolicy.ask);

      await expectLater(
        copyTo(usb1, 'take.wav'),
        throwsA(const StorageFailure.readOnly()),
      );
      await expectLater(
        copyTo(const StorageDestination.removable(2), 'take.wav'),
        throwsA(const StorageFailure.volumeLost(2)),
      );
      for (final bad in ['', '/etc/passwd', '../take.wav', 'a//b', 'a/./b']) {
        expect(() => copyTo(internal, bad), throwsArgumentError, reason: bad);
      }
      expect(h.filesUnder(h.root.path), ['take.wav']);
      expect(repo.leases, isEmpty);
    });

    test('a source larger than the filesystem of the drive holds (4 GiB '
        'on FAT32): nothing is created on the drive', () async {
      // Sparse: 4 GiB long, no data written.
      final source = File('${h.root.path}/long.wav')..createSync();
      source.openSync(mode: FileMode.write)
        ..truncateSync(1 << 32)
        ..closeSync();
      repo = h.build(initial: [h.record(1, fsType: 'vfat')]);
      await pumpEventQueue();

      await expectLater(
        repo.copyFile(
          source.path,
          usb1,
          'Segno/Performances/long.wav',
          onConflict: ConflictPolicy.ask,
        ),
        throwsA(
          const StorageFailure.fileTooLarge(
            fsType: 'vfat',
            maxFileBytes: 0xFFFFFFFF,
            fileBytes: 1 << 32,
          ),
        ),
      );
      expect(Directory(h.mountPoint(1)).listSync(), isEmpty);
      expect(repo.leases, isEmpty);
    });
  });

  group('checkFileSizes (#1794)', () {
    test('FAT32 refuses a file of 4 GiB and names the largest', () async {
      repo = h.build(initial: [h.record(1, fsType: 'vfat')]);
      await pumpEventQueue();

      expect(
        () => repo.checkFileSizes(usb1, [10, 1 << 32, (1 << 32) + 1, 20]),
        throwsA(
          const StorageFailure.fileTooLarge(
            fsType: 'vfat',
            maxFileBytes: 0xFFFFFFFF,
            fileBytes: (1 << 32) + 1,
          ),
        ),
      );
    });

    test('FAT32 takes a file one byte under 4 GiB', () async {
      repo = h.build(initial: [h.record(1, fsType: 'vfat')]);
      await pumpEventQueue();

      expect(
        () => repo.checkFileSizes(usb1, [0xFFFFFFFF, 10]),
        returnsNormally,
      );
    });

    test('exFAT, NTFS and ext4 take files over 4 GiB, and so does '
        'Internal', () async {
      repo = h.build(
        initial: [
          h.record(1),
          h.record(2, fsType: 'ntfs'),
          h.record(3, fsType: 'ext4'),
        ],
      );
      await pumpEventQueue();

      for (final destination in const [
        usb1,
        StorageDestination.removable(2),
        StorageDestination.removable(3),
        internal,
      ]) {
        expect(
          () => repo.checkFileSizes(destination, [1 << 34]),
          returnsNormally,
          reason: '$destination',
        );
      }
    });
  });

  for (final noReplace in [true, false]) {
    final fs = noReplace ? '' : ' (no RENAME_NOREPLACE: the claim)';
    StorageRepository build({CopyBytes? copyBytes}) {
      h.io.canRefuseReplacement = noReplace;
      return h.build(copyBytes: copyBytes);
    }

    group('a name that is already there$fs', () {
      late File source;

      setUp(() {
        source = h.source('take.wav', 64);
        repo = build();
        File('${h.exports}/take.wav').writeAsStringSync('old');
      });

      Future<String> copyAs(String name, ConflictPolicy policy) =>
          repo.copyFile(source.path, internal, name, onConflict: policy);

      test('ask stops with NameConflict before writing anything', () async {
        await expectLater(
          copyAs('take.wav', ConflictPolicy.ask),
          throwsA(
            isA<NameConflict>()
                .having(
                  (e) => e.existingPath,
                  'existingPath',
                  '${h.exports}/take.wav',
                )
                .having(
                  (e) => '$e',
                  'toString',
                  'a file already exists at ${h.exports}/take.wav',
                ),
          ),
        );
        expect(h.filesUnder(h.exports), ['take.wav']);
        expect(File('${h.exports}/take.wav').readAsStringSync(), 'old');
        expect(repo.leases, isEmpty);
      });

      test('keep both writes name (2).ext, then (3)', () async {
        expect(
          await copyAs('take.wav', ConflictPolicy.keepBoth),
          '${h.exports}/take (2).wav',
        );
        expect(
          await copyAs('take.wav', ConflictPolicy.keepBoth),
          '${h.exports}/take (3).wav',
        );
        expect(h.filesUnder(h.exports), [
          'take (2).wav',
          'take (3).wav',
          'take.wav',
        ]);
        expect(File('${h.exports}/take.wav').readAsStringSync(), 'old');
        expect(
          File('${h.exports}/take (2).wav').readAsBytesSync(),
          source.readAsBytesSync(),
        );
      });

      test('keep both puts the number at the end of a name without an '
          'extension, a dotfile included', () async {
        File('${h.exports}/notes').writeAsStringSync('old');
        File('${h.exports}/.segno').writeAsStringSync('old');
        Directory('${h.exports}/v1.2').createSync();
        File('${h.exports}/v1.2/mix').writeAsStringSync('old');

        expect(
          await copyAs('notes', ConflictPolicy.keepBoth),
          '${h.exports}/notes (2)',
        );
        expect(
          await copyAs('.segno', ConflictPolicy.keepBoth),
          '${h.exports}/.segno (2)',
        );
        expect(
          await copyAs('v1.2/mix', ConflictPolicy.keepBoth),
          '${h.exports}/v1.2/mix (2)',
        );
      });

      test('replace writes over it', () async {
        expect(
          await copyAs('take.wav', ConflictPolicy.replace),
          '${h.exports}/take.wav',
        );
        expect(h.filesUnder(h.exports), ['take.wav']);
        expect(
          File('${h.exports}/take.wav').readAsBytesSync(),
          source.readAsBytesSync(),
        );
      });
    });

    group('copies in flight together$fs', () {
      /// A copy step that writes its source, then waits for [gate].
      CopyBytes gated(Map<String, Completer<void>> gates) {
        return (source, part, shouldAbort) async {
          part.writeAsBytesSync(source.readAsBytesSync(), flush: true);
          final gate = gates[source.path.split('/').last];
          if (gate != null) await gate.future;
        };
      }

      test('two copies to one name never share a part, and each publishes '
          'its own bytes', () async {
        final a = h.source('a.wav', 2000);
        final b = File('${h.root.path}/b.wav')
          ..writeAsBytesSync(List.filled(2000, 7), flush: true);
        final gates = {'a.wav': Completer<void>()};
        final parts = <String>[];
        repo = build(
          copyBytes: (source, part, abort) {
            parts.add(part.path);
            return gated(gates)(source, part, abort);
          },
        );
        File('${h.exports}/take.wav').writeAsStringSync('old');

        final first = repo.copyFile(
          a.path,
          internal,
          'take.wav',
          onConflict: ConflictPolicy.keepBoth,
        );
        await pumpEventQueue();
        final second = await repo.copyFile(
          b.path,
          internal,
          'take.wav',
          onConflict: ConflictPolicy.keepBoth,
        );
        gates['a.wav']!.complete();
        final firstPath = await first;

        expect(parts, hasLength(2));
        expect(parts.toSet(), hasLength(2), reason: 'one part per copy');
        expect(second, '${h.exports}/take (2).wav');
        expect(firstPath, '${h.exports}/take (3).wav');
        expect(File(second).readAsBytesSync(), b.readAsBytesSync());
        expect(File(firstPath).readAsBytesSync(), a.readAsBytesSync());
        expect(File('${h.exports}/take.wav').readAsStringSync(), 'old');
        expect(h.filesUnder(h.exports), [
          'take (2).wav',
          'take (3).wav',
          'take.wav',
        ]);
      });

      test('ask: of two copies to one new name the second meets NameConflict '
          'and leaves nothing behind', () async {
        final a = h.source('a.wav', 100);
        final b = h.source('b.wav', 100);
        final gates = {'a.wav': Completer<void>()};
        repo = build(copyBytes: gated(gates));

        final first = repo.copyFile(
          a.path,
          internal,
          'take.wav',
          onConflict: ConflictPolicy.ask,
        );
        await pumpEventQueue();
        await repo.copyFile(
          b.path,
          internal,
          'take.wav',
          onConflict: ConflictPolicy.ask,
        );
        gates['a.wav']!.complete();

        await expectLater(first, throwsA(isA<NameConflict>()));
        expect(h.filesUnder(h.exports), ['take.wav']);
        expect(
          File('${h.exports}/take.wav').readAsBytesSync(),
          b.readAsBytesSync(),
        );
      });

      test('a file that appears under the name while the bytes are copied is '
          'never overwritten', () async {
        final source = h.source('take.wav', 100);
        var policy = ConflictPolicy.ask;
        repo = build(
          copyBytes: (from, part, abort) async {
            part.writeAsBytesSync(from.readAsBytesSync(), flush: true);
            // Someone else writes the name meanwhile.
            File('${h.exports}/x.wav').writeAsStringSync('theirs');
          },
        );

        await expectLater(
          repo.copyFile(source.path, internal, 'x.wav', onConflict: policy),
          throwsA(isA<NameConflict>()),
        );
        expect(File('${h.exports}/x.wav').readAsStringSync(), 'theirs');
        expect(h.filesUnder(h.exports), ['x.wav']);

        File('${h.exports}/x.wav').deleteSync();
        policy = ConflictPolicy.keepBoth;
        expect(
          await repo.copyFile(
            source.path,
            internal,
            'x.wav',
            onConflict: policy,
          ),
          '${h.exports}/x (2).wav',
        );
        expect(File('${h.exports}/x.wav').readAsStringSync(), 'theirs');
      });

      test('a copy refused by the rename leaves the name as it was and no '
          'part behind', () async {
        final source = h.source('take.wav', 100);
        repo = build(
          copyBytes: (from, part, abort) async {
            part.writeAsBytesSync(from.readAsBytesSync(), flush: true);
            File('${h.exports}/y.wav').writeAsStringSync('theirs');
          },
        );

        await expectLater(
          repo.copyFile(
            source.path,
            internal,
            'y.wav',
            onConflict: ConflictPolicy.ask,
          ),
          throwsA(isA<NameConflict>()),
        );
        expect(h.filesUnder(h.exports), ['y.wav']);
        expect(h.io.renames.single.taken, isTrue);
      });
    });

    group('names around the part$fs', () {
      test("a user's own <name>.part and other dotfiles are left alone; a "
          'part a crash left is swept', () async {
        final source = h.source('take.wav', 100);
        repo = build();
        File('${h.exports}/take.wav.part').writeAsStringSync('mine');
        File('${h.exports}/.notes.part').writeAsStringSync('mine too');
        File('${h.exports}/.take.wav.0123456789abcdef.part')
            .writeAsStringSync('left by a crash');

        await repo.copyFile(
          source.path,
          internal,
          'take.wav',
          onConflict: ConflictPolicy.ask,
        );

        expect(h.filesUnder(h.exports), [
          '.notes.part',
          'take.wav',
          'take.wav.part',
        ]);
        expect(File('${h.exports}/take.wav.part').readAsStringSync(), 'mine');
      });

      test('a directory is swept once per run: a crash leaves its parts '
          'before the run starts', () async {
        final source = h.source('take.wav', 100);
        repo = build();
        await repo.copyFile(
          source.path,
          internal,
          'a.wav',
          onConflict: ConflictPolicy.ask,
        );
        final listed = File('${h.exports}/.b.wav.0123456789abcdef.part')
          ..writeAsStringSync('not this run');

        await repo.copyFile(
          source.path,
          internal,
          'b.wav',
          onConflict: ConflictPolicy.ask,
        );

        expect(listed.existsSync(), isTrue);
      });

      test('a directory at the name is a name that is taken: ask stops before '
          'writing a byte', () async {
        final source = h.source('take.wav', 100);
        var copies = 0;
        repo = build(
          copyBytes: (from, part, abort) async {
            copies++;
            part.writeAsBytesSync(from.readAsBytesSync(), flush: true);
          },
        );
        Directory('${h.exports}/take.wav').createSync();

        await expectLater(
          repo.copyFile(
            source.path,
            internal,
            'take.wav',
            onConflict: ConflictPolicy.ask,
          ),
          throwsA(isA<NameConflict>()),
        );
        expect(copies, 0, reason: 'nothing was written');
        expect(
          await repo.copyFile(
            source.path,
            internal,
            'take.wav',
            onConflict: ConflictPolicy.keepBoth,
          ),
          '${h.exports}/take (2).wav',
        );
      });

      test('a rename that fails takes the claimed name with it: no empty '
          'file is left under the final name', () async {
        final source = h.source('take.wav', 100);
        repo = build(
          copyBytes: (from, part, abort) async {
            // The part vanishes before the rename (a sweep by someone else).
            part
              ..writeAsBytesSync(from.readAsBytesSync(), flush: true)
              ..deleteSync();
          },
        );

        await expectLater(
          repo.copyFile(
            source.path,
            internal,
            'take.wav',
            onConflict: ConflictPolicy.keepBoth,
          ),
          throwsA(isA<StorageIo>()),
        );
        expect(h.filesUnder(h.exports), isEmpty);
      });

      test('a name that cannot be claimed for another reason than "already '
          'there" is an I/O failure', () async {
        final source = h.source('take.wav', 100);
        final dir = Directory('${h.exports}/locked');
        addTearDown(() => Process.runSync('chmod', ['755', dir.path]));
        repo = build(
          copyBytes: (from, part, abort) async {
            part.writeAsBytesSync(from.readAsBytesSync(), flush: true);
            Process.runSync('chmod', ['555', dir.path]);
          },
        );
        dir.createSync();

        await expectLater(
          repo.copyFile(
            source.path,
            internal,
            'locked/take.wav',
            onConflict: ConflictPolicy.ask,
          ),
          throwsA(isA<StorageIo>()),
        );
        expect(File('${dir.path}/take.wav').existsSync(), isFalse);
      });
    });
  }

  group('a source that cannot be read', () {
    test('is io at once, never a lost destination, even on a removable '
        'volume', () async {
      repo = h.build(
        initial: [h.record(1)],
        volumeLossGrace: const Duration(seconds: 30),
      );
      await pumpEventQueue();
      final clock = Stopwatch()..start();

      await expectLater(
        repo.copyFile(
          '${h.root.path}/missing.wav',
          usb1,
          'take.wav',
          onConflict: ConflictPolicy.ask,
        ),
        throwsA(isA<StorageIo>()),
      );

      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
      expect(h.filesUnder(h.mountPoint(1)), isEmpty);
    });
  });

  group('the real copy step', () {
    // These call the static copy step and need no repository, but the shared
    // tearDown disposes one: build it, or a randomized order that runs this
    // group first meets an unassigned late variable.
    setUp(() => repo = h.build());

    test('writes every byte, then fsyncs the part once, after the last '
        'write and before it is closed', () async {
      final source = h.source('take.wav', 10000);
      final part = File('${h.root.path}/part');
      final synced = <int>[];

      await StorageRepository.copyChunks(
        source,
        part,
        () => false,
        chunkSize: 1000,
        sync: (file) async => synced.add(await file.length()),
      );

      expect(synced, [10000]);
      expect(part.readAsBytesSync(), source.readAsBytesSync());
    });

    test('stops within one chunk of the volume going', () async {
      final source = h.source('take.wav', 10000);
      final part = File('${h.root.path}/part');
      var polls = 0;
      var synced = false;

      await expectLater(
        StorageRepository.copyChunks(
          source,
          part,
          () => ++polls > 2,
          chunkSize: 1000,
          sync: (_) async => synced = true,
        ),
        throwsA(isA<FileSystemException>()),
      );

      expect(part.lengthSync(), 2000, reason: 'two chunks, then it stopped');
      expect(synced, isFalse);
    });

    test('blames the source for the source', () async {
      await expectLater(
        StorageRepository.copyChunks(
          File('${h.root.path}/missing.wav'),
          File('${h.root.path}/part'),
          () => false,
        ),
        throwsA(
          isA<SourceReadFailure>().having(
            (e) => '$e',
            'toString',
            startsWith('cannot read the source'),
          ),
        ),
      );
    });

    test("the default fsync is the file's flush", () async {
      final source = h.source('take.wav', 10);
      final part = File('${h.root.path}/part');
      await StorageRepository.copyChunks(source, part, () => false);
      expect(part.readAsBytesSync(), source.readAsBytesSync());
    });
  });
  group('syncVolume', () {
    test('syncs the volume at its mount point, under a copy lease', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      final leases = <String>[];
      h.io.onVolumeSync = (_) =>
          leases.addAll(repo.leases.map((l) => l.purpose.name));

      await repo.syncVolume(usb1);

      expect(h.volumeSyncs, [h.mountPoint(1)]);
      expect(leases, ['copy']);
      expect(repo.leases, isEmpty);
    });

    test(
      'a sync the device refuses is io and an unmounted volume is lost',
      () async {
        repo = h.build(initial: [h.record(1)]);
        await pumpEventQueue();
        h.io.failingSyncs.add(h.mountPoint(1));

        await expectLater(repo.syncVolume(usb1), throwsA(isA<StorageIo>()));
        await expectLater(
          repo.syncVolume(const StorageDestination.removable(2)),
          throwsA(const StorageFailure.volumeLost(2)),
        );
        expect(h.volumeSyncs, isEmpty);
        expect(repo.leases, isEmpty);
      },
    );

    test(
      'a sync that fails because the drive was pulled is a lost volume',
      () async {
        repo = h.build(initial: [h.record(1)]);
        await pumpEventQueue();
        h.io.failingSyncs.add(h.mountPoint(1));
        h.io.onSyncFailure = () => h.client.detach(1);

        await expectLater(
          repo.syncVolume(usb1),
          throwsA(const StorageFailure.volumeLost(1)),
        );
      },
    );
  });
}
