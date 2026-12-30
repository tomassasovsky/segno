import 'package:audio_values/audio_values.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/cubit/playhead_cubit.dart';
import 'package:companion/edit/edit_text.dart';
import 'package:companion/edit/grid/edit_wave.dart';
import 'package:companion/edit/grid/track_rows.dart';
import 'package:companion/edit/square/square_wave.dart';
import 'package:companion/edit/track/track_sound.dart';
import 'package:companion/edit/view/edit_dock.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// One time round of a track: how it sounds, and what is changed in it and in
/// those like it.
class const SquareDock({
  required final EditReady ready,
  required final SquarePick pick,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final edit = ready.edit;
    final square = pick.square;
    final track = edit.tracks[square.track];
    final wide = context.isWide;
    final wave = SizedBox(
      height: scale(
        !wide
            ? 96
            : MediaQuery.widthOf(context) < 1100
            ? 118
            : 154,
      ),
      child: SquareWave(ready: ready, pick: pick),
    );
    final controls = _Controls(ready: ready, pick: pick);
    return EditDock(
      title: track.name,
      subtitle: partText(context.l10n, edit.partAt(square.column)),
      beside: track.isLive
          ? Text(
              context.l10n.editPlayedLive,
              style: context.type.label.copyWith(color: context.colors.sub),
            )
          : _Scopes(part: edit.columns[square.column].name, scope: ready.scope),
      child: wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: scale(14),
              children: [
                Expanded(flex: 23, child: wave),
                Expanded(flex: 20, child: controls),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: scale(8),
              children: [wave, controls],
            ),
    );
  }
}

class const _Scopes({
  /// The name of the part, without its number.
  required final String part,
  required final EditScope scope,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return CompanionSegmented<EditScope>(
      segments: {
        EditScope.here: l10n.editJustHere,
        if (part.isNotEmpty) EditScope.part: l10n.editEveryPart(part),
        EditScope.everywhere: l10n.editEveryTime,
      },
      selected: scope,
      onSelected: context.read<EditCubit>().setScope,
      expanded: !context.isWide,
      onCard: true,
    );
  }
}

class const _Controls({
  required final EditReady ready,
  required final SquarePick pick,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final EditReady(:edit, :scope) = ready;
    final square = pick.square;
    final cell = edit.columns[square.column].cells[square.track];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: scale(10),
      children: [
        if (cell.on) _Volume(ready: ready, square: square),
        if (pick.bar case final bar?)
          _BarButtons(edit: edit, square: square, scope: scope, bar: bar)
        else
          _SquareButtons(edit: edit, square: square, scope: scope),
        if (cell.on && cell.dry)
          Text(
            l10n.editWithoutPedals,
            style: context.type.small.copyWith(color: context.colors.sub),
          ),
      ],
    );
  }
}

/// How loud the square is, with what is heard of it.
class const _Volume({
  required final EditReady ready,
  required final EditSquare square,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<EditCubit>();
    final EditReady(:edit, :scope) = ready;
    final (:column, :track) = square;
    final cell = edit.columns[column].cells[track];
    final picture = ready.pictureOf(square);
    final isThere = context.select<PlayheadCubit, bool>(
      (playhead) => playhead.state.floor() == column,
    );
    return WaveSound(
      // The slider itself says how loud it is.
      wave: picture == null
          ? null
          : EditWave.of(edit, square, picture).atFullLevel,
      column: column,
      isPlaying: ready.isPlaying && isThere && isHeard(edit, track),
      builder: (context, sound) => LevelSlider(
        label: l10n.editVolume,
        text: levelText(l10n, cell.gain),
        textAt: (value) => levelText(l10n, mixerGainAt(value)),
        value: mixerTravelFor(cell.gain),
        color: isHeard(edit, track)
            ? trackColor(context, edit, track)
            : context.colors.muted,
        loop: sound,
        isLevel: true,
        resetValue: mixerTravelFor(1),
        onChanged: (value) => cubit.turn(
          (edit) => edit.setGain(square, scope, mixerGainAt(value)),
        ),
        onEnd: cubit.release,
      ),
    );
  }
}

