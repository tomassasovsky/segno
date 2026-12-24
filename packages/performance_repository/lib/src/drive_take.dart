import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:segno_engine/segno_engine.dart' show StorageIo;

/// A USB drive a take is recorded to, or that came back holding one.
@immutable
class RecordingDrive {
  /// Creates a [RecordingDrive].
  const new({
    required this.fingerprint,
    required this.label,
    required this.mountPoint,
  });

  /// What tells this drive from every other: its serial and filesystem id.
  final String fingerprint;

  /// The label the player gave it, for the log.
  final String label;

  /// Where it is mounted now.
  final String mountPoint;
}

/// What Internal remembers of a take recorded to a USB drive, from its arm
/// until it is finalized there (SEG-58): `.takes/<take id>/` under the
/// exports root, holding `drive.json` (which drive, and where on it) and the
/// engine's copy of the take's checkpoints. While it exists the take is not
/// finished, and only the drive it names can finish it.
@immutable
class DriveTake {
  const new _({
    required this.directory,
    required this.takeId,
    required this.fingerprint,
    required this.path,
  });

  /// The directory under the exports root that holds every [DriveTake].
  /// Hidden, so nothing lists it as a take.
  static const String folder = '.takes';

  static const String _fileName = 'drive.json';

  /// Its directory on Internal.
  final String directory;

  /// The take's id, 32 lower-case hex digits.
  final String takeId;

  /// The [RecordingDrive.fingerprint] of the drive it is on.
  final String fingerprint;

  /// The take's directory, relative to that drive's mount point.
  final String path;

  /// Remembers the take [takeId] recorded to [take] on [drive], durably.
  static DriveTake create(
    String exportsRoot, {
    required String takeId,
    required RecordingDrive drive,
    required String take,
    required StorageIo io,
  }) {
    final out = DriveTake._(
      directory: '$exportsRoot/$folder/$takeId',
      takeId: takeId,
      fingerprint: drive.fingerprint,
      path: take.substring(drive.mountPoint.length + 1),
    );
    Directory(out.directory).createSync(recursive: true);
    File('${out.directory}/$_fileName').writeAsStringSync(
      jsonEncode({
        'fingerprint': out.fingerprint,
        'label': drive.label,
        'path': out.path,
      }),
      flush: true,
    );
    io
      ..syncDirectory(out.directory)
      ..syncDirectory('$exportsRoot/$folder')
      ..syncDirectory(exportsRoot);
    return out;
  }

  /// Every take still to be finished on the drive [fingerprint]. One whose
  /// file does not read, or names a path outside its drive, is left out.
  static List<DriveTake> on(String exportsRoot, String fingerprint) {
    final root = Directory('$exportsRoot/$folder');
    if (fingerprint.isEmpty || !root.existsSync()) return const [];
    final out = <DriveTake>[];
    for (final entity in root.listSync().whereType<Directory>()) {
      try {
        final json = jsonDecode(
          File('${entity.path}/$_fileName').readAsStringSync(),
        );
        if (json
            case {'fingerprint': final String on, 'path': final String path}
            when on == fingerprint && !path.split('/').any(_leavesDrive)) {
          out.add(
            DriveTake._(
              directory: entity.path,
              takeId: entity.path.split(RegExp(r'[/\\]')).last,
              fingerprint: on,
              path: path,
            ),
          );
        }
      } on Exception {
        continue;
      }
    }
    return out..sort((a, b) => a.path.compareTo(b.path));
  }

  static bool _leavesDrive(String segment) =>
      segment.isEmpty || segment == '.' || segment == '..';

  /// Forgets it: the take is finished on its drive. The recording itself is
  /// not here and is not touched.
  void forget() {
    try {
      Directory(directory).deleteSync(recursive: true);
    } on FileSystemException {
      return; // forgotten when its drive is next seen
    }
  }
}
