import 'package:companion/common/titled_row.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/sounds/board/spot_look.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/cubit/spot_settings_cubit.dart';
import 'package:companion/sounds/dialogs/footswitch_row.dart';
import 'package:companion/sounds/dialogs/show_sounds_dialog.dart';
import 'package:companion/sounds/dialogs/spot_fade.dart';
import 'package:companion/sounds/dialogs/spot_name.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Opens what else there is to set for the chosen input, track or output. All
/// tracks have nothing more.
class const MoreButton({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (spot, name) = context.select<SoundsCubit, (BoardPlace?, String)>(
      (cubit) => (cubit.state.spot, cubit.state.nameIn(l10n)),
    );
    if (spot == null || spot.stage == BoardStage.allTracks) {
      return const SizedBox.shrink();
    }
    return CompanionButton.icon(
      icon: CompanionIcons.more,
      label: l10n.more(name),
      onPressed: () => showSoundsDialog(
        context,
        MoreDialog(
          spot: spot,
          onOutputs: context.read<OutputsCubit>().state.hasOutputs
              ? () => OutputsTableDialog.show(context)
              : null,
        ),
      ),
    );
  }
}

/// What the player seldom sets for [spot], an input, a track or an output.
class const MoreDialog({
  required final BoardPlace spot,

  /// Opens the table of the outputs in place of this. Null without outputs.
  required final VoidCallback? onOutputs,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => SpotSettingsCubit(
      console: context.read<ConsoleRepository>(),
      spot: spot,
    ),
    child: _MoreView(spot: spot, onOutputs: onOutputs),
  );
}

class const _MoreView({
  required final BoardPlace spot,
  required final VoidCallback? onOutputs,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (name, plugged) = context.select<SoundsCubit, (String, InputSource?)>(
      (cubit) => (cubit.state.nameIn(l10n), cubit.state.input?.source),
    );
    final SpotSettingsState(:fade, :direction, :trails) = context
        .watch<SpotSettingsCubit>()
        .state;
    final hasInputs = context.select<SoundsCubit, bool>(
      (cubit) => cubit.state.inputs.isNotEmpty,
    );
    return CompanionDialog(
      title: name,
      closeLabel: l10n.close,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: context.scale(14),
        children: [
          if (!context.isWide) _PhoneButtons(onOutputs: onOutputs),
          SpotName(name: name, plugged: plugged),
          if (spot.stage == BoardStage.track && hasInputs)
            _RecordsFrom(channel: spot.index),
          if (fade != null) SpotFadeTime(fade: fade),
          if (direction != null) _Direction(direction: direction),
          if (trails != null) _Trails(trails: trails),
          FootswitchRow(chain: spot),
        ],
      ),
    );
  }
}

/// What the top of the page has no room for on a phone.
class const _PhoneButtons({required final VoidCallback? onOutputs})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SoundsCubit>();
    final (track, isSolo) = context.select<SoundsCubit, (TrackInfo?, bool?)>(
      (cubit) => (cubit.state.track, cubit.state.isSolo),
    );
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (isSolo != null)
          CompanionButton(
            label: l10n.soundsSolo,
            on: isSolo,
            ground: CompanionButtonGround.raised,
            onPressed: cubit.switchSolo,
          ),
        if (track != null)
          CompanionButton(
            label: l10n.soundsMute,
            on: track.isMutedByPlayer,
            ground: CompanionButtonGround.raised,
            onPressed: track.canMute ? cubit.switchMute : null,
          ),
        if (onOutputs case final onOutputs?)
          CompanionButton(
            label: l10n.outputsButton,
            icon: CompanionIcons.outputs,
            ground: CompanionButtonGround.raised,
            onPressed: () {
              Navigator.pop(context);
              onOutputs();
            },
          ),
      ],
    );
  }
}

class const _RecordsFrom({required final int channel}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocBuilder<SoundsCubit, SoundsState>(
    buildWhen: (previous, current) =>
        previous.tracks[channel] != current.tracks[channel] ||
        !mapEquals(previous.inputs, current.inputs),
    builder: (context, state) => TitledRow(
      title: context.l10n.moreRecordsFrom,
      child: CompanionChoices<int>(
        choices: {
          for (final MapEntry(key: id, value: input) in state.inputs.entries)
            id: input.name,
        },
        chosen: {...?state.tracks[channel]?.inputs},
        areToggles: true,
        onTap: (input) => context.read<SoundsCubit>().switchRecords(
          input: input,
          channel: channel,
        ),
      ),
    ),
  );
}

class const _Direction({required final TrackDirection direction})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return TitledRow(
      title: l10n.moreDirection,
      child: CompanionSegmented<bool>(
        segments: {false: l10n.moreForward, true: l10n.moreReverse},
        selected: direction.reversed,
        // An empty track has no direction yet.
        onSelected: direction.canTurn
            ? (reversed) => context.read<SpotSettingsCubit>().setReversed(
                reversed: reversed,
              )
            : null,
        expanded: true,
        onCard: true,
      ),
    );
  }
}

class const _Trails({required final Trails trails}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return TitledRow(
      title: l10n.moreTrails,
      child: CompanionSegmented<Trails>(
        segments: {
          Trails.on: l10n.moreTrailsOn,
          Trails.off: l10n.moreTrailsOff,
        },
        selected: trails,
        onSelected: (trails) => context.read<SpotSettingsCubit>().setTrails(
          on: trails == Trails.on,
        ),
        expanded: true,
        onCard: true,
      ),
    );
  }
}
