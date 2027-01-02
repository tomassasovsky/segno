import 'dart:async';

import 'package:audio_values/audio_values.dart'
    show mixerGainAt, mixerTravelFor;
import 'package:companion/common/click_mode_words.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/loop/cubit/loop_cubit.dart';
import 'package:companion/loop/view/loop_card.dart';
import 'package:companion/loop/view/tempo_dialog.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The tempo, the time signature and the click.
class const TempoCard({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => LoopCard(
    title: context.l10n.loopTempoAndClick,
    children: const [_Tempo(), _Bars(), _Click(), _CountIn()],
  );
}

class const _Tempo() extends StatelessWidget {
  Future<void> _type(BuildContext context) async {
    final transport = context.read<TransportCubit>();
    final bpm = await showTempoDialog(context, transport.state.tempo);
    if (bpm != null) await transport.setTempo(bpm);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final transport = context.read<TransportCubit>();
    final (tempo, lock, isThere, signature, isSignatureLocked) = context
        .select<TransportCubit, (int?, TempoLock?, bool, (int, int)?, bool)>(
          (cubit) => (
            cubit.state.tempo,
            cubit.state.tempoLock,
            cubit.state.isThere,
            cubit.state.signature,
            cubit.state.signatureLocked,
          ),
        );
    final canClear = context.select<TransportCubit, bool>(
      (cubit) => cubit.state.canClearTempo,
    );
    final canSet = isThere && lock == null;
    final buttons = [
      _TypedTempo(
        tempo: tempo,
        onTap: canSet ? () => unawaited(_type(context)) : null,
      ),
      CompanionButton(
        label: l10n.playingTap,
        ground: CompanionButtonGround.raised,
        onPressed: canSet ? transport.tapTempo : null,
      ),
      if (signature != null)
        CompanionButton(
          label: l10n.loopSignature(signatureText(signature)),
          ground: CompanionButtonGround.raised,
          onPressed: isThere && !isSignatureLocked
              ? () => unawaited(showSignatureDialog(context))
              : null,
        ),
    ];
    final clear = CompanionButton(
      label: l10n.loopClear,
      ground: CompanionButtonGround.raised,
      onPressed: canClear
          ? () => unawaited(
              transport.clearTempo(
                onCleared: () {
                  if (!context.mounted) return;
                  CompanionToasts.of(context).show(l10n.loopTempoCleared);
                },
              ),
            )
          : null,
    );
    return LoopField(
      title: l10n.loopTempo,
      help: switch (lock) {
        TempoLock.loops => l10n.playingTempoLoops,
        TempoLock.otherDevice => l10n.playingTempoOther,
        null => isSignatureLocked ? l10n.loopSignatureHeld : null,
      },
      children: [
        if (context.isWide)
          Row(
            children: [
              Expanded(child: _Wrapped(buttons)),
              clear,
            ],
          )
        else
          _Wrapped([...buttons, clear]),
      ],
    );
  }
}

class const _Wrapped(final List<Widget> children) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Wrap(
    spacing: context.spacing.gap,
    runSpacing: context.spacing.gap,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: children,
  );
}

/// The [tempo] in large digits. A tap types another.
class const _TypedTempo({
  required final int? tempo,
  required final VoidCallback? onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    final tempo = this.tempo;
    final spoken = tempo == null ? l10n.playingNoTempo : l10n.tempo(tempo);
    return CompanionTap(
      onTap: onTap,
      label: '$spoken. ${l10n.loopTypeTempo}',
      radius: context.spacing.tileCorner,
      minSize: Size(44, scale(52)),
      child: Padding(
        padding: EdgeInsets.only(left: scale(4), right: scale(12)),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: tempo == null ? '–' : '$tempo',
                  style: context.type.page.copyWith(
                    fontSize: scale(36),
                    color: colors.ink,
                    height: 1.2,
                  ),
                ),
                TextSpan(text: ' ${l10n.loopBpm}'),
              ],
            ),
            maxLines: 1,
            style: context.type.button.copyWith(color: colors.sub),
          ),
        ),
      ),
    );
  }
}

/// Reads the loop as half or as twice its bars.
class const _Bars() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (canHalve, canDouble) = context.select<TransportCubit, (bool, bool)>(
      (cubit) => (cubit.state.canHalve, cubit.state.canDouble),
    );
    return LoopField(
      title: l10n.loopBars,
      help: l10n.loopBarsHelp,
      children: [
        Row(
          spacing: context.spacing.gap,
          children: [
            for (final (label, twice, isFree) in [
              ('÷2', false, canHalve),
              ('×2', true, canDouble),
            ])
              CompanionButton(
                label: label,
                ground: CompanionButtonGround.raised,
                onPressed: isFree
                    ? () => unawaited(
                        context.read<TransportCubit>().scaleBars(twice: twice),
                      )
                    : null,
              ),
          ],
        ),
      ],
    );
  }
}

