import 'package:equatable/equatable.dart';

/// What to write of an edit.
enum MixdownKind {
  /// All of it as one file.
  song,

  /// Every track on its own, without its place left and right. Where pedals of
  /// the whole track were heard, its lanes keep their places: those are in the
  /// sound of the pedals.
  everyTrack,
}

/// How far the files of an edit are.
class Mixdown extends Equatable {
  /// Creates a [Mixdown].
  const new({required this.progress, this.files = const []});

  /// How much is done, 0 to 1.
  final double progress;

  /// The paths of the files, once they are whole. The last [Mixdown] has them.
  final List<String> files;

  @override
  List<Object?> get props => [progress, files];
}

/// The files of a mixdown could not be written, most likely for want of room.
class MixdownException implements Exception {
  /// Creates a [MixdownException] about the file at [path].
  const new(this.path);

  /// Where the file was to be.
  final String path;

  @override
  String toString() => 'MixdownException: $path';
}

/// There is already a file of a name that a mixdown would take.
class MixdownExistsException implements Exception {
  /// Creates a [MixdownExistsException] about the file at [path].
  const new(this.path);

  /// Where the file is.
  final String path;

  @override
  String toString() => 'MixdownExistsException: $path';
}
