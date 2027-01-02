import 'package:backing_repository/backing_repository.dart';
import 'package:clock/clock.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:storage_repository/storage_repository.dart';

/// Copies [item] off its drive into the console and keeps it in [files], as a
/// file brought in now.
///
/// Null once [cancelled] says to stop, with nothing kept. Throws a
/// [StorageFailure] when the copy fails, as when the drive is pulled, and a
/// [BackingFailure] when the file does not play; neither keeps anything.
Future<BackingAsset?> keepDriveAudio(
  LibraryDriveAudio item, {
  required StorageRepository storage,
  required BackingAssetStore files,
  void Function(double fraction)? onProgress,
  bool Function()? cancelled,
}) async {
  final String staged;
  try {
    staged = await storage.copyAudioFile(
      generation: item.generation,
      sourcePath: item.path,
      stagingDirectory: await files.staging(),
      onProgress: onProgress,
      cancelled: cancelled,
    );
  } on DriveExportCancelled {
    return null;
  }
  return await files.keep(
    staged,
    name: item.name,
    importedAt: clock.now(),
    cancelled: cancelled,
  );
}
