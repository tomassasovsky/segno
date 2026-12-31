import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/grid/track_rows.dart';
import 'package:companion/edit/pedals/edit_pedals.dart';
import 'package:companion/edit/pedals/track_boards.dart';
import 'package:companion/edit/pedals/view/show_pedals_dialog.dart';
import 'package:companion/edit/pedals/view/track_pedal.dart';
import 'package:companion/edit/track/track_sound.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/board_cable.dart';
import 'package:companion/pedals/board/board_glow.dart';
import 'package:companion/pedals/board/board_speaker.dart';
import 'package:companion/pedals/board/pedal_board.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The pedals of a [track], which it has for the whole song.
class const TrackPedalBoard({
  required final int track,

  /// Whether it says here that a new sound waits.
  final bool saysWaiting = true,
  super.key,
}) extends StatefulWidget {
  @override
  State<TrackPedalBoard> createState() => _TrackPedalBoardState();
}

class _TrackPedalBoardState extends State<TrackPedalBoard> {
  /// From here on there is room over the pedals.
  static const double _roomy = 420;

  /// The input whose cable the player chose, for a track that several record
  /// to.
  int? _input;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final TrackPedalBoard(:track, :saysWaiting) = widget;
    final (edit, pedals) = context.select<EditCubit, (TakeEdit, EditPedals)>((
      cubit,
    ) {
      final ready = cubit.state as EditReady;
      return (ready.edit, ready.pedals);
    });
    final board = pedals.known.boardOf(edit.tracks[track]);
    final cable = BoardCable(board: board?.board, picked: _input);
    final color = trackColor(context, edit, track);
    final side = scale(context.isWide ? 20 : 14);
    final isAway = !pedals.isConnected && !pedals.isLoading;
    final hasNote =
        isAway || saysWaiting && (pedals.coming[track]?.isWaiting ?? false);
    return BoardGlow(
      color: color,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          side,
          0,
          side,
          scale(context.isWide ? 18 : 14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (cable.inputs.length > 1)
              _Inputs(
                inputs: cable.inputs,
                picked: cable.input!,
                onPicked: (input) => setState(() => _input = input),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // On a low board the note would lie over the pedals.
                  final isRoomy = constraints.maxHeight >= scale(_roomy);
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Column(
                        children: [
                          if (hasNote && !isRoomy)
                            Padding(
                              padding: EdgeInsets.only(bottom: scale(4)),
                              child: _Note(isLocked: isAway),
                            )
                          else
                            const SizedBox.shrink(),
                          if (board != null)
                            Expanded(
                              child: LayoutBuilder(
                                builder: (context, constraints) => _Board(
                                  // Another one starts from its left end.
                                  key: ValueKey(cable.input),
                                  size: constraints.biggest,
                                  edit: edit,
                                  track: track,
                                  board: board,
                                  cable: cable,
                                  pedals: pedals,
                                  color: color,
                                ),
                              ),
                            ),
                        ],
                      ),
                      if (hasNote && isRoomy)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: scale(-4),
                          child: _Note(isLocked: isAway),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Which input the cable that shows is of.
class const _Inputs({
  required final List<int> inputs,
  required final int picked,
  required final ValueChanged<int> onPicked,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: Semantics(
      container: true,
      explicitChildNodes: true,
      label: context.l10n.soundsWhoseCable,
      child: CompanionSegmented<int>(
        segments: {for (final input in inputs) input: '${input + 1}'},
        selected: picked,
        onSelected: onPicked,
      ),
    ),
  );
}

/// Why the pedals under it cannot be changed, or are not heard yet: there is no
/// console, or it records before it makes their sound.
class const _Note({required final bool isLocked}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final color = context.colors.label;
    return IgnorePointer(
      child: Semantics(
        liveRegion: true,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: scale(8),
          children: [
            if (isLocked)
              CompanionIcon(
                CompanionIcons.locked,
                size: scale(17),
                color: color,
              ),
            Flexible(
              child: Text(
                isLocked ? l10n.editPedalsConnect : l10n.editWaitsForRecording,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: context.type.label.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class const _Board({
  required final Size size,
  required final TakeEdit edit,
  required final int track,
  required final TakeBoard board,
  required final BoardCable cable,
  required final EditPedals pedals,
  required final Color color,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final cubit = context.read<EditCubit>();
    final sizes = SpeakerSizes.of(context, boardHeight: size.height);
    final EditTrack(:name, :isLive) = edit.tracks[track];
    final isLocked = !pedals.isConnected;
    final hasShelf = pedals.shelf?.groups.isNotEmpty ?? false;
    return PedalBoard(
      size: size,
      pedals: cable.pedals,
      // An input has its own name, as on the Sounds tab.
      sourceIcon: isLive ? CompanionIcons.microphone : CompanionIcons.loop,
      sourceName: isLive ? name : context.l10n.soundsLoop,
      speaker: _Speaker(edit: edit, track: track, sizes: sizes, color: color),
      speakerSizes: sizes,
      color: color,
      isRunning: context.select<EditCubit, bool>(
        (cubit) => (cubit.state as EditReady).isPlaying,
      ),
      onAdd: isLocked || !hasShelf
          ? null
          : () => showAddPedalDialog(context, track: track),
      onAllKnobs: isLocked
          ? null
          : (pedal) => showKnobsDialog(context, track: track, slot: pedal.slot),
      onMove: isLocked
          ? null
          : (pedal, to) =>
                cubit.movePedal(track, pedal, to, input: cable.input),
      pedalBuilder: (context, pedal, {required isLifted}) => TrackPedal(
        track: track,
        pedal: pedal,
        board: board,
        isLocked: isLocked,
        isLifted: isLifted,
      ),
      knobBuilder: (context, pedal, control) => TrackPedalKnob(
        track: track,
        pedal: pedal,
        control: control,
        board: board,
        color: color,
        isLocked: isLocked,
      ),
    );
  }
}

/// How loud the track is in the song, and where.
class const _Speaker({
  required final TakeEdit edit,
  required final int track,
  required final SpeakerSizes sizes,
  required final Color color,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final cubit = context.read<EditCubit>();
    final EditTrack(:name, :level, :pan) = edit.tracks[track];
    return BoardSpeaker(
      sizes: sizes,
      level: TrackSound(
        track: track,
        builder: (context, sound) => SpeakerLevel(
          sizes: sizes,
          color: color,
          name: name,
          gain: level,
          hasBoost: true,
          sound: sound,
          onChanged: (gain) =>
              cubit.turn((edit) => edit.mixTrack(track, level: gain)),
          onEnd: cubit.release,
        ),
      ),
      pan: TrackSound(
        track: track,
        builder: (context, sound) => SpeakerPan(
          color: color,
          name: name,
          pan: pan,
          sound: sound,
          onChanged: (pan) =>
              cubit.turn((edit) => edit.mixTrack(track, pan: pan)),
          onEnd: cubit.release,
        ),
      ),
    );
  }
}
