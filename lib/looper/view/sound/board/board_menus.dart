import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/sound/board/board_around.dart';
import 'package:segno/looper/view/sound/board/board_controls.dart';
import 'package:segno/looper/view/sound/board/board_edits.dart';
import 'package:segno/looper/view/sound/board/board_footswitch.dart';
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/looper/view/sound/board/board_pedals.dart';
import 'package:segno/looper/view/sound/board/board_popovers.dart';
import 'package:segno/looper/view/sound/board/board_reads.dart';
import 'package:segno/looper/view/sound/board/board_through.dart';
import 'package:segno/looper/view/sound/board/board_trails.dart';

/// The small menus of the page.
enum BoardMenu {
  /// Where it plays.
  outputs,

  /// What comes in.
  source,

  /// The positions of a control.
  choice,

  /// Monitor through track.
  through,

  /// Whether echoes ring out after Stop.
  trails,

  /// The footswitch of the pedal seen close up.
  footswitch,

  /// The footswitch of the whole board.
  wholeFootswitch,
}

/// The menu [menu] beside what opened it, for the board of [spot].
class BoardMenuPlace extends StatelessWidget {
  /// Creates a [BoardMenuPlace].
  const new({
    required this.menu,
    required this.open,
    required this.spot,
    required this.edits,
    required this.trails,
    required this.pedal,
    required this.footswitchAt,
    required this.control,
    required this.onDown,
    required this.onRename,
    required this.onPick,
    required this.onDone,
    super.key,
  });

  /// Which menu.
  final BoardMenu menu;

  /// Whether it is open.
  final bool open;

  /// Whose board it is.
  final ChainSpot spot;

  /// What it changes.
  final BoardEdits edits;

  /// What Trails is set to, or null with no pedals.
  final BoardTrails? trails;

  /// The pedal seen close up, or null.
  final BoardPedal? pedal;

  /// The middle of the button that opens the footswitches, across.
  final double footswitchAt;

  /// The control whose positions show, or null.
  final BoardControl? control;

  /// Told a finger went down on it.
  final VoidCallback onDown;

  /// Asks for another name for the input.
  final VoidCallback onRename;

  /// Told which position was picked.
  final ValueChanged<int> onPick;

  /// Closes it.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final spot = this.spot;
    final control = this.control;
    switch (menu) {
      case BoardMenu.outputs:
        final input = _inputOf(spot);
        final count = watchOutputs(
          context,
          watchHeardMask(context, spot) ?? 0,
        ).length;
        final height =
            24.0 +
            (count == 0 ? 54 : (count * 84).clamp(0, 504)) +
            (input == null ? 0 : 142);
        final under = (input == null ? 300 : 150) + 330.0;
        return Positioned(
          right: 48,
          top: under < 864 - height ? under : 864 - height,
          child: Listener(
            onPointerDown: (_) => onDown(),
            child: BoardPopover(
              open: open,
              origin: Alignment.topCenter,
              child: _Outputs(spot: spot, input: input, edits: edits),
            ),
          ),
        );
      case BoardMenu.source:
        final input = _inputOf(spot);
        return Positioned(
          left: 250,
          top: input == null ? 130 : 300,
          child: Listener(
            onPointerDown: (_) => onDown(),
            child: BoardPopover(
              open: open,
              origin: const Alignment(-1, -0.4),
              child: input != null
                  ? _PluggedIn(
                      input: input,
                      edits: edits,
                      onRename: onRename,
                      onDone: onDone,
                    )
                  : _RecordsFrom(track: spot.destination.index, edits: edits),
            ),
          ),
        );
      case BoardMenu.through:
        return Positioned(
          right: 1920 - boardThroughPlace.left + 16,
          top: boardThroughPlace.center.dy - 200,
          height: 400,
          child: Align(
            alignment: Alignment.centerRight,
            child: Listener(
              onPointerDown: (_) => onDown(),
              child: BoardPopover(
                open: open,
                origin: Alignment.centerRight,
                width: boardThroughMenuWidth,
                child: BoardThroughMenu(
                  channel: spot.destination.index,
                  edits: edits,
                ),
              ),
            ),
          ),
        );
      case BoardMenu.trails:
        return Positioned.fromRect(
          rect: boardTrailsMenuPlace,
          child: Listener(
            onPointerDown: (_) => onDown(),
            child: BoardPopover(
              open: open,
              origin: const Alignment(1, -0.37),
              tip: (edge: AxisDirection.right, at: 68),
              child: BoardTrailsMenu(
                trails: trails,
                onPick: (on) => edits.setTrails(spot.destination.index, on: on),
              ),
            ),
          ),
        );
      case BoardMenu.footswitch:
        final pedal = this.pedal;
        if (pedal == null) return const SizedBox.shrink();
        const place = boardFootswitchMenuPlace;
        final at = (footswitchAt - place.left).clamp(42.0, place.width - 42);
        return Positioned.fromRect(
          rect: place,
          child: Listener(
            onPointerDown: (_) => onDown(),
            child: BoardPopover(
              open: open,
              origin: Alignment(at / place.width * 2 - 1, 1),
              tip: (edge: AxisDirection.down, at: at),
              child: BoardFootswitchMenu(
                target: boardFootswitchTarget(pedal),
                name: fxBlockName(context.l10n, pedal.fx),
                edits: edits,
              ),
            ),
          ),
        );
      case BoardMenu.wholeFootswitch:
        final place = boardWholeFootswitchMenuPlace(footswitchAt);
        final at = (footswitchAt - place.left).clamp(42.0, place.width - 42);
        return Positioned.fromRect(
          rect: place,
          child: Listener(
            onPointerDown: (_) => onDown(),
            child: BoardPopover(
              open: open,
              origin: Alignment(at / place.width * 2 - 1, -1),
              tip: (edge: AxisDirection.up, at: at),
              child: BoardFootswitchMenu(
                target: FxChainTarget(spot.destination.address!),
                name: watchSpotName(context, spot),
                edits: edits,
              ),
            ),
          ),
        );
      case BoardMenu.choice:
        return Positioned(
          right: 48,
          top: 130,
          bottom: 230,
          child: Align(
            alignment: Alignment.centerRight,
            child: Listener(
              onPointerDown: (_) => onDown(),
              child: BoardPopover(
                open: open,
                origin: Alignment.centerRight,
                width: null,
                child: control == null || !control.isChoice
                    ? const SizedBox.shrink()
                    : BoardChoiceMenu(
                        title: control.label,
                        choices: control.choices(context.l10n),
                        position: control.position,
                        onPick: onPick,
                      ),
              ),
            ),
          ),
        );
    }
  }
}

