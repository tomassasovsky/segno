import 'dart:async';

import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/replace_sound_dialog.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The sounds that the player saved: a tap loads one. Before them what saves
/// the board as one more, and at the end what renames and deletes the one that
/// the board has.
class const SavedSounds({
  /// What is higher scrolls.
  required final double maxHeight,
  super.key,
}) extends StatelessWidget {
  static const double _gap = 8;

  /// Asks for a name until it is a free one or may be replaced, and hands it to
  /// [use] with the sound that has it. The picker closes then.
  Future<void> _name(
    BuildContext context, {
    required String title,
    required void Function(String name, SoundInfo? same) use,
    SoundInfo? renamed,
  }) async {
    final cubit = context.read<SoundsCubit>();
    final l10n = context.l10n;
    final name = await showNameDialog(
      context: context,
      title: title,
      name: cubit.state.board?.sound.name ?? '',
      fieldLabel: l10n.nameLabel,
      saveLabel: l10n.save,
      cancelLabel: l10n.cancel,
      emptyError: l10n.nameEmpty,
    );
    if (name == null || !context.mounted) return;
    final same = cubit.state.savedAs(name, except: renamed?.id);
    if (same != null) {
      final replaces = await askSoundReplacement(context, name: same.name);
      if (!replaces || !context.mounted) return;
    }
    use(name, same);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SoundsCubit>();
    final (saved, chosen, hasPedals) = context
        .select<SoundsCubit, (List<SoundInfo>, String?, bool)>(
          (cubit) => (
            cubit.state.shelf?.saved ?? const [],
            cubit.state.board?.sound.id,
            // The console saves what all inputs of a track share: the last run.
            cubit.state.board?.runs.lastOrNull?.pedals.isNotEmpty ?? false,
          ),
        );
    final mine = saved.where((sound) => sound.id == chosen).firstOrNull;
    if (saved.isEmpty && !hasPedals) return const SizedBox.shrink();
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        primary: false,
        child: _Row(
          spacing: _gap,
          runSpacing: _gap,
          atEnd: mine == null ? 0 : 2,
          children: [
            if (hasPedals)
              CompanionButton(
                label: l10n.soundsSave,
                icon: CompanionIcons.add,
                ground: CompanionButtonGround.raised,
                onPressed: () => unawaited(
                  _name(
                    context,
                    title: l10n.soundsSave,
                    use: (name, same) => cubit.saveSound(name, replacing: same),
                  ),
                ),
              ),
            for (final sound in saved)
              CompanionButton(
                label: sound.name,
                ground: CompanionButtonGround.raised,
                on: sound == mine,
                onPressed: () => cubit.loadSound(sound.id),
              ),
            if (mine != null) ...[
              CompanionButton(
                label: l10n.soundsRename,
                ground: CompanionButtonGround.raised,
                onPressed: () => unawaited(
                  _name(
                    context,
                    title: l10n.soundsRename,
                    renamed: mine,
                    use: (name, same) =>
                        cubit.renameSound(mine.id, name, replacing: same?.id),
                  ),
                ),
              ),
              CompanionButton(
                label: l10n.soundsDelete,
                icon: CompanionIcons.remove,
                ground: CompanionButtonGround.raised,
                onPressed: () => unawaited(cubit.deleteSound(mine)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A [Wrap] whose last [atEnd] children are at the end of their line, as far
/// as they are on the same one.
class const _Row({
  required final int atEnd,
  super.spacing,
  super.runSpacing,
  super.children,
}) extends Wrap {
  @override
  _RenderRow createRenderObject(BuildContext context) => _RenderRow(
    atEnd: atEnd,
    spacing: spacing,
    runSpacing: runSpacing,
    textDirection: Directionality.of(context),
  );

  @override
  void updateRenderObject(BuildContext context, _RenderRow renderObject) {
    super.updateRenderObject(context, renderObject);
    renderObject.atEnd = atEnd;
  }
}

class _RenderRow extends RenderWrap {
  new({
    required this._atEnd,
    super.spacing,
    super.runSpacing,
    super.textDirection,
  });

  int get atEnd => _atEnd;
  int _atEnd;
  set atEnd(int atEnd) {
    if (atEnd == _atEnd) return;
    _atEnd = atEnd;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    super.performLayout();
    if (_atEnd == 0) return;
    final children = getChildrenAsList();
    final moving = children.sublist(children.length - _atEnd);
    final top = _placeOf(moving.first).offset.dy;
    final onLine = [
      for (final child in moving)
        if (_placeOf(child).offset.dy == top) child,
    ];
    final room =
        size.width - _placeOf(onLine.last).offset.dx - onLine.last.size.width;
    for (final child in onLine) {
      final place = _placeOf(child);
      place.offset = place.offset.translate(room, 0);
    }
  }

  static WrapParentData _placeOf(RenderBox child) =>
      child.parentData! as WrapParentData;
}
