part of 'library_backing_cubit.dart';

/// Where `Use as backing` is.
sealed class LibraryBackingState extends Equatable {
  /// Creates a [LibraryBackingState].
  const new();

  /// Whether the file [item] is being added, so nothing else may change it.
  bool holds(String item) => false;

  @override
  List<Object?> get props => [];
}

/// Nothing to say.
final class LibraryBackingIdle extends LibraryBackingState {
  /// Creates the idle state.
  const new();
}

/// The file [key], called [name], is being copied and loaded.
final class LibraryBackingRunning extends LibraryBackingState {
  /// Creates the running state.
  const new(this.key, {required this.name});

  /// The item's key.
  final String key;

  /// The item's name.
  final String name;

  @override
  bool holds(String item) => item == key;

  @override
  List<Object?> get props => [key, name];
}

/// The file [key] is one of the session's backing files.
final class LibraryBackingDone extends LibraryBackingState {
  /// Creates the done state.
  const new(this.key, {required this.loaded});

  /// The item's key.
  final String key;

  /// Whether it is loaded; false when something else took the player.
  final bool loaded;

  @override
  List<Object?> get props => [key, loaded];
}

/// The file [key] could not be used, or was only [added].
final class LibraryBackingFailed extends LibraryBackingState {
  /// Creates the failed state.
  const new(this.key, this.reason, {this.added = false});

  /// The item's key.
  final String key;

  /// Why.
  final BackingFailureReason reason;

  /// Whether it is in the session's backing files all the same, not loaded.
  final bool added;

  @override
  List<Object?> get props => [key, reason, added];
}
