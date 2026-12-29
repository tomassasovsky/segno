import 'dart:async';
import 'dart:io';

import 'package:segno_engine/segno_engine.dart' as engine show StorageIo;
import 'package:storage_repository/src/models/conflict_policy.dart';
import 'package:storage_repository/src/models/storage_destination.dart';
import 'package:storage_repository/src/models/storage_failure.dart';
import 'package:storage_repository/src/storage_repository.dart';
import 'package:storage_repository/src/write_lease.dart';

/// One file of an export: the internal [source] and its path inside the
/// export, where `{name}` stands for the export's name (which `Keep both`
/// suffixes).
class DriveExportFile {
  /// Creates an [DriveExportFile].
  const new(this.source, this.target);

  /// The file on internal storage.
  final String source;

  /// Its path under the export's folder (loose files) or directory (a
  /// package), with `{name}` for the export's name.
  final String target;
}

/// What one export writes: [files] under [folder] on the drive, either side
/// by side ([package] false) or inside one directory named [name] ([package]
/// true).
class DriveExportPlan {
  /// Creates an [DriveExportPlan].
  const new({
    required this.name,
    required this.folder,
    required this.files,
    this.package = false,
    this.folders = const [],
    this.earlier,
    this.title,
  });

  /// What the player calls the export, for [StorageRepository.exports]:
  /// a session's name. An export with none is not reported there.
  final String? title;

  /// The export's name; `Keep both` makes it `<name> (2)`, `<name> (3)`...
  final String name;

  /// The folder on the drive, under its root.
  final String folder;

  /// The files, in copy order.
  final List<DriveExportFile> files;

  /// Whether the files go into one directory named [name].
  final bool package;

  /// Empty directories a [package] holds besides its [files], by their path
  /// inside it: a Live Project's `Ableton Project Info` (#1837).
  final List<String> folders;

  /// Entries in [folder] that an earlier export under [name] left and that
  /// `Replace` takes away with the ones it overwrites: a recording exported
  /// before as three parts leaves no `Part 003` beside a new two-part
  /// export. Null when nothing but the targets themselves is replaced.
  final RegExp? earlier;
}

/// How far one export to a drive has gone (SEG-230): reported on
/// [StorageRepository.exports] as [StorageRepository.exportToDrive] tells its
/// `onProgress`, and once more when it ends, however it ends.
class DriveExportProgress {
  /// Creates a [DriveExportProgress].
  const new({
    required this.title,
    required this.purpose,
    required this.fraction,
    this.ended = false,
  });

  /// The plan's [DriveExportPlan.title].
  final String title;

  /// What the write is for.
  final WritePurpose purpose;

  /// The share of its bytes copied, from 0 to 1.
  final double fraction;

  /// Whether it is over: placed, cancelled or failed.
  final bool ended;
}

/// An export the player cancelled; whatever it had placed is removed.
class DriveExportCancelled implements Exception {
  /// Creates an [DriveExportCancelled].
  const new();

  @override
  String toString() => 'the export was cancelled';
}

/// Runs the Library's exports and backups to a removable drive (#1178 Part
/// 7, #1177): every byte goes through the repository's `copyFile` (`.part`,
/// fsync, rename, volume sync), under a write lease that names what the
/// write is for, after a check of every file against
/// the largest file the drive's filesystem holds and a space check against
/// the export's total. The volume is synced once more after the swap, so a
/// finished export is on the device and the drive may be pulled without
/// Eject (#1797).
///
/// An export is all or nothing on the drive, whatever stops it:
/// - Every file is first copied into a hidden staging directory named after
///   the export (`<folder>/.segno-export-<name>/`).
/// - Then a short swap puts it in place: what the export replaces (the
///   targets already there under `Replace`, and the [DriveExportPlan.earlier]
///   files of an earlier export) moves into an aside directory
///   (`.segno-export-<name>.old/`) beside a list of the targets, every staged
///   entry is renamed into place, the list is removed (the commit point), and
///   only then is the aside deleted.
/// - A failure before the commit point puts everything back at once. A cut
///   (power, unplug) leaves the aside with its list, and the next export into
///   that folder puts it back first ([recoverFolder]): the drive returns to
///   what it held before the interrupted export, never a mixture.
///
/// With [ConflictPolicy.ask] a name already taken is reported
/// ([NameConflict]) before anything is written. `Keep both` picks the first
/// free `<name> (n)` for every file at once, so a multi-part recording keeps
/// one name across its parts. Internal storage is only ever read.
///
/// It runs on the repository's own calls (`withWriteLease`, `copyFile`,
/// `checkFileSizes`, `space`, `syncVolume`), so `StorageRepository` and the
/// testing `FakeDrive` both answer `exportToDrive` with it. Its directory
/// work (staging, swap, roll-back, recovery) goes through [_io], the storage
/// client. The package's main library does not export it.
class DriveExport {
  /// An export through [_storage]'s calls and [_io]'s directory calls.
  const new(this._storage, this._io);

