part of 'takes_cubit.dart';

/// The takes of the console and of this device, and the one that is open.
class const TakesState({
  /// The newest first.
  final List<Take> takes = const [],

  /// Whether the console has said which takes it has, now or before the link
  /// was lost.
  final bool isTold = false,

  /// How the link to the console is.
  final ConsoleLinkStatus link = ConsoleLinkStatus.none,

  /// Whether only the takes with a star show.
  final bool onlyKept = false,

  /// The take that the player opened, as it was when it was last there.
  final Take? open,
}) extends Equatable {
  /// The takes in the list.
  List<Take> get listed => onlyKept
      ? [
          for (final take in takes)
            if (take.isKept) take,
        ]
      : takes;

  /// Whether the console deleted [open], and it was only there.
  bool get isOpenGone =>
      isTold && open != null && takes.every((take) => take.id != open!.id);

  @override
  List<Object?> get props => [takes, isTold, link, onlyKept, open];
}

/// One take, wherever it is.
class const Take({
  required final String id,
  required final String name,

  /// When it was recorded, or null when nobody knows.
  required final DateTime? at,

  /// How long the recording is.
  required final Duration length,

  /// The part of [length] to play, from its start.
  final Duration trimStart = Duration.zero,
  final Duration? trimEnd,

  /// Whether its tracks are ready on the console, or null when the console does
  /// not have the take, or has not said so.
  final StemsStatus? stems,

  /// Whether the console says that it does not have it.
  final bool isOnlyHere = false,

  /// What of it is on this device, or null when nothing is.
  final TakeFiles? here,

  /// Whether it has the player's star.
  final bool isKept = false,

  /// Whether its tracks were made louder or softer.
  final bool isBalanced = false,

  /// Whether there is an edit of it.
  final bool isEdited = false,
}) extends Equatable {
  /// How long it plays.
  Duration get heardLength => (trimEnd ?? length) - trimStart;

  /// Where in the whole take, 0 to 1, [position] of what is heard of it is.
  double placeOf(Duration position) => length == Duration.zero
      ? 0
      : ((trimStart + position).inMicroseconds / length.inMicroseconds).clamp(
          0,
          1,
        );

  /// Whether some of it is cut off.
  bool get isTrimmed => heardLength < length;

  /// Whether every track is on this device, or the console can give them.
  bool get canHaveTracks =>
      here == TakeFiles.everyTrack ||
      !isOnlyHere && (stems == null || stems == StemsStatus.ready);

  @override
  List<Object?> get props => [
    id,
    name,
    at,
    length,
    trimStart,
    trimEnd,
    stems,
    isOnlyHere,
    here,
    isKept,
    isBalanced,
    isEdited,
  ];
}
