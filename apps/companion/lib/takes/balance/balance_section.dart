import 'dart:math' as math;

import 'package:audio_values/audio_values.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/edit/grid/track_rows.dart' show trackColor;
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/balance_cubit.dart';
import 'package:companion/takes/view/take_notes.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:takes_repository/takes_repository.dart';

/// A fader for each track of a take, or what is needed to have them.
class const BalanceSection({
  /// Gets the tracks. Null when they are here or cannot come.
  required final VoidCallback? onDownload,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final state = context.watch<BalanceCubit>().state;
    final take = state.take;
    final hasFaders = take != null && take.tracks.isNotEmpty;
    if (!hasFaders && !state.isUnreadable && onDownload == null) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: scale(8),
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  l10n.takesBalance,
                  style: context.type.button.copyWith(
                    fontSize: scale(20),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            if (hasFaders) _AsItWas(balance: state.balance),
          ],
        ),
        if (state.isUnreadable)
          TakeNote(l10n.takesUnreadable)
        else if (hasFaders)
          _Faders(take: take)
        else ...[
          Text(
            l10n.takesBalanceNeeds,
            style: context.type.label.copyWith(color: context.colors.sub),
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CompanionButton(
              label: l10n.takesDownload,
              icon: CompanionIcons.download,
              ground: CompanionButtonGround.raised,
              onPressed: onDownload,
            ),
          ),
        ],
      ],
    );
  }
}

class const _AsItWas({required final TakeBalance balance})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<BalanceCubit>();
    return CompanionButton(
      label: l10n.takesAsItWas,
      onPressed: balance.isAsPlayed
          ? null
          : () {
              cubit.put(const TakeBalance());
              CompanionToasts.of(context).show(
                l10n.takesBackToHowItWas,
                action: l10n.undo,
                onAction: () => cubit.put(balance),
              );
            },
    );
  }
}

/// Upright beside each other on a wide screen, in more rows when there are
/// many. On a phone they lie under each other.
class const _Faders({required final TakeEdit take}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final count = take.tracks.length;
    if (!context.isWide) {
      return Column(
        spacing: scale(6),
        children: [
          for (var track = 0; track < count; track++)
            _LyingFader(take: take, track: track),
        ],
      );
    }
    final gap = scale(10);
    return LayoutBuilder(
      builder: (context, constraints) {
        final most = math.max(
          1,
          (constraints.maxWidth + gap) ~/ (scale(72) + gap),
        );
        final rows = (count / most).ceil();
        final columns = (count / rows).ceil();
        return Column(
          spacing: gap,
          children: [
            for (var row = 0; row < rows; row++)
              Row(
                spacing: gap,
                children: [
                  for (var column = 0; column < columns; column++)
                    Expanded(
                      child: switch (row * columns + column) {
                        final track when track < count => _UprightFader(
                          take: take,
                          track: track,
                        ),
                        _ => const SizedBox.shrink(),
                      },
                    ),
                ],
              ),
          ],
        );
      },
    );
  }
}

class const _UprightFader({
  required final TakeEdit take,
  required final int track,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    spacing: context.scale(8),
    children: [
      SizedBox(
        height: (MediaQuery.heightOf(context) * .272).clamp(160, 300),
        child: _Fader(take: take, track: track, axis: Axis.vertical),
      ),
      _Name(take.tracks[track].name),
    ],
  );
}

class const _LyingFader({
  required final TakeEdit take,
  required final int track,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Row(
    spacing: context.scale(8),
    children: [
      SizedBox(
        // Room for the same names in bigger letters.
        width: MediaQuery.textScalerOf(context).scale(context.scale(70)),
        child: _Name(take.tracks[track].name),
      ),
      Expanded(
        child: SizedBox(
          height: math.max(44, context.scale(50)),
          child: _Fader(take: take, track: track, axis: Axis.horizontal),
        ),
      ),
    ],
  );
}

/// The fader says it to a screen reader.
class const _Name(final String name) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.type.button.copyWith(color: context.colors.label),
    ),
  );
}

class const _Fader({
  required final TakeEdit take,
  required final int track,
  required final Axis axis,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<BalanceCubit>();
    final gain = context.select<BalanceCubit, double>(
      (cubit) => cubit.state.gainOf(track),
    );
    return LevelFader(
      axis: axis,
      label: l10n.levelOf(take.tracks[track].name),
      text: levelText(l10n, gain),
      textAt: (value) => levelText(l10n, mixerGainAt(value)),
      value: mixerTravelFor(gain),
      color: trackColor(context, take, track),
      resetValue: _asPlayed,
      onChanged: (value) =>
          // On the way back through the decibels 1 is not quite 1 any more.
          cubit.turn(track, value == _asPlayed ? 1 : mixerGainAt(value)),
    );
  }

  static final double _asPlayed = mixerTravelFor(1);
}