  final StorageRepository _storage;
  final engine.StorageIo _io;

  /// The prefix of every hidden entry an export keeps in a folder: its
  /// staging directory `<prefix><name>` and its aside `<prefix><name>.old`.
  static const String stagingPrefix = StorageRepository.exportStagingPrefix;

  /// The list of an aside's targets, whose presence marks a swap that has
  /// not reached its commit point.
  static const String targetsName = '.targets';

  /// The last export into each folder, by its absolute path, across every
  /// repository. Exports into one folder run one after the other: each starts
  /// with [recoverFolder], which removes every staging directory and aside
  /// it finds there, so one running beside another (a backup and a mixdown
  /// export both write `Segno/Sessions`) would delete the other's work.
  static final Map<String, Future<void>> _folderTurns = {};

  /// Runs `StorageRepository.exportToDrive`; see there. [onSwapStep] is
  /// called at each step of the swap.
  Future<String> run(
    DriveExportPlan plan, {
    required int generation,
    required ConflictPolicy policy,
    required WritePurpose purpose,
    void Function(double fraction)? onProgress,
    bool Function()? cancelled,
    void Function(String step)? onSwapStep,
  }) {
    final destination = StorageDestination.removable(generation);
    return _storage.withWriteLease(
      destination,
      purpose,
      (mount) => _inTurn(
        '$mount/${plan.folder}',
        () => _export(
          plan,
          destination: destination,
          mount: mount,
          policy: policy,
          onProgress: onProgress,
          cancelled: cancelled,
          onSwapStep: onSwapStep,
        ),
      ),
    );
  }

  /// Runs [body] once every export into [folder] started before it ended.
  static Future<T> _inTurn<T>(String folder, Future<T> Function() body) async {
    final previous = _folderTurns[folder];
    final turn = Completer<void>();
    _folderTurns[folder] = turn.future;
    try {
      await previous;
      return await body();
    } finally {
      turn.complete();
      if (identical(_folderTurns[folder], turn.future)) {
        unawaited(_folderTurns.remove(folder));
      }
    }
  }

