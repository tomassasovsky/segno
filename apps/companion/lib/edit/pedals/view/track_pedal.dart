import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/cubit/playhead_cubit.dart';
import 'package:companion/edit/edit_places.dart';
import 'package:companion/edit/pedals/track_boards.dart';
import 'package:companion/edit/track/track_sound.dart';
import 'package:companion/pedals/board/main_knob.dart';
import 'package:companion/pedals/board/pedal_look.dart';
import 'package:companion/pedals/board/pedal_picture.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Tells whether the pedal in [slot] is on where the music is: a foot can have
/// pressed it in the middle of the song.
class const PedalAtPlayhead({
  required final int track,
  required final String slot,
  required final TakeBoard board,
  required final Widget Function(BuildContext context, {required bool isOn})
  builder,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final edit = context.select<EditCubit, TakeEdit>(
      (cubit) => (cubit.state as EditReady).edit,
    );
    return builder(
      context,
      isOn: context.select<PlayheadCubit, bool>(
        (playhead) =>
            board.isOnAt(edit.heardFrame(playhead.state, track), slot),
      ),
    );
  }
}

/// A [pedal] of a [track]. A tap switches it for the whole song.
class const TrackPedal({
  required final int track,
  required final PedalInfo pedal,
  required final TakeBoard board,

  /// Whether nobody can switch it.
  final bool isLocked = false,

  /// Whether a finger carries it.
  final bool isLifted = false,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final PedalInfo(:slot, :name) = pedal;
    return PedalAtPlayhead(
      track: track,
      slot: slot,
      board: board,
      builder: (context, {required isOn}) => PedalSwitch(
        name: name,
        face: pedal.face(
          PedalSettings(
            on: isOn,
            values: board.knobs.pedals[slot]?.values ?? const {},
          ),
        ),
        isOn: isOn,
        isLifted: isLifted,
        onTap: isLocked
            ? null
            : () => context.read<EditCubit>().switchPedal(
                track,
                slot,
                column: context.read<PlayheadCubit>().state,
              ),
      ),
    );
  }
}

/// The [control] under a [pedal] of a [track], in the [color] of that.
class const TrackPedalKnob({
  required final int track,
  required final PedalInfo pedal,
  required final PedalControl control,
  required final TakeBoard board,
  required final Color color,
  required final bool isLocked,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final cubit = context.read<EditCubit>();
    final PedalInfo(:slot) = pedal;
    final PedalControl(:index) = control;
    return PedalAtPlayhead(
      track: track,
      slot: slot,
      board: board,
      builder: (context, {required isOn}) => TrackSound(
        track: track,
        builder: (context, sound) => MainKnob(
          pedal: pedal,
          control: control,
          value: board.knobs.pedals[slot]?.values[index],
          // One that cannot be turned is dim already.
          isOn: isOn || isLocked,
          color: color,
          sound: sound,
          onChanged: isLocked
              ? null
              : (setting) => cubit.turnKnob(track, slot, index, setting),
          onEnd: cubit.release,
        ),
      ),
    );
  }
}