/// When the click is heard, how loud, and where.
class const _Click() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mode = context.select<LoopCubit, ClickMode?>(
      (cubit) => cubit.state.click?.mode,
    );
    if (mode == null) return const SizedBox.shrink();
    return LoopField(
      title: l10n.loopHearClick,
      children: [
        CompanionSegmented<ClickMode>(
          segments: {
            for (final mode in const [
              ClickMode.off,
              ClickMode.recFirst,
              ClickMode.rec,
              ClickMode.playRec,
            ])
              mode: mode.text(l10n),
          },
          selected: mode,
          onSelected: context.read<LoopCubit>().setClickMode,
          expanded: true,
          even: false,
          onCard: true,
        ),
        if (mode != ClickMode.off) ...[
          Row(
            spacing: context.scale(24),
            children: const [
              Expanded(child: _ClickLevel()),
              Expanded(child: _ClickPan()),
            ],
          ),
          const _ClickOutputs(),
        ],
      ],
    );
  }
}

class const _ClickLevel() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<LoopCubit>();
    final gain = context.select<LoopCubit, double>(
      (cubit) => cubit.state.click?.gain ?? 0,
    );
    return LevelSlider(
      label: l10n.loopVolume,
      semanticLabel: l10n.levelOf(l10n.outputsClick),
      text: levelText(l10n, gain),
      textAt: (travel) => levelText(l10n, mixerGainAt(travel)),
      value: mixerTravelFor(gain),
      resetValue: mixerTravelFor(1),
      onChanged: (travel) => cubit.turnClickLevel(mixerGainAt(travel)),
      onEnd: cubit.released,
    );
  }
}

class const _ClickPan() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<LoopCubit>();
    final pan = context.select<LoopCubit, double?>(
      (cubit) => cubit.state.clickPan,
    );
    if (pan == null) return const SizedBox.shrink();
    // The middle holds the finger a little.
    double panAt(double value) => (value - .5).abs() < .04 ? 0 : value * 2 - 1;
    return LevelSlider(
      label: l10n.loopPan,
      semanticLabel: l10n.panOf(l10n.outputsClick),
      text: panText(l10n, pan),
      textAt: (value) => panText(l10n, panAt(value)),
      value: (pan + 1) / 2,
      fromMiddle: true,
      resetValue: .5,
      onChanged: (value) => cubit.turnClickPan(panAt(value)),
      onEnd: cubit.released,
    );
  }
}

/// The outputs that the click plays on.
class const _ClickOutputs() extends StatelessWidget {
  static const PlaySource _click = PlaySource.click();

  @override
  Widget build(BuildContext context) => BlocBuilder<OutputsCubit, OutputsState>(
    buildWhen: (previous, current) =>
        previous.outputs != current.outputs ||
        previous.find(_click) != current.find(_click),
    builder: (context, state) => state.hasOutputs
        ? Semantics(
            container: true,
            explicitChildNodes: true,
            label: context.l10n.loopPlaysOn,
            child: Row(
              spacing: context.spacing.gap,
              children: [
                ExcludeSemantics(
                  child: Text(
                    context.l10n.loopPlaysOn,
                    style: context.type.label.copyWith(
                      fontSize: context.scale(15),
                      color: context.colors.sub,
                    ),
                  ),
                ),
                Expanded(
                  child: CompanionChoices<OutputInfo>(
                    choices: {
                      for (final output in state.outputs) output: output.name,
                    },
                    chosen: {
                      for (final output in state.outputs)
                        if (state.find(_click)?.plays.contains(output.id) ??
                            false)
                          output,
                    },
                    areToggles: true,
                    onTap: (output) => unawaited(
                      context.read<OutputsCubit>().switchPlays(_click, output),
                    ),
                  ),
                ),
              ],
            ),
          )
        : const SizedBox.shrink(),
  );
}

/// The bars that are counted before a recording.
class const _CountIn() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (countIn, onSound) = context.select<LoopCubit, (int, bool)>(
      (cubit) => (
        cubit.state.recording?.countIn ?? 0,
        cubit.state.recording?.onSound ?? false,
      ),
    );
    return LoopField(
      title: l10n.loopCountIn,
      help: onSound ? l10n.loopCountInHelp : null,
      children: [
        CompanionSegmented<int>(
          segments: {
            0: l10n.loopCountInOff,
            for (final bars in const [1, 2, 4]) bars: l10n.barCount(bars),
          },
          selected: countIn,
          onSelected: context.read<LoopCubit>().setCountIn,
          expanded: true,
          even: false,
          onCard: true,
        ),
      ],
    );
  }
}
