import 'package:companion/l10n/l10n.dart';
import 'package:companion/songs/cubit/songs_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:songs_repository/songs_repository.dart';

/// Says [message] about the change that [songs] has just made, with a way back.
/// It goes at the next change, which is the one that an undo would take back.
void showUndoMessage(
  CompanionToastsState toasts, {
  required String message,
  required SongsCubit songs,
  required AppLocalizations l10n,
}) {
  final book = _undoable(songs.state.book);
  toasts.show(
    message,
    action: l10n.undo,
    onAction: songs.undo,
    until: songs.stream.where((state) => _undoable(state.book) != book),
  );
}

/// [book] without what the console says of its sessions: a new name there is
/// no change to undo.
SongBook _undoable(SongBook book) => book.copyWith(
  songs: [
    for (final song in book.songs)
      if (song.sessionId case final id?) song.linkedTo(id, name: '') else song,
  ],
);
