part of 'edit_cubit.dart';

sealed class const EditState() extends Equatable {
  @override
  List<Object?> get props => [];
}

/// The files of the take are read.
final class const EditOpening() extends EditState;

/// There is nothing to edit.
final class const EditUnavailable(final EditHindrance hindrance)
    extends EditState {
  @override
  List<Object?> get props => [hindrance];
}

enum EditHindrance {
  /// Its tracks are not on this device.
  notHere,

  /// Its files are, but do not say what it is.
  broken,
}

/// The take and what the player makes of it.
final class const EditReady({
  required final String name,
  required final EditHistory history,

  /// What a finger has made of it that is still down. It is no step yet.
  final TakeEdit? held,
  final EditLayout layout = EditLayout.loops,
  final EditPick? pick,

  /// How far a change of the picked square goes.
  final EditScope scope = EditScope.here,
  final bool isPlaying = false,
  final bool isLooping = false,

  /// The column that plays over and over with a click on each beat.
  final int? clicked,

  /// The pictures of the tracks, as they are drawn one after the other.
  final Map<EditPictureKey, TrackPicture> pictures = const {},

  /// The pedals of the tracks.
  final EditPedals pedals = const EditPedals(),

  /// Whether the dock of a track shows its pedals.
  final bool isPedalsOpen = false,

  /// The sound that is on its way from the console.
  final DryFetch? fetch,

  /// The last thing to tell the player.
  final EditNotice? notice,
}) extends EditState {
  TakeEdit get edit => held ?? history.edit;

  /// Whether the take has a loop to lay it out by. Without one it is a single
  /// column, on a line of time.
  bool get hasLoops => edit.columns.any((column) => column.roundLength != null);

  /// What is played over and over: what is picked, or else all of it.
  EditLoop? get loop {
    if (clicked case final column?) {
      return EditLoop(from: column, to: column + 1);
    }
    if (!isLooping) return null;
    switch (pick) {
      case SquarePick(square: (:final column, track: _)):
        return EditLoop(from: column, to: column + 1);
      case PartPick(:final column):
        final part = edit.partAt(column);
        return EditLoop(from: part.from, to: part.to);
      case TrackPick() || null:
        return EditLoop(from: 0, to: edit.columns.length);
    }
  }

  /// The picture that [square] is drawn from, when it is there.
  TrackPicture? pictureOf(EditSquare square) =>
      pictures[(
        track: square.track,
        dry: edit.columns[square.column].cells[square.track].dry,
      )];

  /// Whether nothing was recorded for [square]. As long as its picture is not
  /// there nobody knows, and then it is false.
  bool isBlank(EditSquare square) {
    final column = edit.columns[square.column];
    final from = column.cells[square.track].from;
    return pictureOf(square)?.isSilentIn(from, from + column.length) ?? false;
  }

  /// Whether [square] still sounds through the pedals from before.
  bool isComing(EditSquare square) {
    final coming = pedals.coming[square.track];
    if (coming == null) return false;
    final EditColumn(:cells, :length) = edit.columns[square.column];
    final EditCell(:from, :dry) = cells[square.track];
    final pieces = dry ? coming.unmuted : coming.played;
    final last = (from + length - 1) ~/ edit.pieceFrames;
    return pieces.any(
      (piece) => piece >= from ~/ edit.pieceFrames && piece <= last,
    );
  }

  /// This state with other values. A [held], [pick], [clicked] or [fetch] that
  /// gives null takes it away.
  EditReady copyWith({
    EditHistory? history,
    TakeEdit? Function()? held,
    EditLayout? layout,
    EditPick? Function()? pick,
    EditScope? scope,
    bool? isPlaying,
    bool? isLooping,
    int? Function()? clicked,
    Map<EditPictureKey, TrackPicture>? pictures,
    EditPedals? pedals,
    bool? isPedalsOpen,
    DryFetch? Function()? fetch,
    EditNotice? notice,
  }) => EditReady(
    name: name,
    history: history ?? this.history,
    held: held == null ? this.held : held(),
    layout: layout ?? this.layout,
    pick: pick == null ? this.pick : pick(),
    scope: scope ?? this.scope,
    isPlaying: isPlaying ?? this.isPlaying,
    isLooping: isLooping ?? this.isLooping,
    clicked: clicked == null ? this.clicked : clicked(),
    pictures: pictures ?? this.pictures,
    pedals: pedals ?? this.pedals,
    isPedalsOpen: isPedalsOpen ?? this.isPedalsOpen,
    fetch: fetch == null ? this.fetch : fetch(),
    notice: notice ?? this.notice,
  );

  @override
  List<Object?> get props => [
    name,
    history,
    held,
    layout,
    pick,
    scope,
    isPlaying,
    isLooping,
    clicked,
    pictures,
    pedals,
    isPedalsOpen,
    fetch,
    notice,
  ];
}

/// How the take is shown.
enum EditLayout {
  /// As squares, with a dock for what is picked.
  loops,

  /// As the levels of its tracks.
  mix,
}

/// Which recording of a track: as it was heard, or without its pedals.
typedef EditPictureKey = ({int track, bool dry});

/// What the dock is about.
sealed class const EditPick() extends Equatable;

/// One square, and one of its bars.
final class const SquarePick(final EditSquare square, {final int? bar})
    extends EditPick {
  @override
  List<Object?> get props => [square, bar];
}

/// The part that begins at [column].
final class const PartPick(final int column) extends EditPick {
  @override
  List<Object?> get props => [column];
}

/// A whole track.
final class const TrackPick(final int track) extends EditPick {
  @override
  List<Object?> get props => [track];
}

/// The sound of a track that was muted in the take comes from the console.
class const DryFetch({
  required final int track,

  /// Why nothing comes at the moment.
  final DownloadHalt? halt,
}) extends Equatable {
  @override
  List<Object?> get props => [track, halt];
}

/// Something to tell the player once. Each is another one, also when it says
/// the same as the last.
class EditNotice {
  new(this.kind, {this.track = ''});

  final EditNoticeKind kind;

  /// The name of the track it is about.
  final String track;
}

enum EditNoticeKind {
  /// The saved edit could not be read.
  unread,

  /// The last step could not be saved.
  unkept,

  /// It cannot play without a file.
  noFile,

  /// Nothing was recorded on the track at this square.
  nothingHere,

  /// Nothing was recorded on the track at all.
  nothingPlayed,

  /// It was muted, and its sound is on the console only.
  dryNeedsConsole,

  /// Its sound has to wait for another download.
  dryBusy,

  /// The console does not have its sound.
  dryGone,

  /// This device has no room for its sound.
  drySpace,

  /// The console could not make the sound of its new pedals.
  pedalsFailed,

  /// The console has no room to make it.
  pedalsConsoleSpace,
}
