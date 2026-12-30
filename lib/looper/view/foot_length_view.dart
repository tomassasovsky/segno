import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_length.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/looper/view/loop_count_words.dart';
import 'package:segno/theme/theme.dart';

/// The notice for a Multiply / Divide that changed nothing.
String footLengthRefusalText(
  AppLocalizations l10n,
  FootLengthRefusal refusal,
) => switch (refusal) {
  FootLengthRefusal.empty => l10n.footLengthEmpty,
  FootLengthRefusal.busy => l10n.footLengthBusy,
  FootLengthRefusal.incompatible => l10n.footLengthIncompatible,
  FootLengthRefusal.oddBeats => l10n.footLengthOddBeats,
  FootLengthRefusal.capacity => l10n.footLengthCapacity,
  FootLengthRefusal.failed => l10n.footLengthFailure,
};

/// The Multiply and Divide foot modes on the stage (`STAGE / Multiply foot
/// mode`, `STAGE / Divide foot mode`): a track pedal selects its loop, whose
/// column shows its length in bars and what Clear (and in Divide, Undo) will
/// leave; the other columns dim. Speed and pitch never change.
class FootLengthView extends StatelessWidget {
  /// Creates a [FootLengthView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final mode = context.select<ControlCubit, InteractionMode>(
      (cubit) => cubit.state.mode,
    );
    final bank = context.select<ControlCubit, int>(
      (cubit) => cubit.state.activeBank,
    );
    final cursor = context.select<ControlCubit, int>(
      (cubit) => cubit.state.cursor,
    );
    final projection = context.select<LooperBloc, FootLengthProjection>(
      (bloc) => projectFootLength(bloc.state, bank: bank, cursor: cursor),
    );
    final tracks = context.watch<TracksCubit>().state;
    final l10n = context.l10n;
    final control = context.read<ControlCubit>();
    final divide = mode == InteractionMode.divide;
    final selected = projection.selected;
    final name = l10n.displayTrackName(
      tracks.nameOf(selected.channel),
      selected.channel,
    );
    final contacts = FootContacts(
      pressed: control.footLengthPressed,
      released: control.footLengthReleased,
      cancelled: control.footLengthCancelled,
      activate: (button, {hold = false}) => hold
          ? control.holdFootLengthPedal(button)
          : control.activateFootLengthPedal(button),
    );
    final halves = _Halves.of(l10n, selected);
    final strip = {
      PedalButton.mode: FootPedal(
        button: PedalButton.mode,
        press: l10n.actionModeExit,
      ),
      if (divide) ...{
        PedalButton.undo: FootPedal(
          button: PedalButton.undo,
          press: l10n.footLengthKeep(halves.first),
          hold: l10n.footPedalUndo,
          pressAvailable: selected.available,
          holdAvailable: selected.canUndo,
          enabled: projection.usable(PedalButton.undo, mode),
        ),
        PedalButton.clear: FootPedal(
          button: PedalButton.clear,
          press: l10n.footLengthKeep(halves.last),
          pressAvailable: selected.available,
          enabled: projection.usable(PedalButton.clear, mode),
        ),
      } else
        PedalButton.clear: FootPedal(
          button: PedalButton.clear,
          press: l10n.footLengthDoubleOf(name),
          pressAvailable: selected.available,
          enabled: projection.usable(PedalButton.clear, mode),
        ),
    };
    return FootStage(
      key: const Key('foot_length_view'),
      body: FootColumns(
        children: [
          for (var slot = 0; slot < 4; slot++)
            _LengthColumn(
              key: ValueKey(projection.channelAt(slot)),
              slot: slot,
              track: projection.trackAt(slot),
              selected: projection.channelAt(slot) == projection.cursor,
              divide: divide,
              mode: mode,
              name: l10n.displayTrackName(
                tracks.nameOf(projection.channelAt(slot)),
                projection.channelAt(slot),
              ),
              contacts: contacts,
            ),
        ],
      ),
      strip: FootStrip(pedals: strip, mode: mode, contacts: contacts),
    );
  }
}

class _LengthColumn extends StatelessWidget {
  const new({
    required this.slot,
    required this.track,
    required this.selected,
    required this.divide,
    required this.mode,
    required this.name,
    required this.contacts,
    super.key,
  });

  final int slot;
  final FootLengthTrack track;
  final bool selected;
  final bool divide;
  final InteractionMode mode;
  final String name;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final button = PedalButton.values[PedalButton.track1.index + slot];
    return FootColumn(
      channel: track.channel,
      mode: mode,
      selected: selected,
      dimmed: !selected,
      contacts: contacts,
      pedal: FootPedal(
        button: button,
        press: selected ? l10n.footSelected : l10n.footSelect,
        kind: FootPedalKind.same,
      ),
      body: selected
          ? _SelectedLength(track: track, name: name, divide: divide)
          : FootMeter(channel: track.channel),
    );
  }
}

