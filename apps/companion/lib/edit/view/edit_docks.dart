import 'package:audio_values/audio_values.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/edit_text.dart';
import 'package:companion/edit/grid/track_rows.dart';
import 'package:companion/edit/grid/trim.dart';
import 'package:companion/edit/square/square_dock.dart';
import 'package:companion/edit/view/edit_dock.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:takes_repository/takes_repository.dart';

/// The dock of what is picked, or the one of the whole take.
class const EditDocks({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final ready = context.select<EditCubit, EditReady>(
      (cubit) => cubit.state as EditReady,
    );
    final EditReady(:edit, :pick, :fetch) = ready;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (fetch != null)
          _Fetching(fetch: fetch, name: edit.tracks[fetch.track].name),
        switch (pick) {
          SquarePick() => SquareDock(ready: ready, pick: pick),
          PartPick(:final column) => EditDock(
            title: partText(l10n, edit.partAt(column)),
            child: const SizedBox.shrink(),
          ),
          TrackPick(:final track) => EditDock(
            title: edit.tracks[track].name,
            child: const SizedBox.shrink(),
          ),
          null when ready.hasLoops => EditDock(
            title: l10n.editWholeSong,
            canClose: false,
            beside: Text(
              // Letters say nothing until the player knows what they stand for.
              edit.columns.every((column) => column.name.length < 2)
                  ? l10n.editHintParts
                  : l10n.editHintSquares,
              style: context.type.label.copyWith(color: context.colors.sub),
            ),
            child: const SizedBox.shrink(),
          ),
          null => EditDock(
            title: l10n.takesBalance,
            canClose: false,
            child: _Balance(edit: edit),
          ),
        },
      ],
    );
  }
}

/// The sound of a track that was muted is on its way.
class const _Fetching({
  required final DryFetch fetch,
  required final String name,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: EdgeInsets.only(bottom: context.scale(8)),
      child: Semantics(
        liveRegion: true,
        child: Text(
          switch (fetch.halt) {
            DownloadHalt.recording => l10n.editDryRecording,
            DownloadHalt.console => l10n.editDryNeedsConsole(name),
            _ => l10n.editDryGetting(name),
          },
          textAlign: TextAlign.center,
          style: context.type.label.copyWith(color: context.colors.label),
        ),
      ),
    );
  }
}

/// How loud each track of a take without loops is.
class const _Balance({required final TakeEdit edit}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final wide = context.isWide;
    final (:from, :to) = edit.kept;
    final faders = [
      for (var track = 0; track < edit.tracks.length; track++)
        _BalanceFader(edit: edit, track: track),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: scale(10),
      children: [
        Text(
          l10n.takesTrim(framesText(edit, from), framesText(edit, to)),
          style: context.type.label.copyWith(color: context.colors.sub),
        ),
        if (wide)
          Row(
            spacing: scale(10),
            children: [for (final fader in faders) Expanded(child: fader)],
          )
        else
          ...faders,
      ],
    );
  }
}

class const _BalanceFader({
  required final TakeEdit edit,
  required final int track,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final cubit = context.read<EditCubit>();
    final wide = context.isWide;
    final EditTrack(:name, :level) = edit.tracks[track];
    return Column(
      crossAxisAlignment: wide
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      spacing: scale(4),
      children: [
        SizedBox(
          height: scale(wide ? 120 : 48),
          child: LevelFader(
            axis: wide ? Axis.vertical : Axis.horizontal,
            label: l10n.levelOf(name),
            text: levelText(l10n, level),
            textAt: (value) => levelText(l10n, mixerGainAt(value)),
            value: mixerTravelFor(level),
            color: trackColor(context, edit, track),
            muted: !isHeard(edit, track),
            resetValue: mixerTravelFor(1),
            onChanged: (value) => cubit.turn(
              (edit) => edit.mixTrack(track, level: mixerGainAt(value)),
            ),
            onEnd: cubit.release,
          ),
        ),
        ExcludeSemantics(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.type.small.copyWith(color: context.colors.label),
          ),
        ),
      ],
    );
  }
}
