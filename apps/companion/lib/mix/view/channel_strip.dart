import 'package:companion/common/level_text.dart';
import 'package:companion/common/name_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/mix/cubit/mix_channels_cubit.dart';
import 'package:companion/mix/view/mix_strip.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// An input, the backing track, the click or an output. It is built again only
/// when something of it changes.
class const ChannelStrip({required final MixChannelId id, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final channel = context.select<MixChannelsCubit, MixChannel?>(
      (cubit) => cubit.state.find(id),
    );
    // It goes away a moment before the page does without it.
    if (channel == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final colors = context.colors;
    final mix = context.read<MixChannelsCubit>();
    final MixChannel(:kind, :gain, :pan, :isMuted) = channel;
    final source = switch (kind) {
      MixChannelKind.input => PlaySource.input(channel.index),
      MixChannelKind.backing => const PlaySource.backing(),
      MixChannelKind.click => const PlaySource.click(),
      MixChannelKind.output => null,
    };
    final color = source == null
        ? colors.output
        : context.select<OutputsCubit, Color>(
            (cubit) =>
                cubit.state.find(source)?.colorIn(colors) ?? colors.noTrack,
          );
    final name = switch (kind) {
      MixChannelKind.backing => l10n.outputsBacking,
      MixChannelKind.click => l10n.outputsClick,
      MixChannelKind.input || MixChannelKind.output => channel.name!,
    };
    final isOff = isMuted ?? false;
    return MixStrip(
      top: source == null
          ? _JacksButton(output: channel.index)
          : _PlaysButton(source: source),
      topWidth: MediaQuery.textScalerOf(context).scale(context.scale(76)),
      level: LevelFader(
        axis: context.isWide ? Axis.vertical : Axis.horizontal,
        label: l10n.levelOf(name),
        text: levelText(l10n, gain),
        number: levelNumber(l10n, gain),
        textAt: (travel) => levelText(l10n, channel.gainAt(travel)),
        value: channel.travel,
        color: color,
        muted: isOff,
        resetValue: channel.unityTravel,
        onStart: () => mix.holdLevel(channel),
        onChanged: (travel) => mix.turnLevel(channel, travel),
        onEnd: () => mix.releaseLevel(channel),
      ),
      pan: pan == null
          ? null
          : PanSlider(
              label: l10n.panOf(name),
              text: panText(l10n, pan),
              textAt: (pan) => panText(l10n, pan),
              color: isOff ? colors.muted : color,
              pan: pan,
              onStart: () => mix.holdPan(channel),
              onChanged: (pan) => mix.turnPan(channel, pan),
              onEnd: () => mix.releasePan(channel),
            ),
      name: isMuted == null
          ? MixStripLabel(name: name)
          : MixStripName(
              name: name,
              word: isMuted ? l10n.trackMuted : l10n.trackOn,
              color: isMuted ? colors.dim : color,
              isMuted: isMuted,
              isDim: isMuted,
              label: isMuted ? l10n.unmuteTrack(name) : l10n.muteTrack(name),
              onTap: () => mix.toggleMute(channel),
            ),
    );
  }
}

/// The outputs that [source] plays in. It leads to where they are changed.
class const _PlaysButton({required final PlaySource source})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final shown = context.select<OutputsCubit, (String, String)?>((cubit) {
      final found = cubit.state.find(source);
      if (found == null || !cubit.state.hasOutputs) return null;
      return (found.nameIn(l10n), cubit.state.outputsText(l10n, found));
    });
    if (shown == null) return const SizedBox.shrink();
    final (name, outputs) = shown;
    return _TopButton(
      text: outputs,
      isOwnText: outputs == l10n.outputsNowhere,
      label: l10n.outputsWhereNow(name, outputs),
      icon: CompanionIcons.speaker,
      onTap: () => source.kind == PlaySourceKind.input
          ? WhereItPlaysDialog.show(context, source)
          : OutputsTableDialog.show(context),
    );
  }
}

/// The jacks of [output]. It leads to what plays in them.
class const _JacksButton({required final int output}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final info = context.select<OutputsCubit, OutputInfo?>(
      (cubit) => cubit.state.output(output),
    );
    if (info == null) return const SizedBox.shrink();
    final OutputInfo(:name, :jacks) = info;
    return _TopButton(
      // A row has room for the numbers.
      text: context.isWide ? jacks : l10n.mixJacks(_numbersOf(jacks)),
      isOwnText: true,
      label: l10n.mixPlays(jacks, name),
      onTap: () => WhatPlaysDialog.show(context, output),
    );
  }

  /// "1–2" of "Outputs 1–2", in any language.
  static String _numbersOf(String jacks) =>
      jacks.substring(jacks.indexOf(RegExp(r'\d|$')));
}

class const _TopButton({
  required final String text,

  /// Whether the app gave [text], and not the player.
  required final bool isOwnText,
  required final String label,
  required final VoidCallback onTap,
  final CompanionIcons? icon,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return CompanionTap(
      onTap: onTap,
      label: label,
      radius: 8,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 6,
          children: [
            if (icon case final icon? when context.isWide)
              CompanionIcon(
                icon,
                size: context.scale(18),
                color: colors.dim,
                stroke: 1.8,
              ),
            Flexible(
              child: NameText(
                text,
                isOwn: isOwnText,
                style: context.type.small.copyWith(
                  color: colors.label,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
