import 'dart:io';
import 'dart:typed_data';

import 'package:operation_guards/operation_guards.dart';
import 'package:segno_engine/segno_engine.dart'
    as engine
    show DartIoEntries, FileDigest, RenameOutcome, StorageIo;
import 'package:storage_repository/storage_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

const int gib = 1 << 30;

/// A temp directory standing in for the appliance: `exports/` is Internal,
/// `media/<gen>-SEGNO_USB/` are mount points (real directories, so copies
/// can land in them), and [spaces] answers the engine's statvfs by path.
class Harness {
  new() : root = Directory.systemTemp.createTempSync('storage_repository');

  final Directory root;
  final spaces = <String, StorageVolume?>{};

  /// The engine's storage primitives, over the real filesystem.
  final io = FakeStorageIo();

  /// Every directory the repository synced, in order.
  List<String> get synced => io.synced;

  /// Every volume the repository synced, by the root it named, in order.
  List<String> get volumeSyncs => io.volumeSyncs;
  late FakeUsbStorageClient client;

  String get exports => '${root.path}/exports';
  String get media => '${root.path}/media';
  String mountPoint(int generation) => '$media/$generation-SEGNO_USB';

  /// A helper record for [generation]; a [mounted] one gets its mount point
  /// created.
  RemovableVolumeRecord record(
    int generation, {
    RemovableVolumeRecordStatus status = RemovableVolumeRecordStatus.mounted,
    bool mounted = true,
    String fsType = 'exfat',
    EjectOutcomeRecord? eject,
  }) {
    if (mounted) Directory(mountPoint(generation)).createSync(recursive: true);
    return RemovableVolumeRecord(
      generation: generation,
      kname: 'sda1',
      fingerprint: 'SanDisk_Ultra_4C530001-1A2B-3C4D',
      label: 'SEGNO USB',
      fsType: fsType,
      mountPoint: mounted ? mountPoint(generation) : null,
      sizeBytes: 32 * gib,
      status: status,
      readOnly: status == RemovableVolumeRecordStatus.readOnly,
      writeBytesPerSecond: 16777216,
      eject: eject,
    );
  }

  StorageRepository build({
    List<RemovableVolumeRecord> initial = const [],
    CopyBytes? copyBytes,
    Duration volumeLossGrace = const Duration(seconds: 2),
    bool createExports = true,
    FakeUsbStorageClient? usb,
    GuardRegistry? guards,
  }) {
    if (createExports) Directory(exports).createSync(recursive: true);
    client = usb ?? FakeUsbStorageClient(initial: initial);
    return StorageRepository(
      client: client,
      exportsRoot: () async => exports,
      volumeSpace: (path) => spaces[path],
      storageIo: io,
      guards: guards ?? GuardRegistry(),
      copyBytes: copyBytes,
      volumeLossGrace: volumeLossGrace,
    );
  }

  /// A source file of [bytes] bytes with a recognisable pattern.
  File source(String name, int bytes) =>
      File('${root.path}/$name')
        ..writeAsBytesSync(List.generate(bytes, (i) => i % 251), flush: true);

  /// Every file under [dir], relative to it, sorted.
  List<String> filesUnder(String dir) {
    final base = Directory(dir);
    if (!base.existsSync()) return const [];
    return [
      for (final entity in base.listSync(recursive: true))
        if (entity is File) entity.path.substring(dir.length + 1),
    ]..sort();
  }

  void dispose() => root.deleteSync(recursive: true);
}

/// [engine.StorageIo] over the real filesystem: the rename without
/// replacement is check-then-rename (enough for one isolate), and it can
/// play a filesystem that cannot refuse a replacement, and a directory or a
/// volume whose sync fails.
class FakeStorageIo with engine.DartIoEntries implements engine.StorageIo {
  /// Every directory synced, in order.
  final synced = <String>[];

  /// Every volume synced, by the path it was asked for, in order.
  final volumeSyncs = <String>[];

  /// Runs as a volume sync succeeds, before it is recorded: a test sees the
  /// disk as the sync found it.
  void Function(String path)? onVolumeSync;

  /// Paths whose directory or volume sync fails, as the engine reports it
  /// (EIO).
  final failingSyncs = <String>{};

  /// Runs as a sync fails, before it throws: a drive going with it.
  void Function()? onSyncFailure;

  /// False plays a filesystem without `RENAME_NOREPLACE`.
  bool canRefuseReplacement = true;

  /// Every rename without replacement asked for, and whether anything stood
  /// at the new name when it was asked.
  final renames = <({String from, String to, bool taken})>[];

  @override
  void syncDirectory(String path) {
    if (failingSyncs.contains(path)) {
      onSyncFailure?.call();
      throw FileSystemException(
        'could not sync the directory',
        path,
        const OSError('Input/output error', 5),
      );
    }
    synced.add(path);
  }

  @override
  void syncFile(String path) => throw UnimplementedError();

  @override
  void syncVolume(String path) {
    if (failingSyncs.contains(path)) {
      onSyncFailure?.call();
      throw FileSystemException(
        'could not sync the volume',
        path,
        const OSError('Input/output error', 5),
      );
    }
    onVolumeSync?.call(path);
    volumeSyncs.add(path);
  }

  @override
  engine.RenameOutcome renameWithoutReplacing(String from, String to) {
    final taken =
        FileSystemEntity.typeSync(to, followLinks: false) !=
        FileSystemEntityType.notFound;
    renames.add((from: from, to: to, taken: taken));
    if (!canRefuseReplacement) return engine.RenameOutcome.unsupported;
    if (taken) return engine.RenameOutcome.nameTaken;
    File(from).renameSync(to);
    return engine.RenameOutcome.renamed;
  }

  @override
  String digestBytes(Uint8List bytes) => throw UnimplementedError();

  @override
  engine.FileDigest digestFile(String path, {int offset = 0, int? length}) =>
      throw UnimplementedError();

  @override
  bool linkFile(String from, String to) => throw UnimplementedError();
}

/// The exception a write meets for OS error [code].
FileSystemException osError(int code, String message) =>
    FileSystemException('write failed', 'part', OSError(message, code));
