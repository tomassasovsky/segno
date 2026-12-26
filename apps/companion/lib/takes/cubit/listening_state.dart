part of 'listening_cubit.dart';

/// What is seen and heard of the open take.
class const ListeningState({
  /// Its picture, 0 to 255 each, or null while there is none.
  final Uint8List? picture,

  /// What the picture waits for. Null while it is asked for.
  final PictureWait? pictureWait,

  /// How many bytes come before it can be heard, or null when nobody knows.
  final int? bytes,

  /// Whether it plays as soon as it is here.
  final bool isAwaited = false,
  final bool isPlaying = false,

  /// Where it is in what is heard of the take.
  final Duration position = Duration.zero,

  /// Whether the last try to play it failed.
  final bool isUnplayable = false,
}) extends Equatable {
  /// Whether the button stops it.
  bool get isOn => isPlaying || isAwaited;

  ListeningState _with({
    Uint8List? picture,
    PictureWait? Function()? pictureWait,
    int? bytes,
    bool? isAwaited,
    bool? isPlaying,
    Duration? position,
    bool? isUnplayable,
  }) => ListeningState(
    picture: picture ?? this.picture,
    pictureWait: pictureWait == null ? this.pictureWait : pictureWait(),
    bytes: bytes ?? this.bytes,
    isAwaited: isAwaited ?? this.isAwaited,
    isPlaying: isPlaying ?? this.isPlaying,
    position: position ?? this.position,
    isUnplayable: isUnplayable ?? this.isUnplayable,
  );

  @override
  List<Object?> get props => [
    picture,
    pictureWait,
    bytes,
    isAwaited,
    isPlaying,
    position,
    isUnplayable,
  ];
}

/// Why the console gives no picture now.
enum PictureWait {
  /// It is not there.
  console,

  /// It records a take.
  recording,

  /// It plays.
  playing,
}
