part of 'library_loop_cubit.dart';

/// Where `Use in loop` is.
sealed class LibraryLoopState extends Equatable {
  /// Creates a [LibraryLoopState].
  const new();

  /// Whether the file [item] is being loaded, so nothing else may change it.
  bool holds(String item) => false;

  /// The label of the drive that was pulled before its file was copied, empty
  /// when it has none; null when none was. Its file left the list with it, so
  /// this is for whichever file is selected.
  String? get lostDrive => null;

  @override
  List<Object?> get props => [];
}

/// Nothing to say.
final class LibraryLoopIdle extends LibraryLoopState {
  /// Creates the idle state.
  const new();
}

/// The file [key], called [name], is being loaded into [track].
final class LibraryLoopLoading extends LibraryLoopState {
  /// Creates the loading state.
  const new(
    this.key, {
    required this.track,
    required this.name,
    this.drive,
    this.fraction = 0,
    this.cancelling = false,
  });

  /// The item's key.
  final String key;

  /// The track's channel.
  final int track;

  /// The item's name.
  final String name;

  /// The label of the drive the file is being copied from first, empty when
  /// it has none; null once it is on the console.
  final String? drive;

  /// The share of the copy or of the load done, 0 to 1.
  final double fraction;

  /// Whether the player cancelled it, and it is about to stop.
  final bool cancelling;

  /// A copy further on, or cancelled.
  LibraryLoopLoading copyWith({double? fraction, bool? cancelling}) =>
      LibraryLoopLoading(
        key,
        track: track,
        name: name,
        drive: drive,
        fraction: fraction ?? this.fraction,
        cancelling: cancelling ?? this.cancelling,
      );

  /// The load itself, once the file was copied from its [drive].
  LibraryLoopLoading copied() =>
      LibraryLoopLoading(key, track: track, name: name, cancelling: cancelling);

  @override
  bool holds(String item) => item == key;

  @override
  List<Object?> get props => [key, track, name, drive, fraction, cancelling];
}

/// The file [key] is on [track], stopped.
final class LibraryLoopLoaded extends LibraryLoopState {
  /// Creates the loaded state.
  const new(this.key, {required this.track});

  /// The item's key.
  final String key;

  /// The track's channel.
  final int track;

  @override
  List<Object?> get props => [key, track];
}

/// The file [key] did not load, and nothing changed.
final class LibraryLoopFailed extends LibraryLoopState {
  /// Creates the failed state.
  const new(
    this.key, {
    required this.track,
    this.trackTaken = false,
    this.noSpace = false,
    this.lostDrive,
  });

  /// The item's key.
  final String key;

  /// The track's channel.
  final int track;

  /// Whether [track] got other audio before the file was ready.
  final bool trackTaken;

  /// Whether the console had no space for the copy of a drive's file.
  final bool noSpace;

  @override
  final String? lostDrive;

  @override
  List<Object?> get props => [key, track, trackTaken, noSpace, lostDrive];
}