int? _inputOf(ChainSpot spot) =>
    spot.destination.kind == FxDestinationKind.liveInput
    ? spot.destination.index
    : null;

class _Outputs extends StatelessWidget {
  const new({required this.spot, required this.input, required this.edits});

  final ChainSpot spot;
  final int? input;
  final BoardEdits edits;

  @override
  Widget build(BuildContext context) {
    final input = this.input;
    final heard = watchHeardMask(context, spot) ?? 0;
    final before = watchSpotMask(context, spot) ?? 0;
    return BoardOutputsMenu(
      outputs: [
        for (final (:bus, :name, :here) in watchOutputs(context, heard))
          (
            bus: bus,
            name: name,
            here: here,
            glyph: boardOutputGlyph(name),
            on: outputMaskDrivesBus(heard, bus),
          ),
      ],
      onOutput: (bus) => edits.setOutputs(
        spot,
        toggledBusMask(
          heard,
          bus,
          channels: SoundRig.of(context.read<LooperBloc>().state)
              .outputChannels,
        ),
        before: before,
      ),
      heard: input == null
          ? null
          : context.select<MonitorCubit, MonitorMode>(
              (c) => c.state.forInput(input).mode,
            ),
      onHeard: input == null ? null : (mode) => edits.setHeard(input, mode),
    );
  }
}

class _PluggedIn extends StatelessWidget {
  const new({
    required this.input,
    required this.edits,
    required this.onRename,
    required this.onDone,
  });

  final int input;
  final BoardEdits edits;
  final VoidCallback onRename;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final glyph = watchInputGlyph(context, input);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BoardPopoverTitle(l10n.boardPluggedIn),
        for (final (each, name) in [
          (BoardGlyph.mic, l10n.boardVocalMic),
          (BoardGlyph.guitar, l10n.boardGuitar),
          (BoardGlyph.keys, l10n.boardPiano),
        ])
          BoardPopoverRow(
            key: ValueKey(('board_plugged', each)),
            glyph: each,
            label: name,
            on: glyph == each,
            onTap: () {
              unawaited(edits.plugged(input, name));
              onDone();
            },
          ),
        BoardPopoverRow(
          key: const Key('board_rename'),
          glyph: BoardGlyph.pen,
          label: l10n.boardAnotherName,
          on: false,
          onTap: onRename,
        ),
      ],
    );
  }
}

class _RecordsFrom extends StatelessWidget {
  const new({required this.track, required this.edits});

  final int track;
  final BoardEdits edits;

  @override
  Widget build(BuildContext context) {
    final sources = context
        .select<LooperBloc, List<({int input, bool on, bool can})>>((b) {
          final rig = SoundRig.of(b.state);
          final route = TrackRoute.of(b.state, track);
          return [
            for (final source in [...rig.inputs, ...rig.instruments])
              (
                input: source.input,
                on: route.inputs.contains(source.input),
                can: route.canSwitch(source.input),
              ),
            for (final input in rig.missingFrom(route))
              // Half a stereo pair is among the inputs above.
              if (!rig.inputs.any((source) => source.input == input))
                (input: input, on: true, can: route.canSwitch(input)),
          ];
        });
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 700),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BoardPopoverTitle(context.l10n.boardRecordsFrom),
          Flexible(
            child: ScrollEdgeFade(
              axis: Axis.vertical,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (:input, :on, :can) in sources)
                      BoardPopoverRow(
                        key: Key('board_from_$input'),
                        glyph: watchInputGlyph(context, input),
                        label: watchInputName(context, input),
                        note: watchInputNote(context, input),
                        on: on,
                        onTap: can
                            ? () => edits.setRecords(track, input, on: !on)
                            : null,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
