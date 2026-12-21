import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/live_meter.dart';
import 'package:segno/looper/view/sound/sound_kit.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// The Sound page's right column (SEG-233, `Sound`): a card per output,
/// then the link to Input setup.
class SoundOutputs extends StatelessWidget {
  /// Creates a [SoundOutputs].
  const new({required this.onInputSetup, required this.onEffects, super.key});

  /// Opens Input setup.
  final VoidCallback onInputSetup;

  /// Opens an output's chain, or its add sheet when `add`.
  final void Function(FxDestination destination, {required bool add}) onEffects;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final buses = context.select<LooperBloc, int>((b) {
      final status = b.state.status;
      return status.isConnected && status.devicePresent
          ? b.state.outputBusCount
          : 0;
    });
    return ListView(
      padding: const EdgeInsets.only(top: 6),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
          child: AppText(
            l10n.soundOutputs.toUpperCase(),
            style: const TextStyle(
              color: StagePalette.dim,
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: 18 * 0.08,
            ),
          ),
        ),
        // The board draws two; the column holds as many as the device has.
        for (var bus = 0; bus < buses; bus++)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: _OutputCard(
              key: Key('sound_output_$bus'),
              bus: bus,
              onEffects: onEffects,
            ),
          ),
        _InputSetupCard(onTap: onInputSetup),
      ],
    );
  }
}

/// An output's facts, compared structurally.
typedef _OutputFacts = ({OutputBus bus, int channels});

/// One output: its name and jacks, Mute, the L/R meters, Level and Balance,
/// Stereo or Mono, and its effects.
class _OutputCard extends StatelessWidget {
  const new({required this.bus, required this.onEffects, super.key});

  final int bus;
  final void Function(FxDestination destination, {required bool add}) onEffects;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final facts = context.select<LooperBloc, _OutputFacts>(
      (b) => (
        bus: b.state.outputSetup.of(bus),
        channels: b.state.status.outputChannels,
      ),
    );
    final names = context.watch<OutputsCubit>().state.names;
    final setup = facts.bus;
    final bloc = context.read<LooperBloc>();
    final stereo = 2 * bus + 1 < facts.channels;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        color: StagePalette.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: StagePalette.rowEdge, width: 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          Row(
            spacing: 12,
            children: [
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  spacing: 12,
                  children: [
                    Flexible(
                      child: AppText(
                        l10n.outputName(names, bus, channels: facts.channels),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: StagePalette.ink,
                          fontSize: 30,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    AppText(
                      l10n.outputBusLabel(bus, channels: facts.channels),
                      maxLines: 1,
                      style: const TextStyle(
                        color: StagePalette.dim,
                        fontSize: 19,
                      ),
                    ),
                  ],
                ),
              ),
              _MuteButton(
                muted: setup.muted,
                onTap: () =>
                    bloc.add(LooperOutputMuteChanged(bus, muted: !setup.muted)),
              ),
            ],
          ),
          _StereoMeters(bus: bus, stereo: stereo),
          Row(
            spacing: 10,
            children: [
              Expanded(
                child: _ValueBox(
                  key: Key('sound_output_level_$bus'),
                  label: l10n.routingOutputLevel,
                  value: soundLevelText(l10n, setup.level),
                  fraction: setup.level,
                  onFraction: (level) =>
                      bloc.add(LooperOutputLevelChanged(bus, level: level)),
                ),
              ),
              Expanded(
                child: _ValueBox(
                  key: Key('sound_output_balance_$bus'),
                  label: l10n.routingBalance,
                  value: soundBalanceText(l10n, setup.balance),
                  fraction: (setup.balance + 1) / 2,
                  onFraction: stereo
                      ? (fraction) => bloc.add(
                          LooperOutputBalanceChanged(
                            bus,
                            balance: fraction * 2 - 1,
                          ),
                        )
                      : null,
                ),
              ),
            ],
          ),
          Row(
            spacing: 14,
            children: [
              StageSegmented<bool>(
                options: [
                  (false, l10n.routingOutputStereo),
                  (true, l10n.routingOutputMono),
                ],
                value: setup.mono,
                onChanged: stereo
                    ? (mono) =>
                          bloc.add(LooperOutputMonoChanged(bus, mono: mono))
                    : null,
              ),
              const Spacer(),
              _OutputEffects(bus: bus, onEffects: onEffects),
            ],
          ),
        ],
      ),
    );
  }
}

/// An output's level in decibels: `0 dB` at unity, `-6 dB` at half, and
/// `-∞ dB` at nothing.
String soundLevelText(AppLocalizations l10n, double level) {
  if (level <= 0) return l10n.soundDb('-∞');
  final db = 20 * math.log(level) / math.ln10;
  final rounded = db.round();
  return l10n.soundDb(rounded == 0 ? '0' : '$rounded');
}

/// An output's balance: `Centre`, or how far left or right.
String soundBalanceText(AppLocalizations l10n, double balance) {
  final percent = (balance.abs() * 100).round();
  if (percent == 0) return l10n.soundCentre;
  return balance < 0
      ? l10n.routingPanLeftAmount(percent)
      : l10n.routingPanRightAmount(percent);
}

class _MuteButton extends StatelessWidget {
  const new({required this.muted, required this.onTap});

