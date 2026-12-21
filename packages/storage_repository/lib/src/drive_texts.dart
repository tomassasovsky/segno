import 'dart:io';

import 'package:storage_repository/src/drive_export.dart';
import 'package:storage_repository/src/models/conflict_policy.dart';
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
          name.startsWith('.') ||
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
  /// [StorageRepository.exportToDrive] throws.
  Future<void> write(
    int generation,
    String folder,
    Map<String, String> texts, {
    required String extension,
  }) async {
    if (texts.isEmpty) return;
    final stage = await Directory.systemTemp.createTemp('segno-texts-');
    try {
      final files = <DriveExportFile>[];
      var i = 0;
      for (final MapEntry(:key, :value) in texts.entries) {
        final source = File('${stage.path}/${i++}$extension');
        await source.writeAsString(value, flush: true);
        files.add(DriveExportFile(source.path, '$key$extension'));
      }
      await _storage.exportToDrive(
        DriveExportPlan(name: folder, folder: folder, files: files),
        generation: generation,
        policy: ConflictPolicy.replace,
        purpose: WritePurpose.copy,
      );
    } finally {
      await stage.delete(recursive: true);
    }
  }
}