/// What is done with all of the square.
class const _SquareButtons({
  required final TakeEdit edit,
  required final EditSquare square,
  required final EditScope scope,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<EditCubit>();
    final cell = edit.columns[square.column].cells[square.track];
    return DockButtons(
      children: [
        if (edit.bringIn(square, scope) != edit)
          CompanionButton(
            label: l10n.editBringIn,
            ground: CompanionButtonGround.raised,
            onPressed: () =>
                cubit.change((edit) => edit.bringIn(square, scope)),
          ),
        if (cell.on) ...[
          CompanionButton(
            label: l10n.editTakeOut,
            ground: CompanionButtonGround.raised,
            onPressed: () =>
                cubit.change((edit) => edit.takeOut(square, scope)),
          ),
          CompanionButton(
            label: l10n.editFadeIn,
            ground: CompanionButtonGround.raised,
            on: cell.fadesIn,
            onPressed: () => cubit.change(
              (edit) => edit.fade(square, scope, EditFade.fadeIn),
            ),
          ),
          CompanionButton(
            label: l10n.editFadeOut,
            ground: CompanionButtonGround.raised,
            on: cell.fadesOut,
            onPressed: () => cubit.change(
              (edit) => edit.fade(square, scope, EditFade.fadeOut),
            ),
          ),
        ],
        // A loop is the same each time. What was played live is not.
        if (edit.tracks[square.track].isLive)
          for (final column in edit.sameElsewhere(square))
            if (edit.takeFrom(square, column) != edit)
              _UsePart(edit: edit, square: square, column: column),
      ],
    );
  }
}

class const _UsePart({
  required final TakeEdit edit,
  required final EditSquare square,
  required final int column,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final label = edit.partAt(column).label;
    // Parts that are called by a letter are all called the same.
    final isPlain = edit.parts.where((part) => part.label == label).length == 1;
    return CompanionButton(
      label: isPlain
          ? l10n.editUsePart(label)
          : l10n.editUsePartAt(label, framesText(edit, edit.startOf(column))),
      ground: CompanionButtonGround.raised,
      onPressed: () {
        context.read<EditCubit>().change(
          (edit) => edit.takeFrom(square, column),
        );
        CompanionToasts.of(context).show(l10n.editUsedPart(label), atTop: true);
      },
    );
  }
}

/// What is done with one bar of the square.
class const _BarButtons({
  required final TakeEdit edit,
  required final EditSquare square,
  required final EditScope scope,
  required final int bar,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<EditCubit>();
    final source =
        edit.columns[square.column].cells[square.track].barMap?[bar] ?? bar;
    TakeEdit put(TakeEdit edit, int source) =>
        edit.playBar(square, scope, bar: bar, source: source);

    return DockButtons(
      children: [
        Semantics(
          header: true,
          child: Text(
            l10n.editBar(bar + 1),
            style: context.type.button.copyWith(fontSize: context.scale(18)),
          ),
        ),
        if (source != bar)
          CompanionButton(
            label: l10n.editBarPutBack,
            ground: CompanionButtonGround.raised,
            onPressed: () => cubit.change((edit) => put(edit, bar)),
          ),
        if (source != EditCell.silentBar)
          CompanionButton(
            label: l10n.editBarSilence,
            ground: CompanionButtonGround.raised,
            onPressed: () =>
                cubit.change((edit) => put(edit, EditCell.silentBar)),
          ),
        for (var other = 0; other < edit.barsIn(square); other++)
          // One that was cut short is no bar to use.
          if (other != bar && put(edit, other) != edit)
            CompanionButton(
              label: l10n.editBarUse(other + 1),
              ground: CompanionButtonGround.raised,
              onPressed: () => cubit.change((edit) => put(edit, other)),
            ),
      ],
    );
  }
}
