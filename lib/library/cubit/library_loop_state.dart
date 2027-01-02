part of 'library_loop_cubit.dart';

/// Where `Use in loop` is.
sealed class LibraryLoopState extends Equatable {
  /// Creates a [LibraryLoopState].
  const new();

  /// Whether the file [item] is being loaded, so nothing else may change it.
  bool holds(String item) => false;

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
    this.fraction = 0,
    this.cancelling = false,
  });

  /// The item's key.
  final String key;

  /// The track's channel.
  final int track;

  /// The item's name.
  final String name;

  /// The share done, 0 to 1.
  final double fraction;

  /// Whether the player cancelled it, and it is about to stop.
  final bool cancelling;

  /// A copy further on, or cancelled.
  LibraryLoopLoading copyWith({double? fraction, bool? cancelling}) =>
      LibraryLoopLoading(
        key,
        track: track,
        name: name,
        fraction: fraction ?? this.fraction,
        cancelling: cancelling ?? this.cancelling,
      );

  @override
  bool holds(String item) => item == key;

  @override
  List<Object?> get props => [key, track, name, fraction, cancelling];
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
  const new(this.key, {required this.track, this.trackTaken = false});

  /// The item's key.
  final String key;

  /// The track's channel.
  final int track;

  /// Whether [track] got other audio before the file was ready.
  final bool trackTaken;

  @override
  List<Object?> get props => [key, track, trackTaken];
}
