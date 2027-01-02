import 'dart:async';
import 'dart:io';

import 'package:segno_engine/segno_engine.dart' as engine show StorageIo;
import 'package:storage_repository/src/copy_names.dart';
import 'package:storage_repository/src/drive_export.dart';
import 'package:storage_repository/src/drive_texts.dart';
import 'package:storage_repository/storage_repository.dart';

/// One `copyFile` call a [FakeDrive] received.
typedef DriveCopy = ({
  String source,
  String relativePath,
  ConflictPolicy policy,
});

/// A [StorageRepository] with one drive mounted at a real temporary
/// directory, so an export's files land where a test can read them.
///
/// `copyFile` follows the repository's contract (a path must stay inside the
/// drive, `ask` throws [NameConflict] before writing, `keepBoth` names the
/// copy as the repository does, `replace` overwrites), and records every
/// call. [failOnCopy] makes the copy with that 1-based number throw
/// [failure] instead, before it writes anything, as the repository's part
/// protocol does. It does not refuse a copy to a read-only or a lost drive:
/// [withWriteLease] refuses another generation, and [leaseRefusal] stands in
/// for the guard table.
class FakeDrive implements StorageRepository {
  /// Creates a drive of [generation] mounted at [mount], whose export makes
  /// its directory calls through `storageIo`.
  new(
    this.mount, {
    required this._storageIo,
    this.generation = 3,
    this.label = 'USB',
    this.status = RemovableVolumeStatus.mounted,
    this.fsType = 'exfat',
  });

  /// Where the drive is mounted.
  final String mount;

  final engine.StorageIo _storageIo;

  /// The attach counter it was given; a test that plugs it in again counts it
  /// up.
  int generation;

  /// The drive's name.
  final String label;

  /// Its state.
  RemovableVolumeStatus status;

  /// Its filesystem, which sets the largest file it holds.
  final String fsType;

  /// Whether it is plugged in at all.
  bool present = true;

  /// What [space] answers; null is unknown.
  StorageVolume? spaceAnswer;

  /// The copy (1-based) that fails, and with what.
  int? failOnCopy;

  /// The failure [failOnCopy] throws.
  Exception failure = const StorageFailure.io('write error');

  /// Runs before each copy (1-based number), for a test that acts mid-way.
  void Function(int copy)? beforeCopy;

  /// When set, every lease is refused with it, as the repository refuses
  /// one the guard table forbids at its commit.
  StorageFailure? leaseRefusal;

  /// When set, every copy waits for it first: an export held mid-way.
  Completer<void>? hold;

  /// The bytes a held copy reports written before it waits.
  int? heldAt;

  /// Every copy asked for, in order.
  final List<DriveCopy> copies = [];

  /// Every lease's purpose, in order.
  final List<WritePurpose> leasePurposes = [];

  final StreamController<List<RemovableVolume>> _changes =
      StreamController<List<RemovableVolume>>.broadcast();

  /// The drive as the repository reports it.
  RemovableVolume get volume => RemovableVolume(
    generation: generation,
    fingerprint: 'fake-$generation',
    label: label,
    fsType: fsType,
    sizeBytes: 1 << 30,
    status: status,
    mountPoint: mount,
  );

  @override
  Stream<List<RemovableVolume>> get volumes => _changes.stream;

  @override
  List<RemovableVolume> get current => present ? [volume] : const [];

  @override
  Future<StorageVolume?> space(StorageDestination destination) async =>
      spaceAnswer;

  /// Follows the repository: a file larger than [fsType] holds refuses the
  /// write.
  @override
  void checkFileSizes(StorageDestination destination, Iterable<int> fileBytes) {
    final limit = volume.maxFileBytes;
    if (limit == null) return;
    final largest = fileBytes.fold<int>(0, (a, b) => a > b ? a : b);
    if (largest > limit) {
      throw StorageFailure.fileTooLarge(
        fsType: fsType,
        maxFileBytes: limit,
        fileBytes: largest,
      );
    }
  }

  /// The leases [acquire] gave that are still held.
  final List<WritePurpose> held = [];

  @override
  HeldLease acquire(
    StorageDestination destination,
    WritePurpose purpose, {
    String? item,
  }) {
    leasePurposes.add(purpose);
    if (leaseRefusal case final refusal?) throw refusal;
    held.add(purpose);
    return HeldLease(
      WriteLease(target: destination, purpose: purpose),
      onRelease: (_) => held.remove(purpose),
    );
  }

