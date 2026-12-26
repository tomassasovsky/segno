import 'dart:async';

import 'package:companion/edit/beat/beat_dialog.dart';
import 'package:companion/edit/checks/edit_checks.dart';
import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/view/edit_dock.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The dock while nothing is picked: what is to check, and how to go on.
class const CheckDock({required final EditReady ready, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final edit = ready.edit;
    final checks = checksOf(ready);
    final cards = [
      for (final check in checks)
        switch (check) {
          EditCheck.beat => _Check(
            title: l10n.editCheckTempo(
              edit.bpm!.round(),
              '${edit.beats}/${edit.beatUnit}',
            ),
            text: l10n.editCheckTempoText,
            action: l10n.editCheckBeat,
            onTap: () => unawaited(showBeatDialog(context)),
          ),
          EditCheck.end => _Check(
            title: l10n.editStopsAtOnce,
            text: l10n.editStopsAtOnceText,
            action: l10n.editFadeEnd,
            onTap: () {
              context.read<EditCubit>().change(fadeEnd);
              CompanionToasts.of(context).show(l10n.editFadesNow, atTop: true);
            },
          ),
        },
    ];
    return EditDock(
      title: checks.isEmpty
          ? l10n.editSoundingTidy
          : l10n.editToCheck(checks.length),
      canClose: false,
      beside: Text(
        // Letters say nothing until the player knows what they stand for.
        edit.columns.every((column) => column.name.length < 2)
            ? l10n.editHintParts
            : l10n.editHintSquares,
        style: context.type.label.copyWith(
          fontSize: context.scale(context.isWide ? 15 : 14),
          color: context.colors.sub,
        ),
      ),
      child: context.isWide
          ? _Cards(cards)
          : Column(spacing: context.scale(6), children: cards),
    );
  }
}

/// The checks beside each other, all as high as the highest.
class const _Cards(final List<Widget> cards) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => IntrinsicHeight(
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: context.scale(12),
      children: [for (final card in cards) Expanded(child: card)],
    ),
  );
}

/// One thing to check, and the button that sees to it.
class const _Check({
  required final String title,
  required final String text,
  required final String action,
  required final VoidCallback onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final wide = context.isWide;
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: context.type.name.copyWith(fontSize: scale(wide ? 17 : 15)),
        ),
        Text(
          text,
          style: context.type.small.copyWith(color: context.colors.sub),
        ),
      ],
    );
    // Large words need all of the row.
    final isRow = !wide && MediaQuery.textScalerOf(context).scale(1) <= 1.3;
    final button = DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.pressed,
        borderRadius: BorderRadius.circular(context.spacing.pill),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: CompanionButton(label: action, onPressed: onTap),
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.raised,
        borderRadius: BorderRadius.circular(scale(wide ? 14 : 12)),
      ),
      child: !isRow
          ? ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: double.infinity,
                minHeight: wide
                    ? scale(MediaQuery.widthOf(context) < 1100 ? 146 : 180)
                    : 0,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: scale(16),
                  vertical: scale(14),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: scale(10),
                  children: [words, button],
                ),
              ),
            )
          : Padding(
              padding: EdgeInsets.fromLTRB(
                scale(14),
                scale(8),
                scale(8),
                scale(8),
              ),
              child: Row(
                spacing: scale(8),
                children: [
                  Expanded(child: words),
                  button,
                ],
              ),
            ),
    );
  }
}
