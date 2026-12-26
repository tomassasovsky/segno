import 'package:equatable/equatable.dart';
import 'package:takes_repository/src/local_take.dart';

/// The take that comes to this device now. There is one at a time.
class TakeDownload extends Equatable {
  /// Creates a [TakeDownload].
  const new({
    required this.takeId,
    required this.files,
    required this.bytes,
    required this.total,
    this.halt,
  });

  /// The take.
  final String takeId;

  /// Which of its files, or null for the dry stems of one track.
  final TakeFiles? files;

  /// How much is here.
  final int bytes;

  /// How much there is, or 0 until the console said it.
  final int total;

  /// Why nothing comes at the moment, or null while it does.
  final DownloadHalt? halt;

  @override
  List<Object?> get props => [takeId, files, bytes, total, halt];
}

/// Why a download does not go on. It keeps what it has.
enum DownloadHalt {
  /// The console does not answer. It goes on with the next access.
  console,

  /// The console records a take. It goes on by itself after it.
  recording,

  /// This device has no room for the rest.
  space,

  /// The console does not have the take any more.
  gone,
}