  @override
  Future<T> withWriteLease<T>(
    StorageDestination target,
    WritePurpose purpose,
    Future<T> Function(String root) body,
  ) async {
    leasePurposes.add(purpose);
    if (leaseRefusal case final refusal?) throw refusal;
    if (target != StorageDestination.removable(generation)) {
      throw StorageFailure.volumeLost(generation);
    }
    return await body(mount);
  }

  @override
  Future<String> copyFile(
    String sourcePath,
    StorageDestination destination,
    String relativePath, {
    required ConflictPolicy onConflict,
    void Function(int bytes)? onWritten,
    bool Function()? cancelled,
  }) async {
    copies.add((
      source: sourcePath,
      relativePath: relativePath,
      policy: onConflict,
    ));
    beforeCopy?.call(copies.length);
    if (hold case final hold?) {
      if (heldAt case final bytes?) onWritten?.call(bytes);
      await hold.future;
    }
    if (cancelled?.call() ?? false) throw const DriveExportCancelled();
    if (failOnCopy == copies.length) throw failure;
    segmentsInsideRoot(relativePath);
    var target = '$mount/$relativePath';
    bool taken(String path) =>
        FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;
    if (taken(target)) {
      switch (onConflict) {
        case ConflictPolicy.ask:
          throw NameConflict(target);
        case ConflictPolicy.keepBoth:
          final wanted = target;
          var n = 2;
          while (taken(keepBothName(wanted, n))) {
            n++;
          }
          target = keepBothName(wanted, n);
        case ConflictPolicy.replace:
          break;
      }
    }
    File(target).parent.createSync(recursive: true);
    File(sourcePath).copySync(target);
    return target;
  }

  /// Follows the repository, without its guards: the files whose names end in
  /// one of [extensions], sorted by name, skipping hidden ones, and nothing of
  /// another drive.
  @override
  Future<List<String>> listAudioFiles(
    int generation, {
    required Set<String> extensions,
  }) async {
    String name(String path) => path.split('/').last.toLowerCase();
    return [
      if (generation == this.generation)
        for (final file in files)
          if (!name(file).startsWith('.') &&
              extensions.any(name(file).endsWith))
            '$mount/$file',
    ]..sort((a, b) {
      final byName = name(a).compareTo(name(b));
      return byName != 0 ? byName : a.compareTo(b);
    });
  }

  /// Follows the repository: [hold] and [heldAt] keep the copy on the way, a
  /// cancel throws [DriveExportCancelled], and a drive that is not [present]
  /// by the end was pulled.
  @override
  Future<String> copyAudioFile({
    required int generation,
    required String sourcePath,
    required String stagingDirectory,
    void Function(double fraction)? onProgress,
    bool Function()? cancelled,
  }) async {
    leasePurposes.add(WritePurpose.audioImport);
    if (leaseRefusal case final refusal?) throw refusal;
    if (hold case final hold?) {
      if (heldAt case final bytes?) {
        onProgress?.call(bytes / File(sourcePath).lengthSync());
      }
      await hold.future;
    }
    if (!present) throw StorageFailure.volumeLost(generation);
    if (cancelled?.call() ?? false) throw const DriveExportCancelled();
    final part = File('$stagingDirectory/.audio.part')
      ..parent.createSync(recursive: true);
    return File(sourcePath).copySync(part.path).path;
  }

  /// The drive's files at each volume sync, in order.
  final List<List<String>> volumeSyncs = [];

  /// When set, every volume sync waits for it after it records the drive:
  /// an export held at its last step.
  Completer<void>? syncHold;

  /// When set, every volume sync fails with it after it records the drive.
  StorageFailure? failOnSync;

  @override
  Future<void> syncVolume(StorageDestination destination) async {
    volumeSyncs.add(files);
    if (syncHold case final hold?) await hold.future;
    if (failOnSync case final failure?) throw failure;
  }

  /// Every file on the drive, relative to its root, sorted.
  List<String> get files {
    final root = Directory(mount);
    if (!root.existsSync()) return const [];
    return [
      for (final e in root.listSync(recursive: true))
        if (e is File) e.path.substring(mount.length + 1),
    ]..sort();
  }

  /// The reads held on the drive, in order.
  final List<YieldingRead> reads = [];

