import 'dart:async';

import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/edit_text.dart';
import 'package:companion/edit/view/edit_dock.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// One part of the song: how long it is, where it stands and how it begins and
/// ends.
class const PartDock({
  required final TakeEdit edit,

  /// The first one of the part.
  required final int column,
  super.key,
}) extends StatelessWidget {
  Future<void> _name(BuildContext context) async {
    final l10n = context.l10n;
    final cubit = context.read<EditCubit>();
    final name = edit.columns[column].name;
    final count = name.isEmpty
        ? 1
        : edit.parts.where((part) => part.name == name).length;
    final named = await showNameDialog(
      context: context,
      title: count > 1 ? l10n.editPartNameAll(count) : l10n.editPartNameTitle,
      // A letter is no name that anybody gave.
      name: name.length < 2 ? '' : name,
      fieldLabel: l10n.nameLabel,
      saveLabel: l10n.save,
      cancelLabel: l10n.cancel,
      emptyError: l10n.nameEmpty,
    );
    if (named != null) cubit.change((edit) => edit.namePart(column, named));
  }

  void _cut(BuildContext context, EditPart part) {
    context.read<EditCubit>().change((edit) => edit.cutPart(column));
    final l10n = context.l10n;
    CompanionToasts.of(context)
        .show(l10n.editPartIsCut(partText(l10n, part)), atTop: true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<EditCubit>();
    final parts = edit.parts;
    final part = edit.partAt(column);
    final columns = edit.columns.sublist(part.from, part.to);
    return EditDock(
      title: partText(l10n, part),
      subtitle: framesText(
        edit,
        columns.fold(0, (sum, column) => sum + column.length),
      ),
      isBesideSmall: true,
      // What is outside of the loops has no bars to count.
      beside: columns.every((column) => column.roundLength == null)
          ? null
          : CompanionStepper(
              value: l10n.barCount(
                columns.fold(
                  0,
                  (sum, column) => sum + column.barsOf(edit.bars).length,
                ),
              ),
              lessLabel: l10n.editPartShorter,
              moreLabel: l10n.editPartLonger,
              onLess: part.length > 1
                  ? () => cubit.change((edit) => edit.shortenPart(column))
                  : null,
              onMore: () => cubit.change((edit) => edit.lengthenPart(column)),
            ),
      child: DockButtons(
        minHeight: context.scale(context.isWide ? 72 : 54),
        children: [
          CompanionButton(
            label: l10n.editPartName,
            // The first thing to do with a letter.
            ground: part.name.length < 2
                ? CompanionButtonGround.ink
                : CompanionButtonGround.raised,
            onPressed: () => unawaited(_name(context)),
          ),
          CompanionButton(
            label: l10n.editPartCut,
            icon: CompanionIcons.remove,
            ground: CompanionButtonGround.raised,
            onPressed: parts.length > 1 ? () => _cut(context, part) : null,
          ),
          CompanionButton(
            label: l10n.editPartTwice,
            icon: CompanionIcons.add,
            ground: CompanionButtonGround.raised,
            onPressed: () => cubit.change((edit) => edit.playPartTwice(column)),
          ),
          CompanionButton(
            label: l10n.editPartEarlier,
            icon: CompanionIcons.back,
            ground: CompanionButtonGround.raised,
            onPressed: part == parts.first
                ? null
                : () => cubit.change(
                    (edit) => edit.movePart(column, later: false),
                  ),
          ),
          CompanionButton(
            label: l10n.editPartLater,
            icon: CompanionIcons.next,
            ground: CompanionButtonGround.raised,
            onPressed: part == parts.last
                ? null
                : () => cubit.change(
                    (edit) => edit.movePart(column, later: true),
                  ),
          ),
          for (final (fade, label) in [
            (EditFade.fadeIn, l10n.editFadeIn),
            (EditFade.fadeOut, l10n.editFadeOut),
          ])
            CompanionButton(
              label: label,
              ground: CompanionButtonGround.raised,
              on: edit.partFades(column, fade),
              onPressed: () =>
                  cubit.change((edit) => edit.fadePart(column, fade)),
            ),
          CompanionButton(
            label: l10n.editPlayFromHere,
            icon: CompanionIcons.play,
            ground: CompanionButtonGround.raised,
            onPressed: () => unawaited(cubit.play(from: part.from.toDouble())),
          ),
        ],
      ),
    );
  }
}
