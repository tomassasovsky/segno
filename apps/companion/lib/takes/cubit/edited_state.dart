part of 'edited_cubit.dart';

/// The edit of the open take, and what is heard of it.
class const EditedState({
  /// Null when there is none, or its files are not here.
  final TakeEdit? edit,

  /// Whether the player looks at it, and not at the take as it was played.
  final bool isChosen = true,

  /// The pictures of the tracks that sound without their pedals somewhere.
  final Map<int, EditPicture> dry = const {},
  final bool isPlaying = false,

  /// Where it is.
  final Duration position = Duration.zero,

  /// What went wrong last.
  final EditedTrouble? trouble,
}) extends Equatable {
  /// The edit when it shows.
  TakeEdit? get shown => isChosen ? edit : null;

  EditedState _with({
    TakeEdit? edit,
    bool? isChosen,
    Map<int, EditPicture>? dry,
    bool? isPlaying,
    Duration? position,
    EditedTrouble? Function()? trouble,
  }) => EditedState(
    edit: edit ?? this.edit,
    isChosen: isChosen ?? this.isChosen,
    dry: dry ?? this.dry,
    isPlaying: isPlaying ?? this.isPlaying,
    position: position ?? this.position,
    trouble: trouble == null ? this.trouble : trouble(),
  );

  @override
  List<Object?> get props => [
    edit,
    isChosen,
    dry,
    isPlaying,
    position,
    trouble,
  ];
}

enum EditedTrouble {
  /// The saved edit could not be read, and there is none any more.
  unread,

  /// The last change could not be saved.
  unkept,

  /// It cannot play without a file.
  noFile,
}