  @override
  YieldingRead? beginYieldingRead(int generation, ReadPurpose purpose) {
    final read = YieldingRead(
      generation: generation,
      purpose: purpose,
      onRelease: reads.remove,
    );
    reads.add(read);
    return read;
  }

  /// Reports a change to listeners.
  void announce() => _changes.add(current);

  /// The repository's own export, over this drive's calls and its storage
  /// client's directory calls; the drive answers the copies and syncs itself.
  @override
  Future<String> exportToDrive(
    DriveExportPlan plan, {
    required int generation,
    required ConflictPolicy policy,
    required WritePurpose purpose,
    void Function(double fraction)? onProgress,
    bool Function()? cancelled,
    void Function(String step)? onSwapStep,
  }) => DriveExport(this, _storageIo).run(
    plan,
    generation: generation,
    policy: policy,
    purpose: purpose,
    onProgress: onProgress,
    cancelled: cancelled,
    onSwapStep: onSwapStep,
  );

  /// No titled export is reported.
  @override
  Stream<DriveExportProgress> get exports => const Stream.empty();

  /// The repository's own reading of the drive's text files.
  @override
  Future<Map<String, String>> readDriveTexts(
    int generation,
    String folder, {
    required String extension,
  }) => DriveTexts(this).read(generation, folder, extension: extension);

  /// The repository's own writing of text files, through [exportToDrive].
  @override
  Future<void> writeDriveTexts(
    int generation,
    String folder,
    Map<String, String> texts, {
    required String extension,
  }) => DriveTexts(this).write(generation, folder, texts, extension: extension);

  /// Closes the change stream.
  Future<void> close() => _changes.close();

  /// Anything a test does not drive is not part of this fake.
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// A console with several drives plugged in: each call goes to the drive it
/// names.
class FakeDrives implements StorageRepository {
  /// Creates the storage holding [drives].
  new(this.drives);

  /// The drives, in the order they were plugged in.
  final List<FakeDrive> drives;

  final StreamController<List<RemovableVolume>> _changes =
      StreamController<List<RemovableVolume>>.broadcast();

  @override
  Stream<List<RemovableVolume>> get volumes => _changes.stream;

  @override
  List<RemovableVolume> get current => [
    for (final drive in drives) ...drive.current,
  ];

  @override
  Future<List<String>> listAudioFiles(
    int generation, {
    required Set<String> extensions,
  }) async => [
    for (final drive in drives)
      ...await drive.listAudioFiles(generation, extensions: extensions),
  ];

  @override
  Stream<DriveExportProgress> get exports => const Stream.empty();

  /// Reports a change to listeners.
  void announce() => _changes.add(current);

  /// Closes every change stream.
  Future<void> close() async {
    await _changes.close();
    for (final drive in drives) {
      await drive.close();
    }
  }

  @override
  Future<StorageVolume?> space(StorageDestination destination) async =>
      switch (destination) {
        RemovableDestination(:final generation) =>
          await drives
              .firstWhere((d) => d.generation == generation)
              .space(destination),
        InternalDestination() => null,
      };

  @override
  HeldLease acquire(
    StorageDestination destination,
    WritePurpose purpose, {
    String? item,
  }) => drives
      .firstWhere(
        (d) => destination == StorageDestination.removable(d.generation),
      )
      .acquire(destination, purpose, item: item);

  @override
  Future<String> exportToDrive(
    DriveExportPlan plan, {
    required int generation,
    required ConflictPolicy policy,
    required WritePurpose purpose,
    void Function(double fraction)? onProgress,
    bool Function()? cancelled,
    void Function(String step)? onSwapStep,
  }) => drives
      .firstWhere((d) => d.generation == generation)
      .exportToDrive(
        plan,
        generation: generation,
        policy: policy,
        purpose: purpose,
        onProgress: onProgress,
        cancelled: cancelled,
        onSwapStep: onSwapStep,
      );

  /// The repository's own reading of a drive's text files.
  @override
  Future<Map<String, String>> readDriveTexts(
    int generation,
    String folder, {
    required String extension,
  }) => DriveTexts(this).read(generation, folder, extension: extension);

  /// Anything a test does not drive is not part of this fake.
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// The storage of a console with no drive plugged in.
class NoDrive implements StorageRepository {
  @override
  Stream<DriveExportProgress> get exports => const Stream.empty();

  @override
  List<RemovableVolume> get current => const [];

  @override
  Stream<List<RemovableVolume>> get volumes => const Stream.empty();

  /// Anything a test does not drive is not part of this fake.
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}