  /// [run]'s work, in its folder's turn, under the lease on [mount].
  Future<String> _export(
    DriveExportPlan plan, {
    required StorageDestination destination,
    required String mount,
    required ConflictPolicy policy,
    void Function(double fraction)? onProgress,
    bool Function()? cancelled,
    void Function(String step)? onSwapStep,
  }) async {
    final sizes = [for (final f in plan.files) _sizeOf(f.source)];
    // Before anything touches the drive: a file its filesystem cannot hold
    // (4 GiB or more on FAT32) refuses the whole export (#1794).
    _storage.checkFileSizes(destination, sizes);
    final folder = '$mount/${plan.folder}';
    _guardIo(() => recoverFolder(folder));
    final total = sizes.fold<int>(0, (a, b) => a + b);
    final room = await _storage.space(destination);
    if (room != null && room.freeBytes < total) {
      throw const StorageFailure.full();
    }
    final name = _nameFor(plan, mount, policy);
    final entries = plan.package
        ? [name]
        : [for (final f in plan.files) f.target.replaceAll('{name}', name)];
    final staging = '${plan.folder}/$stagingPrefix$name';
    final stagingDir = '$mount/$staging';
    var done = 0;
    var percent = 0;
    try {
      if (_isDirectory(stagingDir)) _io.deleteEntry(stagingDir);
      for (var i = 0; i < plan.files.length; i++) {
        if (cancelled?.call() ?? false) throw const DriveExportCancelled();
        final target = plan.files[i].target.replaceAll('{name}', name);
        await _storage.copyFile(
          plan.files[i].source,
          destination,
          plan.package ? '$staging/$name/$target' : '$staging/$target',
          onConflict: ConflictPolicy.replace,
          cancelled: cancelled,
          onWritten: (bytes) {
            if (total == 0) return;
            final fraction = (done + bytes) / total;
            final now = (fraction * 100).floor();
            if (now <= percent) return;
            percent = now;
            onProgress?.call(fraction);
          },
        );
        done += sizes[i];
        percent = total == 0 ? 100 : done * 100 ~/ total;
        onProgress?.call(total == 0 ? 1 : done / total);
      }
      if (plan.package) {
        for (final f in plan.folders) {
          _io.createDirectory('$mount/$staging/$name/$f');
        }
      }
      if (cancelled?.call() ?? false) throw const DriveExportCancelled();
      _swap(
        folder: folder,
        name: name,
        entries: entries,
        earlier: policy == ConflictPolicy.replace ? plan.earlier : null,
        onStep: onSwapStep,
      );
      // The swap's renames and its clean-up are plain filesystem calls:
      // the volume is synced before the export is reported, as each copy
      // syncs it after its own rename. A directory sync would not do: on
      // vfat a renamed file's new entry reads size 0 until its inode is
      // written back, and a stick pulled before that keeps the 0 (#1797).
      await _storage.syncVolume(destination);
    } on FileSystemException catch (e) {
      _bestEffort(() => _io.deleteEntry(stagingDir));
      throw StorageFailure.io(e.osError?.message ?? e.message);
    } on Object {
      _bestEffort(() => _io.deleteEntry(stagingDir));
      rethrow;
    }
    return '${plan.folder}/${entries.first}';
  }

  /// The name the export takes: its own under `ask` (refused with
  /// [NameConflict] when taken) and `replace`, and the first free
  /// `<name> (n)` across every target under `keepBoth`.
  String _nameFor(DriveExportPlan plan, String mount, ConflictPolicy policy) {
    String? takenAt(String name) {
      for (final target in StorageRepository.targetsOf(plan, name)) {
        if (_io.typeOf('$mount/$target') != FileSystemEntityType.notFound) {
          return '$mount/$target';
        }
      }
      return null;
    }

    switch (policy) {
      case ConflictPolicy.replace:
        return plan.name;
      case ConflictPolicy.ask:
        if (takenAt(plan.name) case final existing?) {
          throw NameConflict(existing);
        }
        return plan.name;
      case ConflictPolicy.keepBoth:
        if (takenAt(plan.name) == null) return plan.name;
        for (var n = 2; ; n++) {
          final candidate = '${plan.name} ($n)';
          if (takenAt(candidate) == null) return candidate;
        }
    }
  }

  /// Puts the staged [entries] of the export [name] in place in [folder].
  /// What they replace, and the entries [earlier] matches, move aside first
  /// and are deleted only after the commit point. Any failure before it
  /// puts everything back and rethrows.
  void _swap({
    required String folder,
    required String name,
    required List<String> entries,
    RegExp? earlier,
    void Function(String step)? onStep,
  }) {
    final staging = '$folder/$stagingPrefix$name';
    final aside = '$folder/$stagingPrefix$name.old';
    final moving = {
      ...entries,
      if (earlier != null)
        for (final path in _io.listDirectory(folder))
          if (earlier.hasMatch(_lastSegment(path))) _lastSegment(path),
    };
    try {
      if (_isDirectory(aside)) _io.deleteEntry(aside);
      _io
        ..createDirectory(aside)
        ..writeText('$aside/$targetsName', entries.join('\n'));
      for (final entry in moving) {
        final path = '$folder/$entry';
        if (_io.typeOf(path) != FileSystemEntityType.notFound) {
          onStep?.call('aside $entry');
          _renameEntity(path, '$aside/$entry');
        }
      }
      onStep?.call('aside');
      for (final entry in entries) {
        _renameEntity('$staging/$entry', '$folder/$entry');
        onStep?.call('placed $entry');
      }
    } on Object {
      _rollBack(folder: folder, staging: staging, aside: aside);
      rethrow;
    }
    // The commit point: from here the new export stands, whatever happens.
    _io.deleteEntry('$aside/$targetsName');
    onStep?.call('committed');
    _bestEffort(() => _io.deleteEntry(aside));
    _bestEffort(() => _io.deleteEntry(staging));
  }

