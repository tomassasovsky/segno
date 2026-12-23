import 'dart:io';

import 'package:storage_repository/src/drive_export.dart';
import 'package:storage_repository/src/models/conflict_policy.dart';
import 'package:storage_repository/src/models/storage_failure.dart';
import 'package:storage_repository/src/storage_repository.dart';
import 'package:storage_repository/src/write_lease.dart';

/// Small text files in one folder of a drive: what the Library's My sounds
/// card reads and writes (`Segno/Sounds/<name>.json`).
///
/// A write stages the texts in a temporary directory and sends them through
/// [StorageRepository.exportToDrive], so it takes the same lease, refuses the
/// same way and replaces all or nothing like every other export.
class DriveTexts {
  /// Creates the reader and writer over [_storage]. A write stages its
  /// files under [stagingRoot], the system's temporary directory unless
  /// given.
  new(this._storage, {Directory? stagingRoot})
    : _stagingRoot = stagingRoot ?? Directory.systemTemp;

  final StorageRepository _storage;

  final Directory _stagingRoot;

  /// The files in [folder] on the readable drive [generation] whose names end
  /// in [extension], by their name without it. A drive that is gone, a
  /// folder that does not exist and a file that cannot be read give nothing.
  /// A name may start with a dot (a sound called `.Lofi`); an export's own
  /// staging entries and the `._` files macOS leaves beside each file are
  /// skipped.
  Future<Map<String, String>> read(
    int generation,
    String folder, {
    required String extension,
  }) async {
    final mount = _storage.current
        .where((v) => v.generation == generation && v.readable)
        .firstOrNull
        ?.mountPoint;
    if (mount == null) return const {};
    final List<FileSystemEntity> entries;
    try {
      entries = await Directory('$mount/$folder')
          .list(followLinks: false)
          .toList();
    } on FileSystemException {
      return const {};
    }
    final found = <String, String>{};
    for (final entity in entries) {
      final name = entity.uri.pathSegments.last;
      if (entity is! File ||
          name.startsWith(StorageRepository.exportStagingPrefix) ||
          name.startsWith('._') ||
          !name.toLowerCase().endsWith(extension)) {
        continue;
      }
      // A file that cannot be read, or is not text, is left out.
      try {
        found[name.substring(0, name.length - extension.length)] = await entity
            .readAsString();
      } on Object {
        continue;
      }
    }
    return found;
  }

  /// Writes [texts], each under its name with [extension], into [folder] on
  /// drive [generation], replacing files of the same names. Throws what
  /// [StorageRepository.exportToDrive] throws, and a [StorageFailure] when
  /// the texts cannot be staged.
  Future<void> write(
    int generation,
    String folder,
    Map<String, String> texts, {
    required String extension,
  }) async {
    if (texts.isEmpty) return;
    Directory? stage;
    try {
      final files = <DriveExportFile>[];
      try {
        final into = stage = await _stagingRoot.createTemp('segno-texts-');
        var i = 0;
        for (final MapEntry(:key, :value) in texts.entries) {
          final source = File('${into.path}/${i++}$extension');
          await source.writeAsString(value, flush: true);
          files.add(DriveExportFile(source.path, '$key$extension'));
        }
      } on FileSystemException catch (e) {
        throw StorageFailure.io(e.message);
      }
      await _storage.exportToDrive(
        // The plan's name keeps no slash: the export stages and sets aside
        // its entries as `.segno-export-<name>` beside them, where recovery
        // after a pulled drive looks for them.
        DriveExportPlan(
          name: folder.split('/').last,
          folder: folder,
          files: files,
        ),
        generation: generation,
        policy: ConflictPolicy.replace,
        purpose: WritePurpose.copy,
      );
    } finally {
      await stage?.delete(recursive: true).catchError((Object _) => stage!);
    }
  }
}
