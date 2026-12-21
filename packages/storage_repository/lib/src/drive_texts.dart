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
  /// Creates the reader and writer over [_storage].
  const new(this._storage);

  final StorageRepository _storage;

  /// The files in [folder] on the readable drive [generation] whose names end
  /// in [extension], by their name without it. A drive that is gone, a
  /// folder that does not exist and a file that cannot be read give nothing.
  /// A name may start with a dot (a sound called `.Lofi`); an export's own
  /// staging entries and the `._` files macOS leaves beside each file are
  /// skipped.
  Map<String, String> read(
    int generation,
    String folder, {
    required String extension,
  }) {
    final mount = _storage.current
        .where((v) => v.generation == generation && v.readable)
        .firstOrNull
        ?.mountPoint;
    if (mount == null) return const {};
    final List<FileSystemEntity> entries;
    try {
      entries = Directory('$mount/$folder').listSync(followLinks: false);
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
      try {
        found[name.substring(0, name.length - extension.length)] = entity
            .readAsStringSync();
      } on FileSystemException {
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
    final Directory stage;
    try {
      stage = await Directory.systemTemp.createTemp('segno-texts-');
    } on FileSystemException catch (e) {
      throw StorageFailure.io(e.message);
    }
    try {
      final files = <DriveExportFile>[];
      var i = 0;
      for (final MapEntry(:key, :value) in texts.entries) {
        final source = File('${stage.path}/${i++}$extension');
        try {
          await source.writeAsString(value, flush: true);
        } on FileSystemException catch (e) {
          throw StorageFailure.io(e.message);
        }
        files.add(DriveExportFile(source.path, '$key$extension'));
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
      await stage.delete(recursive: true).catchError((Object _) => stage);
    }
  }
}
