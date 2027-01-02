import 'package:companion/common/input_picture.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/pedals/board/board_glow.dart';
import 'package:companion/pedals/board/board_speaker.dart';
import 'package:companion/pedals/board/main_knob.dart';
import 'package:companion/pedals/board/pedal_board.dart';
import 'package:companion/pedals/board/pedal_look.dart';
import 'package:companion/pedals/board/pedal_picture.dart';
import 'package:companion/sounds/board/own_outputs_note.dart';
import 'package:companion/sounds/board/records_to.dart';
import 'package:companion/sounds/board/spot_look.dart';
import 'package:companion/sounds/board/spot_sound.dart';
import 'package:companion/sounds/board/stereo_or_mono.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The pedals of the chosen one, on the cable from where it comes from to the
/// speaker. It scrolls sideways when they need more room.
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
      (state.spot, state.session),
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
  Widget build(BuildContext context) => BoardGlow(
    color: context.select<SoundsCubit, Color>(
      (cubit) => cubit.state.colorOf(cubit.state.spot, context.colors),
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
                // not turn the next one's speaker or carry a pedal into it.
                key: ValueKey((state.spot, state.session)),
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
  /// Over the outputs, under the pan.
  static const double _overOutputs = 4;

  @override
  Widget build(BuildContext context) {
    final color = state.colorOf(state.spot, context.colors);
    final hasOutputs = context.select<OutputsCubit, bool>(
      (cubit) => cubit.state.hasOutputs,
    );
    final outputsHeight = hasOutputs
        ? OutputsPill.heightOf(context) + _overOutputs
        : 0.0;
    final spot = state.spot!;
    final sizes = SpeakerSizes.of(
      context,
      boardHeight: size.height,
      hasControls: spot.stage != BoardStage.allTracks,
      below: switch (spot.stage) {
        BoardStage.input =>
          outputsHeight +
              RecordsTo.heightOf(context, tracks: state.tracks.length),
        BoardStage.track || BoardStage.loop => outputsHeight,
        BoardStage.allTracks => OwnOutputsNote.heightOf(context),
        BoardStage.output => outputsHeight + StereoOrMono.heightOf(context),
      },
    );
    final shown = state.inputs[state.shownInput];
    final l10n = context.l10n;
    return PedalBoard(
      size: size,
      pedals: state.cable.pedals,
      sourceIcon:
          shown?.source.icon ??
          switch (spot.stage) {
            BoardStage.allTracks ||
            BoardStage.output => CompanionIcons.allTracks,
            BoardStage.input ||
            BoardStage.track ||
            BoardStage.loop => CompanionIcons.loop,
          },
      sourceName:
          shown?.name ??
          switch (spot.stage) {
            BoardStage.allTracks => l10n.soundsAllTracks,
            BoardStage.output => l10n.soundsEverything,
            BoardStage.input ||
            BoardStage.track ||
            BoardStage.loop => l10n.soundsLoop,
          },
      speaker: _Speaker(
        sizes: sizes,
        color: color,
        spot: spot,
        hasOutputs: hasOutputs,
      ),
      speakerSizes: sizes,
      color: color,
      isRunning: state.isPlaying,
      onAdd: onAdd,
      onAllKnobs: onAllKnobs,
      onMove: context.read<SoundsCubit>().movePedal,
      pedalBuilder: (context, pedal, {required isLifted}) =>
          _Pedal(pedal: pedal, isLifted: isLifted),
      knobBuilder: (context, pedal, control) =>
          _Knob(pedal: pedal, control: control),
    );
  }
}

/// The speaker of the chosen one, with the outputs it plays in and the tracks
/// that an input records to. An output has what plays in it, and all tracks
/// have nothing to turn.
class const _Speaker({
  required final SpeakerSizes sizes,
  required final Color color,
  required final BoardPlace spot,
  required final bool hasOutputs,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final BoardPlace(:stage, :index) = spot;
    if (stage == BoardStage.allTracks) {
      return StillSpeaker(
        sizes: sizes,
        color: color,
        below: const OwnOutputsNote(),
      );
    }
    return BoardSpeaker(
      sizes: sizes,
      level: _Level(
        sizes: sizes,
        color: color,
        // A track goes over 0 dB, and the others up to it.
        hasBoost: stage == BoardStage.track,
      ),
      pan: _Pan(color: color),
      below: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasOutputs) ...[
            const SizedBox(height: _Board._overOutputs),
            SizedBox(
              height: OutputsPill.heightOf(context),
              child: switch (stage) {
                BoardStage.output => PlaysHereButton(output: index),
                BoardStage.input => PlaysInButton(
                  source: PlaySource.input(index),
                ),
                _ => PlaysInButton(source: PlaySource.track(index)),
              },
            ),
          ],
          if (stage == BoardStage.input)
            Expanded(child: RecordsTo(color: color)),
          if (stage == BoardStage.output) const Expanded(child: StereoOrMono()),
        ],
      ),
    );
  }
}

class const _Level({
  required final SpeakerSizes sizes,
  required final Color color,

  /// Whether it goes over 0 dB.
  required final bool hasBoost,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final cubit = context.read<SoundsCubit>();
    final (name, gain) = context.select<SoundsCubit, (String, double?)>(
      (cubit) => (cubit.state.nameIn(context.l10n), cubit.state.gain),
    );
    return SpotSound(
      builder: (context, sound) => SpeakerLevel(
        sizes: sizes,
        color: color,
        name: name,
        gain: gain,
        hasBoost: hasBoost,
        sound: sound,
        onChanged: cubit.turnLevel,
        onEnd: cubit.releaseLevel,
      ),
    );
  }
}

class const _Pan({required final Color color}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final cubit = context.read<SoundsCubit>();
    final (name, pan) = context.select<SoundsCubit, (String, double?)>(
      (cubit) => (cubit.state.nameIn(context.l10n), cubit.state.pan),
    );
    return SpotSound(
      builder: (context, sound) => SpeakerPan(
        color: color,
        name: name,
        pan: pan,
        sound: sound,
        onChanged: cubit.turnPan,
        onEnd: cubit.releasePan,
      ),
    );
  }
}

class const _Knob({
  required final PedalInfo pedal,
  required final PedalControl control,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final cubit = context.read<SoundsCubit>();
    final (value, isOn) = context.select<SoundsCubit, (KnobValue?, bool)>((
      cubit,
    ) {
      final settings = cubit.state.settingsOf(pedal);
      return (settings?.values[control.index], settings?.on ?? false);
    });
    return SpotSound(
      builder: (context, sound) => MainKnob(
        pedal: pedal,
        control: control,
        value: value,
        isOn: isOn,
        color: pedal.light,
        sound: sound,
        onChanged: (setting) => cubit.turnKnob(pedal, control, setting),
        onEnd: () => cubit.releaseKnob(pedal, control),
      ),
    );
  }
}

class const _Pedal({
  required final PedalInfo pedal,
  required final bool isLifted,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final settings = context.select<SoundsCubit, PedalSettings?>(
      (cubit) => cubit.state.settingsOf(pedal),
    );
    return PedalSwitch(
      name: pedal.name,
      face: pedal.face(settings),
      isOn: settings?.on ?? false,
      isLifted: isLifted,
      onTap: () => context.read<SoundsCubit>().switchPedal(pedal),
    );
  }
}
