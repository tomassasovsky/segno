import 'package:segno_engine/segno_engine.dart' show EnginePerformanceCapture;
import 'package:storage_repository/src/models/storage_volume.dart';

/// The total and free bytes of the volume holding a path, as [engine]'s
/// `statvfs` reads them (no subprocess, #806), or `null` where the platform
/// cannot answer. The composition root hands this one reading to the
/// repository and to the console facts client.
StorageVolume? Function(String path) engineVolumeSpace(
  EnginePerformanceCapture engine,
) => (path) {
  final space = engine.volumeSpace(path);
  return space == null
      ? null
      : (totalBytes: space.totalBytes, freeBytes: space.freeBytes);
};
