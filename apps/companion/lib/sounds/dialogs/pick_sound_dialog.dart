import 'dart:math' as math;

import 'package:companion/common/dialog_scroll.dart';
import 'package:companion/common/small_pedals.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/board/spot_look.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/saved_sounds.dart';
import 'package:companion/sounds/dialogs/sound_families.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The sounds the player saved, and the ready ones of the console by family. A
/// tap loads one at once, and the dialog stays for the next.
class const PickSoundDialog({super.key}) extends StatefulWidget {
  @override
  State<PickSoundDialog> createState() => _PickSoundDialogState();
}

class _PickSoundDialogState extends State<PickSoundDialog> {
  /// The family that shows, or null until the player picks one.
  int? _picked;

  /// The one it opened with. Another sound does not turn the page.
  int? _first;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (name, shelf) = context.select<SoundsCubit, (String, ShelfInfo?)>(
      (cubit) => (cubit.state.nameIn(l10n), cubit.state.shelf),
    );
    final families = shelf?.families ?? const [];
    _first ??= context.read<SoundsCubit>().state.familyIn(families);
    final shown = math.max(
      0,
      math.min(_picked ?? _first!, families.length - 1),
    );
    final sounds = families.elementAtOrNull(shown)?.sounds ?? const [];
    return CompanionDialog(
      title: l10n.soundsPick(name),
      closeLabel: l10n.close,
      scrolls: false,
      child: LayoutBuilder(
        builder: (context, room) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: context.scale(14),
          children: [
            // The ready ones keep most of the room, however many are saved.
            SavedSounds(maxHeight: room.maxHeight * .3),
            _Families(
              names: [for (final family in families) family.name],
              selected: shown,
              onSelected: (index) => setState(() => _picked = index),
            ),
            Flexible(
              child: DialogScroll(
                // Another family starts at its top.
                key: ValueKey(shown),
                slivers: [
                  TileRows(
                    count: sounds.length + 1,
                    tileWidth: context.scale(200),
                    rowGap: 8,
                    builder: (context, index) =>
                        _Sound(index == 0 ? null : sounds[index - 1]),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The names of the families. The chosen one is in sight when it opens.
class const _Families({
  required final List<String> names,
  required final int selected,
  required final ValueChanged<int> onSelected,
}) extends StatefulWidget {
  @override
  State<_Families> createState() => _FamiliesState();
}

class _FamiliesState extends State<_Families> {
  final GlobalKey _chosen = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_chosen.currentContext case final chosen?) {
        Scrollable.ensureVisible(chosen, alignment: .5).ignore();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 7,
        children: [
          for (final (index, name) in widget.names.indexed)
            CompanionTap(
              key: index == widget.selected ? _chosen : null,
              onTap: () => widget.onSelected(index),
              selected: index == widget.selected,
              radius: context.spacing.pill,
              ground: index == widget.selected
                  ? colors.raised
                  : Colors.transparent,
              minSize: Size(44, context.scale(50)),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: context.scale(18)),
                child: Center(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: Text(
                    name,
                    style: context.type.button.copyWith(
                      color: index == widget.selected ? colors.ink : colors.sub,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A ready [sound], or no pedals at all when it is null.
class const _Sound(final SoundInfo? sound) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final isWide = context.isWide;
    final isChosen = context.select<SoundsCubit, bool>(
      (cubit) => switch (cubit.state.board) {
        null => false,
        BoardInfo(sound: BoardSound(:final id), :final runs) =>
          sound == null
              ? runs.every((run) => run.pedals.isEmpty)
              : sound!.id == id,
      },
    );
    return CompanionTap(
      onTap: () => context.read<SoundsCubit>().loadSound(sound?.id),
      selected: isChosen,
      radius: context.spacing.tileCorner,
      ground: isChosen ? colors.ink : colors.option,
      child: Padding(
        padding: isWide
            ? EdgeInsets.symmetric(vertical: scale(11), horizontal: scale(13))
            : EdgeInsets.all(scale(10)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: scale(8),
          children: [
            Text(
              sound?.name ?? context.l10n.soundsNone,
              style: context.type.button.copyWith(
                color: isChosen ? colors.onInk : colors.ink,
                fontSize: isWide ? null : scale(15),
              ),
            ),
            SmallPedals(
              looks: sound?.looks ?? const [],
              most: sound?.looks.length ?? 0,
              height: scale(isWide ? 62 : 34),
              gap: isWide ? 4 : 2,
            ),
          ],
        ),
      ),
    );
  }
}
