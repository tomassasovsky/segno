import 'package:companion/l10n/l10n.dart';
import 'package:companion/songs/cubit/songs_cubit.dart';
import 'package:companion_ui/companion_ui.dart';

/// Says [message] about the change that [songs] has just made, with a way back.
/// It goes at the next change, which is the one that an undo would take back.
void showUndoMessage(
  CompanionToastsState toasts, {
  required String message,
  required SongsCubit songs,
  required AppLocalizations l10n,
}) {
  final book = songs.state.book;
  toasts.show(
    message,
    action: l10n.undo,
    onAction: songs.undo,
    until: songs.stream.where((state) => state.book != book),
  );
}