  final bool muted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final ink = muted ? StagePalette.band : StagePalette.soft;
    return StageTap(
      semanticLabel: l10n.soundMute,
      selected: muted,
      borderRadius: 10,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: muted ? StagePalette.ink : StagePalette.clear,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: muted ? StagePalette.ink : StagePalette.edge,
            width: 2,
          ),
        ),
        // The words and the glyph ease to their colour with the fill.
        child: TweenAnimationBuilder<Color?>(
          tween: ColorTween(end: ink),
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          builder: (context, color, _) => Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              StageGlyphView(
                glyph: StageGlyph.speakerOff,
                color: color ?? ink,
                size: 22,
                stroke: 2.2,
              ),
              AppText(
                l10n.soundMute,
                style: TextStyle(
                  color: color ?? ink,
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The output's L and R meters, 24 segments each.
class _StereoMeters extends StatelessWidget {
  const new({required this.bus, required this.stereo});

  final int bus;
  final bool stereo;

  @override
  Widget build(BuildContext context) => Column(
    spacing: 6,
    children: [
      _SegmentMeter(label: 'L', channel: 2 * bus),
      _SegmentMeter(label: 'R', channel: stereo ? 2 * bus + 1 : 2 * bus),
    ],
  );
}

class _SegmentMeter extends StatelessWidget {
  const new({required this.label, required this.channel});

  static const int segments = 24;

  final String label;
  final int channel;

  @override
  Widget build(BuildContext context) => Row(
    spacing: 10,
    children: [
      SizedBox(
        width: 18,
        child: AppText(
          label,
          style: const TextStyle(color: StagePalette.dim, fontSize: 16),
        ),
      ),
      Expanded(
        child: LiveMeter<int>(
          select: (levels) =>
              (peakMeterFill(meterPeak(levels.outputChannelPeak(channel))) *
                      segments)
                  .round(),
          builder: (_, lit) => Row(
            spacing: 3,
            children: [
              for (var i = 0; i < segments; i++)
                Expanded(
                  child: Container(
                    height: 14,
                    decoration: BoxDecoration(
                      color: i < lit
                          ? StagePalette.green
                          : StagePalette.meterTrack,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );
}

/// A Level or Balance box: its name and value. A drag across it changes the
/// value; with the encoder, a press opens a draft, a turn changes the value
/// and a press ends it (the console's rule for every value).
class _ValueBox extends StatefulWidget {
  const new({
    required this.label,
    required this.value,
    required this.fraction,
    required this.onFraction,
    super.key,
  });

  final String label;
  final String value;

  /// Where the value sits in its range, `0..1`.
  final double fraction;

  /// Sets a new place in the range, or null when it cannot change.
  final ValueChanged<double>? onFraction;

  /// One encoder detent.
  static const double step = 0.02;

  @override
  State<_ValueBox> createState() => _ValueBoxState();
}

class _ValueBoxState extends State<_ValueBox> {
  bool _drafting = false;

  void _set(double fraction) =>
      widget.onFraction?.call(fraction.clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    final onFraction = widget.onFraction;
    const step = _ValueBox.step;
    return LayoutBuilder(
      builder: (context, constraints) => Actions(
        actions: {
          EncoderTurnIntent: EncoderDraftAction(
            isDrafting: () => _drafting,
            onTurn: (delta) => _set(widget.fraction + delta * step),
          ),
        },
        child: Semantics(
          value: widget.value,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragUpdate: onFraction == null
                ? null
                : (details) => _set(
                    widget.fraction + details.delta.dx / constraints.maxWidth,
                  ),
            child: StageTap(
              semanticLabel: widget.label,
              borderRadius: 10,
              onTap: onFraction == null
                  ? null
                  : () => setState(() => _drafting = !_drafting),
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: (focused) {
                  if (!focused && _drafting) {
                    setState(() => _drafting = false);
                  }
                },
                child: Opacity(
                  opacity: onFraction == null ? 0.5 : 1,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    curve: Curves.easeOut,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: _drafting
                            ? StagePalette.sky
                            : StagePalette.tileEdge,
                        width: 2,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AppText(
                          widget.label,
                          style: const TextStyle(
                            color: StagePalette.dim,
                            fontSize: 16,
                          ),
                        ),
                        AppText(
                          widget.value,
                          maxLines: 1,
                          style: const TextStyle(
                            color: StagePalette.ink,
                            fontSize: 26,
                            fontWeight: FontWeight.w800,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// An output's chain as thumbnails, then `+`.
class _OutputEffects extends StatelessWidget {
  const new({required this.bus, required this.onEffects});

  final int bus;
  final void Function(FxDestination destination, {required bool add}) onEffects;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final destination = FxDestination.output(bus);
    final groups = fxChainGroups(watchFxChain(context, destination.address!));
    return Row(
      spacing: 8,
      children: [
        for (final group in groups.take(3))
          StageTap(
            semanticLabel: fxGroupName(l10n, group),
            borderRadius: 8,
            onTap: () => onEffects(destination, add: false),
            child: FxGroupChip(
              name: fxGroupName(l10n, group),
              audible: group.audible,
            ),
          ),
        FxAddCell(
          label: l10n.fxAddEffects,
          onTap: () => onEffects(destination, add: true),
        ),
      ],
    );
  }
}

/// The link to Input setup.
class _InputSetupCard extends StatelessWidget {
  const new({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return StageTap(
      key: const Key('sound_input_setup'),
      semanticLabel: l10n.soundInputSetup,
      borderRadius: 14,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: StagePalette.tileEdge, width: 2),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            AppText(
              '${l10n.soundInputSetup} ›',
              style: const TextStyle(
                color: StagePalette.ink,
                fontSize: 22,
                fontWeight: FontWeight.w800,
              ),
            ),
            AppText(
              l10n.soundInputSetupNote,
              style: const TextStyle(color: StagePalette.dim, fontSize: 17),
            ),
          ],
        ),
      ),
    );
  }
}
