import 'package:equatable/equatable.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:update_repository/update_repository.dart';

/// An update package found on a USB drive (#1270 Part 8).
class UsbUpdatePackage extends Equatable {
  /// Creates a [UsbUpdatePackage].
  const new({
    required this.generation,
    required this.path,
    required this.sizeBytes,
    this.version,
  });

  /// The package [file] on a drive, with the version its name carries.
  factory fromFile(UpdatePackageFile file) => UsbUpdatePackage(
    generation: file.generation,
    path: file.path,
    sizeBytes: file.sizeBytes,
    version: _versionIn(file.path),
  );

  /// The drive it is on.
  final int generation;

  /// Where it is.
  final String path;

  /// Its size.
  final int sizeBytes;

  /// The version its name carries (`segno-1.1.0.raucb`), or null when the
  /// name does not say. The helper reads the real one from the bundle.
  final Version? version;

  /// Its file name.
  String get name => path.substring(path.lastIndexOf('/') + 1);

  @override
  List<Object?> get props => [generation, path, sizeBytes, version];
}

final _versionInName = RegExp(r'(\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?)\.raucb$');

Version? _versionIn(String path) {
  final match = _versionInName.firstMatch(path);
  if (match == null) return null;
  try {
    return Version.parse(match.group(1)!);
  } on FormatException {
    return null;
  }
}
