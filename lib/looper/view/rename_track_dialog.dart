import 'package:material_ui/material_ui.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/track_rename_result.dart';

/// Asks for a new name for track [channel] (current name [current]) and
/// persists the result through [cubit]. Shared by the Tracks grid and the
/// settings page so the rename UX stays in one place.
///
/// On the console this is the on-screen-keyboard sheet the pen draws in
/// `STAGE / track-rename` — the same sheet every other console rename uses.
/// On desktop a physical keyboard is behind the screen, so the Material
/// dialog stays.
Future<void> showRenameTrackDialog({
  required BuildContext context,
  required TracksCubit cubit,
  required int channel,
  required String current,
}) async {
  final l10n = context.l10n;
  // The KeyboardRename board: the track by number, what renaming leaves
  // alone, and caps locked, since tracks are named in capitals.
  final name = await showConsoleRenameSheet(
    context,
    title: l10n.keyboardRenameTrackTitle(channel + 1),
    hint: l10n.keyboardRenameTrackHint,
    actionLabel: l10n.keyboardRename,
    capsLock: true,
    current: current,
    fieldLabel: l10n.tracksRenameSheetTitle,
    // A name that could not be saved keeps the sheet open, saying so. One
    // dropped for another session's names just closes it: the track it was
    // for is gone.
    onSave: (name) async {
      var result = TrackRenameResult.dropped;
      await cubit.rename(channel, name, onResult: (value) => result = value);
      return result == TrackRenameResult.failed
          ? l10n.routingNameSaveFailed
          : null;
    },
  );
  if (name == null) cubit.cancelRename();
}
