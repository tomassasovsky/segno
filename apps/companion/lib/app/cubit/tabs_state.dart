part of 'tabs_cubit.dart';

/// The open tab, and what is wrong with the songs behind the tabs.
class const TabsState({
  /// Null until the one of the last time was read.
  final AppTab? tab,
  final SongsTrouble? trouble,
}) extends Equatable {
  @override
  List<Object?> get props => [tab, trouble];
}

/// What happened to the songs on this device.
sealed class const SongsTrouble() extends Equatable {
  @override
  List<Object?> get props => [];
}

/// They could not be read, and start anew.
final class const SongsUnread() extends SongsTrouble;

/// The last change could not be kept.
final class const SongsUnkept({
  /// Counts them: each is said.
  required final int number,
}) extends SongsTrouble {
  @override
  List<Object?> get props => [number];
}
