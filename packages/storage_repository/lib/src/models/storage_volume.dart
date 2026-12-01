import 'package:meta/meta.dart';

/// Total and free bytes of a volume the Storage page and the recorder can fill.
///
/// Free is the filesystem's available figure, not total minus used. Total is
/// the whole volume.
@immutable
class StorageVolume {
  /// Creates a [StorageVolume].
  const new({required this.totalBytes, required this.freeBytes});

  /// The volume's size.
  final int totalBytes;

  /// What is still available on it.
  final int freeBytes;

  @override
  bool operator ==(Object other) =>
      other is StorageVolume &&
      other.totalBytes == totalBytes &&
      other.freeBytes == freeBytes;

  @override
  int get hashCode => Object.hash(totalBytes, freeBytes);

  @override
  String toString() =>
      'StorageVolume(totalBytes: $totalBytes, freeBytes: $freeBytes)';
}
