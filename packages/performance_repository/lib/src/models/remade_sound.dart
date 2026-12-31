import 'package:equatable/equatable.dart';

/// How far the console is with a [RemadeSound].
enum RemadeSoundState {
  /// It is in the queue: another one is made first, or a take is being
  /// recorded, finalized or rendered.
  waiting,

  /// It is being made: the first [RemadeSound.frames] can be read.
  making,

  /// It is whole.
  ready,

  /// It could not be made. It is tried again when it is asked for later.
  failed,

  /// The disk has no room for it beside what a recording needs. It is tried
  /// again when it is asked for later.
  noRoom,
}

/// A track of a take, made again with other pedals (SEG-349), as far as it is.
class RemadeSound extends Equatable {
  /// Creates a [RemadeSound].
  const new({
    required this.state,
    required this.total,
    this.frames = 0,
    this.file,
  });

  /// The bytes of [file] before its samples.
  static const int headerBytes = 44;

  /// The bytes of a frame of it: stereo, 32-bit float, little endian.
  static const int frameBytes = 8;

  /// How far it is.
  final RemadeSoundState state;

  /// How many frames can be read from [file].
  final int frames;

  /// How many frames it has when it is whole.
  final int total;

  /// The path of the file that has the first [frames] now, or null while there
  /// is none. Its samples start at [headerBytes].
  ///
  /// The file gets another name when it is whole, so this one can be gone a
  /// moment after it was told. A reader that does not find it asks again, and
  /// gets the new one.
  final String? file;

  @override
  List<Object?> get props => [state, frames, total, file];
}
