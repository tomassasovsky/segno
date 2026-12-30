import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/board/board_cables.dart';
import 'package:companion/sounds/board/board_plan.dart';
import 'package:companion/sounds/board/board_source.dart';
import 'package:companion/sounds/board/board_speaker.dart';
import 'package:companion/sounds/board/main_knob.dart';
import 'package:companion/sounds/board/pedal_look.dart';
import 'package:companion/sounds/board/pedal_picture.dart';
import 'package:companion/sounds/board/spot_look.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The pedals of the chosen track or input, on the cable from where it comes
/// from to the speaker. It scrolls sideways when they need more room.
class const SoundBoard({
  /// Adds a pedal at the end. The button is not there without it.
  final VoidCallback? onAdd,

  /// Shows every knob of a pedal. The button under each is not there without
  /// it.
  final ValueChanged<PedalInfo>? onAllKnobs,
  super.key,
}) extends StatelessWidget {
  /// What of [state] the board itself is made of.
  static Object _drawnOf(SoundsState state, CompanionColors colors) {
    final shown = state.inputs[state.shownInput];
    return (
      state.spot,
      state.board,
      state.pickedInput,
      state.tracks.length,
      state.isPlaying,
      state.colorOf(state.spot, colors),
      shown?.name,
      shown?.source,
    );
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _GlowPainter(
      context.select<SoundsCubit, Color>(
        (cubit) => cubit.state.colorOf(cubit.state.spot, context.colors),
      ),
    ),
    child: LayoutBuilder(
      builder: (context, constraints) => BlocBuilder<SoundsCubit, SoundsState>(
        // What a finger turns redraws itself.
        buildWhen: (previous, current) =>
            _drawnOf(previous, context.colors) !=
            _drawnOf(current, context.colors),
        builder: (context, state) => state.spot == null
            ? const SizedBox.expand()
            : _Board(
                // Another board starts from its left end, and a finger does
                // not turn the next one's speaker.
                key: ValueKey(state.spot),
                size: constraints.biggest,
                state: state,
                onAdd: onAdd,
                onAllKnobs: onAllKnobs,
              ),
      ),
    ),
  );
}

class const _Board({
  required final Size size,
  required final SoundsState state,
  required final VoidCallback? onAdd,
  required final ValueChanged<PedalInfo>? onAllKnobs,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final color = state.colorOf(state.spot, context.colors);
    final pedals = state.pedals;
    final text = MediaQuery.textScalerOf(context);
    final sliderHeight = math.max(
      context.scale(44),
      text.scale(context.type.value.fontSize!) * 1.35 + context.scale(23),
    );
    final speaker = SpeakerSizes.of(
      context,
      boardHeight: size.height,
      tracks: state.input == null ? 0 : state.tracks.length,
    );
    final plan = BoardPlan.of(
      size,
      kinds: [for (final pedal in pedals) pedal.faceKind],
      speakerHeight: speaker.height,
      cabinet: speaker.cabinet,
      // The slider, and the button under it.
      under: sliderHeight + context.scale(42),
      hasAdd: onAdd != null,
    );
    final shown = state.inputs[state.shownInput];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(
        width: plan.width,
        height: size.height,
        child: Stack(
          children: [
            Positioned(
              left: plan.source.left,
              top: plan.source.top,
              width: plan.source.width,
              child: BoardSource(
                icon: shown?.source.icon ?? CompanionIcons.loop,
                name: shown?.name ?? l10n.soundsLoop,
                color: color,
                size: plan.source.width,
              ),
            ),
            for (final (index, pedal) in pedals.indexed)
              Positioned.fromRect(
                key: ValueKey(('pedal', pedal.slot)),
                rect: plan.pedals[index],
                child: _Pedal(pedal: pedal),
              ),
            Positioned.fill(
              child: BoardCables(
                plan: plan,
                color: color,
                isRunning: state.isPlaying,
              ),
            ),
            for (final (index, pedal) in pedals.indexed)
              Positioned(
                key: ValueKey(('knob', pedal.slot)),
                left: plan.pedals[index].left - plan.beside[index],
                top: plan.sliders,
                width: plan.pedals[index].width + plan.beside[index] * 2,
                child: Column(
                  children: [
                    if (pedal.mainControl case final control?)
                      SizedBox(
                        height: sliderHeight,
                        child: MainKnob(
                          pedal: pedal,
                          control: control,
                          color: color,
                        ),
                      ),
                    if (onAllKnobs case final onAllKnobs?)
                      CompanionTap(
                        onTap: () => onAllKnobs(pedal),
                        label: l10n.soundsEveryKnob(pedal.name),
                        radius: context.spacing.pill,
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              l10n.soundsAllKnobs,
                              style: context.type.small.copyWith(
                                color: context.colors.dim,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            if (onAdd case final onAdd?)
              Positioned.fromRect(
                rect: plan.add,
                child: _AddPedal(
                  isAlone: pedals.isEmpty,
                  color: color,
                  onTap: onAdd,
                ),
              ),
            Positioned(
              left: plan.speaker.dx,
              top: plan.speaker.dy,
              width: BoardPlan.speakerWidth,
              child: BoardSpeaker(sizes: speaker, color: color),
            ),
          ],
        ),
      ),
    );
  }
}

class const _Pedal({required final PedalInfo pedal}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final settings = context.select<SoundsCubit, PedalSettings?>(
      (cubit) => cubit.state.settingsOf(pedal),
    );
    return PedalSwitch(
      name: pedal.name,
      face: pedal.face(settings),
      isOn: settings?.on ?? false,
      onTap: () => context.read<SoundsCubit>().switchPedal(pedal),
    );
  }
}

/// The button at the end of the pedals, which is where they start when there
/// are none.
class const _AddPedal({
  required final bool isAlone,
  required final Color color,
  required final VoidCallback onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final words = context.l10n.soundsAddPedal;
    if (!isAlone) {
      return CompanionTap(
        onTap: onTap,
        label: words,
        radius: context.spacing.pill,
        ground: context.colors.raised,
        child: Center(
          child: CompanionIcon(
            CompanionIcons.add,
            size: 22,
            color: context.colors.ink,
          ),
        ),
      );
    }
    return CompanionTap(
      onTap: onTap,
      label: words,
      radius: 18,
      child: DashedBox(
        radius: 18,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 10,
          children: [
            CompanionIcon(CompanionIcons.add, size: 30, color: color),
            Text(
              words,
              textAlign: TextAlign.center,
              style: context.type.button.copyWith(color: context.colors.sub),
            ),
          ],
        ),
      ),
    );
  }
}

/// A little light in the colour of the page behind the board.
class const _GlowPainter(final Color color) extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas
      ..save()
      ..translate(size.width * .5, size.height * .46)
      ..scale(size.width * .5, size.height * .46)
      ..drawCircle(
        Offset.zero,
        1,
        Paint()
          ..shader = ui.Gradient.radial(Offset.zero, 1, [
            color.withValues(alpha: .15),
            color.withValues(alpha: 0),
          ]),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_GlowPainter oldDelegate) => color != oldDelegate.color;
}
