import 'package:meta/meta.dart';

/// How an image that was not recorded at the device's rate stands in its loop.
@immutable
class RecordedRate {
  /// Creates a [RecordedRate].
  const new(this.hz, {required this.length});

  /// The rate it was recorded at.
  final int hz;

  /// The frames of the device's rate it stands for.
  final int length;

  @override
  bool operator ==(Object other) =>
      other is RecordedRate && other.hz == hz && other.length == length;

  @override
  int get hashCode => Object.hash(hz, length);

  @override
  String toString() => 'RecordedRate($hz Hz, length: $length)';
}