/// The selected loop's length, the bars Clear (or Undo) leaves, and what
/// that does.
class _SelectedLength extends StatelessWidget {
  const new({required this.track, required this.name, required this.divide});

  final FootLengthTrack track;
  final String name;
  final bool divide;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (!track.hasContent) return const SizedBox.shrink();
    final length = loopCountWords(l10n, bars: track.bars, beats: track.beats);
    final figure = '${length.figure} ${length.unit}';
    if (track.busy) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 20,
        children: [
          FootFigure(text: figure, sub: name),
          FootSoft(l10n.footLengthFinishRecordingNote),
        ],
      );
    }
    final bars = track.bars;
    final String sub;
    final String note;
    final List<({String label, String? range, bool on})> tiles;
    if (divide) {
      final halves = _Halves.of(l10n, track);
      sub = name;
      tiles = [
        (
          label: l10n.footLengthFirstHalf,
          range: track.halves == null ? null : halves.first,
          on: true,
        ),
        (
          label: l10n.footLengthLastHalf,
          range: track.halves == null ? null : halves.last,
          on: true,
        ),
      ];
      final half = bars != null && bars.isEven
          ? loopCountWords(l10n, bars: bars ~/ 2, beats: null)
          : track.totalBeats != null && track.totalBeats!.isEven
          ? loopCountWords(l10n, bars: null, beats: track.totalBeats! ~/ 2)
          : null;
      note = half == null
          ? l10n.footDivideNoteShort
          : l10n.footDivideNote(name, '${half.figure} ${half.unit}');
    } else {
      final doubled = bars == null
          ? null
          : loopCountWords(l10n, bars: bars * 2, beats: null);
      final doubledWords = doubled == null
          ? null
          : '${doubled.figure} ${doubled.unit}';
      sub = doubledWords == null
          ? name
          : l10n.footMultiplyRepeatsTo(name, doubledWords);
      tiles = bars != null && bars * 2 <= 4
          ? [
              for (var bar = 1; bar <= bars * 2; bar++)
                (label: l10n.footLengthBar(bar), range: null, on: bar <= bars),
            ]
          : bars != null
          ? [
              (label: l10n.footLengthBars(1, bars), range: null, on: true),
              (
                label: l10n.footLengthBars(bars + 1, bars * 2),
                range: null,
                on: false,
              ),
            ]
          : const [];
      note = doubledWords == null
          ? l10n.footMultiplyNoteShort(name)
          : l10n.footMultiplyNote(name, doubledWords);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 20,
      children: [
        FootFigure(
          key: const Key('foot_length_figure'),
          text: figure,
          sub: sub,
        ),
        if (tiles.isNotEmpty)
          Row(
            spacing: 6,
            children: [
              for (final tile in tiles)
                Expanded(
                  child: _BarTile(
                    label: tile.label,
                    range: tile.range,
                    on: tile.on,
                  ),
                ),
            ],
          ),
        FootSoft(note),
      ],
    );
  }
}

/// The words for a loop's halves: bars when the grid counts them, else
/// beats, else just which half.
class _Halves {
  const new({required this.first, required this.last});

  factory of(AppLocalizations l10n, FootLengthTrack track) {
    final halves = track.halves;
    if (halves == null) {
      return _Halves(
        first: l10n.footLengthFirstHalf,
        last: l10n.footLengthLastHalf,
      );
    }
    final n = halves.half;
    String range(int from, int to) => halves.inBars
        ? from == to
              ? l10n.footLengthBarLower(from)
              : l10n.footLengthBarsLower(from, to)
        : from == to
        ? l10n.footLengthBeatLower(from)
        : l10n.footLengthBeatsLower(from, to);
    return _Halves(first: range(1, n), last: range(n + 1, n * 2));
  }

  final String first;
  final String last;
}

/// A bar, some bars or a half of the selected loop: what stays lit, what a
/// change adds.
class _BarTile extends StatelessWidget {
  const new({required this.label, required this.range, required this.on});

  final String label;

  /// The bars or beats of a half, on a line of their own.
  final String? range;
  final bool on;

  @override
  Widget build(BuildContext context) => Container(
    height: 120,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: on ? context.stagePalette.tileOn : context.stagePalette.tileOff,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final line in [label, ?range]) _BarTileLine(line, on: on),
          ],
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var beat = 0; beat < 4; beat++)
                Expanded(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: BorderDirectional(
                        start: BorderSide(
                          color: on
                              ? context.stagePalette.tickOn
                              : context.stagePalette.segment,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

/// One line of a [_BarTile]: shrunk when the tile is too narrow for it.
class _BarTileLine extends StatelessWidget {
  const new(this.text, {required this.on});

  final String text;
  final bool on;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: AppText(
      text,
      maxLines: 1,
      style: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w500,
        color: on ? context.stagePalette.ink : context.stagePalette.faint,
      ),
    ),
  );
}