  /// Returns [folder] to what it held before an export that never reached
  /// its commit point: its placed targets removed, everything set aside
  /// put back, its staging gone.
  void _rollBack({
    required String folder,
    required String staging,
    required String aside,
  }) {
    final list = '$aside/$targetsName';
    final targets = _io.typeOf(list) == FileSystemEntityType.file
        ? _io.readLines(list).where((l) => l.isNotEmpty).toList()
        : const <String>[];
    for (final target in targets) {
      final placed = '$folder/$target';
      final staged = '$staging/$target';
      // Still staged: never placed, so what sits in the folder (if any) is
      // the original, not yet moved aside.
      if (_io.typeOf(staged) != FileSystemEntityType.notFound) {
        continue;
      }
      _deleteEntity(placed);
    }
    if (_isDirectory(aside)) {
      for (final path in _io.listDirectory(aside)) {
        final entry = _lastSegment(path);
        if (entry == targetsName) continue;
        final back = '$folder/$entry';
        if (_io.typeOf(back) == FileSystemEntityType.notFound) {
          _renameEntity(path, back);
        }
      }
      _io.deleteEntry(aside);
    }
    if (_isDirectory(staging)) _io.deleteEntry(staging);
  }

  /// Finishes what an earlier export into [folder] left: a swap cut before
  /// its commit point is put back ([_rollBack]), a swap cut after it only
  /// loses its aside, and a staging directory with no swap is removed.
  /// Runs before every export; an export of this build's predecessor named
  /// its staging `.segno-export`, which goes too.
  void recoverFolder(String folder) {
    if (!_isDirectory(folder)) return;
    for (final path in _io.listDirectory(folder)) {
      final entry = _lastSegment(path);
      if (!_isDirectory(path) || !entry.startsWith(stagingPrefix)) continue;
      if (!entry.endsWith('.old')) continue;
      final staging = '$folder/${entry.substring(0, entry.length - 4)}';
      if (_io.typeOf('$path/$targetsName') == FileSystemEntityType.file) {
        _rollBack(folder: folder, staging: staging, aside: path);
      } else {
        _io.deleteEntry(path);
      }
    }
    for (final path in _io.listDirectory(folder)) {
      final entry = _lastSegment(path);
      if (_isDirectory(path) &&
          (entry.startsWith(stagingPrefix) || entry == '.segno-export')) {
        _io.deleteEntry(path);
      }
    }
  }

  bool _isDirectory(String path) =>
      _io.typeOf(path) == FileSystemEntityType.directory;

  void _renameEntity(String from, String to) {
    if (_io.typeOf(from) == FileSystemEntityType.notFound) {
      throw FileSystemException('nothing to move', from);
    }
    _io.renameEntry(from, to);
  }

  void _deleteEntity(String path) {
    if (_io.typeOf(path) == FileSystemEntityType.notFound) return;
    _io.deleteEntry(path);
  }

  static String _lastSegment(String path) =>
      path.split('/').where((s) => s.isNotEmpty).last;

  int _sizeOf(String path) {
    try {
      return _io.fileLength(path);
    } on FileSystemException {
      return 0;
    }
  }

  /// Runs [body], mapping a refused filesystem call to a typed failure.
  static void _guardIo(void Function() body) {
    try {
      body();
    } on FileSystemException catch (e) {
      throw StorageFailure.io(e.osError?.message ?? e.message);
    }
  }

  /// Cleanup on a drive that may already be gone.
  static void _bestEffort(void Function() body) {
    try {
      body();
    } on FileSystemException {
      // The drive went away or refused; nothing more to do from here.
    }
  }
}
