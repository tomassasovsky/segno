import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/cubit/playhead_cubit.dart';
import 'package:companion/edit/pedals/track_boards.dart';
import 'package:companion/edit/pedals/view/track_pedal.dart';
import 'package:companion/edit/track/track_sound.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/pedal_look.dart';
import 'package:companion/pedals/dialogs/knobs_dialog.dart';
import 'package:companion/pedals/dialogs/pedal_shelf_dialog.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Shows every control of the pedal in [slot] of [track], for as long as it is
/// there.
Future<void> showKnobsDialog(
  BuildContext context, {
  required int track,
  required String slot,
}) => _show(
  context,
  track: track,
  slot: slot,
  child: _KnobsDialog(track: track, slot: slot),
);

/// Shows the pedals that there are, to put one on [track].
Future<void> showAddPedalDialog(BuildContext context, {required int track}) =>
    _show(
      context,
      track: track,
      child: _AddPedalDialog(track: track),
    );

/// The board of [track], and the pedal in [slot] of it.
({TakeBoard board, PedalInfo pedal})? _pedalIn(
  EditState state,
  int track,
  String slot,
) {
  if (state case EditReady(:final edit, :final pedals)) {
    final board = pedals.known.boardOf(edit.tracks[track]);
    for (final run in board?.board.runs ?? const <BoardRun>[]) {
      for (final pedal in run.pedals) {
        if (pedal.slot == slot) return (board: board!, pedal: pedal);
      }
    }
  }
  return null;
}

/// Shows [child] while the pedals of [track] show and can be changed, and the
/// one in [slot] is there: undoing can take it away.
Future<void> _show(
  BuildContext context, {
  required int track,
  required Widget child,
  String? slot,
}) => showCompanionDialog<void>(
  context: context,
  builder: (_) => MultiBlocProvider(
    providers: [
      BlocProvider.value(value: context.read<EditCubit>()),
      BlocProvider.value(value: context.read<PlayheadCubit>()),
    ],
    child: BlocListener<EditCubit, EditState>(
      listenWhen: (_, state) =>
          state is! EditReady ||
          !state.pedals.isConnected ||
          slot != null && _pedalIn(state, track, slot) == null,
      listener: (context, _) {
        final route = ModalRoute.of(context);
        // Its own button can have closed it already.
        if (route != null && route.isActive) {
          Navigator.of(context).removeRoute(route);
        }
      },
      child: child,
    ),
  ),
);

class const _KnobsDialog({required final int track, required final String slot})
    extends StatefulWidget {
  @override
  State<_KnobsDialog> createState() => _KnobsDialogState();
}

class _KnobsDialogState extends State<_KnobsDialog> {
  /// What shows. It stays while the dialog of one that is gone closes.
  late ({TakeBoard board, PedalInfo pedal}) _shown;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<EditCubit>();
    final _KnobsDialog(:track, :slot) = widget;
    final now = context
        .select<EditCubit, ({TakeBoard board, PedalInfo pedal})?>(
          (cubit) => _pedalIn(cubit.state, track, slot),
        );
    if (now != null) _shown = now;
    final (:board, :pedal) = _shown;
    return KnobsDialog(
      pedal: pedal,
      picture: TrackPedal(track: track, pedal: pedal, board: board),
      knobBuilder: (context, control) => TrackSound(
        track: track,
        builder: (context, sound) => PedalKnob(
          control: control,
          value: board.knobs.pedals[slot]?.values[control.index],
          color: pedal.light,
          sound: sound,
          onChanged: (setting) =>
              cubit.turnKnob(track, slot, control.index, setting),
          onEnd: cubit.release,
        ),
      ),
      actions: [
        RemovePedalButton(onRemove: () => cubit.removePedal(track, slot)),
      ],
    );
  }
}

class const _AddPedalDialog({required final int track})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => PedalShelfDialog(
    title: context.l10n.soundsAddPedal,
    groups: context.select<EditCubit, List<PedalGroup>>(
      (cubit) => switch (cubit.state) {
        EditReady(:final pedals) => pedals.shelf?.groups ?? const [],
        _ => const [],
      },
    ),
    onChosen: (look) {
      context.read<EditCubit>().addPedal(track, look);
      Navigator.pop(context);
    },
  );
}
