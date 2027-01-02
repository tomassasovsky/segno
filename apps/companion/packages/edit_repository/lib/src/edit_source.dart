import 'package:equatable/equatable.dart';

/// The take that an edit is of. Its files are read and never changed.
class EditSource extends Equatable {
  /// Creates an [EditSource].
  const new({required this.takeId, required this.folder});

  /// The take.
  final String takeId;

  /// The folder of its files.
  final String folder;

  @override
  List<Object?> get props => [takeId, folder];
}

/// The files of a take are not all there, or not what they should be.
class EditSourceException implements Exception {
  /// Creates an [EditSourceException] about [takeId].
  const new(this.takeId);

  /// The take.
  final String takeId;

  @override
  String toString() => 'EditSourceException: $takeId';
}

/// The edit of a take could not be read or written on this device.
class EditDocumentException implements Exception {
  /// Creates an [EditDocumentException] about [takeId].
  const new(this.takeId);

  /// The take.
  final String takeId;

  @override
  String toString() => 'EditDocumentException: $takeId';
}
