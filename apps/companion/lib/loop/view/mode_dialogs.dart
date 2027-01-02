import 'dart:async';
import 'dart:math' as math;

import 'package:companion/common/cubit_dialog.dart';
import 'package:companion/common/name_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/loop/cubit/loop_cubit.dart';
import 'package:companion/loop/view/loop_mode_text.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';

/// Switches to [mode]. It asks first where that stops or clears loops.
Future<void> chooseLoopMode(BuildContext context, LooperMode mode) async {
  final cubit = context.read<LoopCubit>();
  if (_switchTo(mode, cubit.state) == null) return await cubit.setMode(mode);
  await showCubitDialog<LoopCubit, LoopState>(
    context,
    ModeDialog(mode: mode),
    staysWhile: (state) => _switchTo(mode, state) != null,
  );
}

/// What a switch to [mode] does to the loops. Null when it does nothing to
/// them, or is done.
ModeSwitch? _switchTo(LooperMode mode, LoopState state) =>
    switch (state.modes?.switches[mode]) {
      ModeSwitch(stops: false, clears: Set(isEmpty: true)) => null,
      final needed => state.mode == mode ? null : needed,
    };

/// Takes the timing from the track at [channel]. It asks first where that
/// stops loops.
Future<void> chooseTimingSource(BuildContext context, int channel) async {
  final cubit = context.read<LoopCubit>();
  if (!_stopsFor(channel, cubit.state)) return cubit.setSource(channel);
  await showCubitDialog<LoopCubit, LoopState>(
    context,
    _SourceDialog(channel: channel),
    staysWhile: (state) => _stopsFor(channel, state),
  );
}

bool _stopsFor(int channel, LoopState state) =>
    state.modes?.source != channel && (state.modes?.sources[channel] ?? false);

/// Asks whether loops may stop or go for another mode. It says what the
/// switch does now, and the player agrees to just that.
class const ModeDialog({required final LooperMode mode, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<LoopCubit>().state;
    final needed = _switchTo(mode, state);
    final from = state.mode;
    // It is on its way out.
    if (needed == null || from == null) return const SizedBox.shrink();
    final ModeSwitch(:stops, :clears) = needed;
    final name = l10n.nameOfMode(mode);
    final text = context.type.label.copyWith(color: context.colors.sub);
    final cleared = l10n.listOf([
      for (final channel in clears) ?state.tracks[channel]?.name,
    ]);
    return CompanionDialog(
      title: clears.isEmpty
          ? l10n.loopModeTitle(name)
          : l10n.loopModeLengthsTitle(name),
      actions: [
        CompanionButton(
          label: l10n.loopModeKeep(l10n.nameOfMode(from)),
          ground: CompanionButtonGround.raised,
          onPressed: () => Navigator.pop(context),
        ),
        CompanionButton(
          label: switch (clears.length) {
            0 => l10n.loopModeStop,
            1 => l10n.loopModeClear(cleared),
            final count => l10n.loopModeClearMany(count),
          },
          ground: CompanionButtonGround.ink,
          onPressed: () {
            unawaited(context.read<LoopCubit>().setMode(mode, agreed: needed));
            Navigator.pop(context);
          },
        ),
      ],
      child: clears.isEmpty
          ? Text(l10n.loopModeText, style: text)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: context.scale(20),
              children: [
                Text(
                  [
                    l10n.loopModeLengthsText(clears.length, name, cleared),
                    if (stops) l10n.loopModeStops,
                  ].join(' '),
                  style: text,
                ),
                _Lengths(
                  tracks: state.tracks,
                  lengths: state.modes!.lengths,
                  clears: clears,
                ),
              ],
            ),
    );
  }
}

/// How long the loops are beside each other. Those that the switch [clears]
/// are only an outline.
class const _Lengths({
  required final Map<int, TrackInfo> tracks,
  required final Map<int, LoopLength> lengths,
  required final Set<int> clears,
}) extends StatelessWidget {
  /// The part of the row that the longest loop takes.
  static const double _longest = .55;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    final style = context.type.label.copyWith(color: colors.sub);
    final misfit = style.copyWith(
      color: colors.ink,
      fontWeight: FontWeight.w600,
    );
    final seconds = NumberFormat('0.0', l10n.localeName);
    final texts = {
      for (final MapEntry(key: channel, value: length) in lengths.entries)
        channel: switch (length.bars) {
          final bars? => l10n.barCount(bars),
          null => l10n.loopModeSeconds(seconds.format(length.seconds)),
        },
    };
    final textWidth = texts.values
        .map((text) => _widthOf(context, text, style: misfit))
        .fold<double>(0, math.max);
    final longest = lengths.values
        .map((length) => length.seconds)
        .fold<double>(0, math.max);
    final gap = scale(12);
    final nameWidth = scale(context.isWide ? 80 : 64);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final room = math.max(
          0,
          math.min(width * _longest, width - nameWidth - 2 * gap - textWidth),
        );
        return Column(
          spacing: context.spacing.gap,
          children: [
            for (final MapEntry(key: channel, value: length) in lengths.entries)
              MergeSemantics(
                child: Row(
                  spacing: gap,
                  children: [
                    SizedBox(
                      width: nameWidth,
                      child: NameText(
                        tracks[channel]?.name ?? '',
                        isOwn: false,
                        style: clears.contains(channel) ? misfit : style,
                      ),
                    ),
                    Container(
                      width: longest > 0 ? room * length.seconds / longest : 0,
                      height: scale(20),
                      decoration: BoxDecoration(
                        color: clears.contains(channel) ? null : colors.muted,
                        border: clears.contains(channel)
                            ? Border.all(color: colors.track(channel), width: 2)
                            : null,
                        borderRadius: BorderRadius.circular(scale(6)),
                      ),
                    ),
                    Flexible(
                      child: Text(
                        texts[channel]!,
                        style: clears.contains(channel) ? misfit : style,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  static double _widthOf(
    BuildContext context,
    String text, {
    required TextStyle style,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();
    return width;
  }
}

/// Asks whether loops may stop for another source of the timing.
class const _SourceDialog({required final int channel})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = context.select<LoopCubit, String>(
      (cubit) => cubit.state.tracks[channel]?.name ?? '',
    );
    return CompanionDialog(
      title: l10n.loopSourceTitle(name),
      actions: [
        CompanionButton(
          label: l10n.cancel,
          ground: CompanionButtonGround.raised,
          onPressed: () => Navigator.pop(context),
        ),
        CompanionButton(
          label: l10n.loopSourceStop,
          ground: CompanionButtonGround.ink,
          onPressed: () {
            context.read<LoopCubit>().setSource(channel, stops: true);
            Navigator.pop(context);
          },
        ),
      ],
      child: Text(
        l10n.loopSourceText,
        style: context.type.label.copyWith(color: context.colors.sub),
      ),
    );
  }
}
