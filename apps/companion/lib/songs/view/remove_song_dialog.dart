import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Where a song goes from.
enum SongRemoval {
  /// It stays among the others.
  fromSet,

  /// It is deleted.
  forGood,
}

/// Asks whether the song called [name] leaves the set, or goes for good. Null
/// when it stays.
Future<SongRemoval?> askSongRemoval(
  BuildContext context, {
  required String name,
  required bool isInSet,
}) => showCompanionDialog<SongRemoval>(
  context: context,
  builder: (_) => _RemoveSongDialog(name: name, isInSet: isInSet),
);

class const _RemoveSongDialog({
  required final String name,
  required final bool isInSet,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return CompanionDialog(
      title: l10n.songsRemoveTitle(name),
      actions: [
        CompanionButton(
          label: l10n.cancel,
          ground: CompanionButtonGround.raised,
          onPressed: () => Navigator.pop(context),
        ),
        CompanionButton(
          label: l10n.songsDelete,
          ground: isInSet
              ? CompanionButtonGround.raised
              : CompanionButtonGround.ink,
          onPressed: () => Navigator.pop(context, SongRemoval.forGood),
        ),
        if (isInSet)
          CompanionButton(
            label: l10n.songsTakeOut,
            ground: CompanionButtonGround.ink,
            onPressed: () => Navigator.pop(context, SongRemoval.fromSet),
          ),
      ],
      child: Text(
        isInSet ? l10n.songsRemoveSet : l10n.songsRemoveOther,
        style: context.type.label.copyWith(color: context.colors.label),
      ),
    );
  }
}
