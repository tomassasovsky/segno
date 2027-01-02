import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/control/binding/fx_assignments.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_labels.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/notices/notices.dart';

/// What a change to a chain asked for, as the notice names it when the change
/// does not fit the processing left.
enum FxEditAction {
  /// Put an effect or a sound on the chain.
  add,

  /// Switch an effect, a rack or the chain on.
  turnOn,

  /// Change a setting.
  setting,
}

/// What the edit panel says after a change to a chain: nothing when it
/// landed, a notice when it was refused, did not fit or was not saved.
/// [action] is what the change asked for.
void notifyFxEditResult(
  BuildContext context,
  FxEditResult result, {
  FxEditAction action = FxEditAction.add,
}) {
  switch (result.status) {
    case FxEditStatus.refused:
      context.read<NoticesCubit>().show(
        Notice(
          id: AppNoticeId.fx,
          tone: NoticeTone.warning,
          title: (l10n) => l10n.fxChangeNotApplied,
        ),
      );
    case FxEditStatus.overBudget:
      context.read<NoticesCubit>().show(
        Notice(
          id: AppNoticeId.fx,
          tone: NoticeTone.warning,
          title: (l10n) => switch (action) {
            FxEditAction.add => l10n.fxNoRoomToAdd,
            FxEditAction.turnOn => l10n.fxNoRoomToTurnOn,
            FxEditAction.setting => l10n.fxNoRoomForSetting,
          },
        ),
      );
    case FxEditStatus.unsaved:
      showStorageFailed(context, AppNoticeId.fx);
    case FxEditStatus.applied || FxEditStatus.unchanged || FxEditStatus.stale:
      break;
  }
}

/// Saves [entries] as a sound in My sounds, under a name the player gives.
///
/// A new name appends ([FxPresetsCubit.save]). A name already taken asks
/// whether to replace that sound or use another name, and only Replace calls
/// it with `replacing`; backing out of the question keeps the sound
/// that was there.
///
/// [overStage] places the question over the stage rather than over a page.
/// Answers the name it was saved under, or null.
Future<String?> saveFxSound(
  BuildContext context, {
  required List<TrackEffect> entries,
  required String suggested,
  String? art,
  bool overStage = true,
}) async {
  final l10n = context.l10n;
  final presets = context.read<FxPresetsCubit>();
  final notices = context.read<NoticesCubit>();
  void saved(String name) => notices.show(
    Notice(
      id: AppNoticeId.fxPreset,
      tone: NoticeTone.success,
      title: (l10n) => l10n.fxPresetSaved(name),
    ),
  );
  var current = suggested;
  while (true) {
    final name = await showConsoleRenameSheet(
      context,
      title: l10n.fxSavePresetTitle,
      subtitle: suggested,
      current: current,
      fieldLabel: l10n.fxPresetNameField,
    );
    if (name == null || !context.mounted) return null;
    current = name;
    final existing = fxPresetNamed(presets.state, name);
    if (existing == null) {
      try {
        await presets.save(name: name, entries: entries, art: art);
      } on FxPresetNameTaken {
        // Saved from a phone in the meantime: the name is asked for again.
        if (!context.mounted) return null;
        continue;
      } on Object {
        if (context.mounted) showStorageFailed(context, AppNoticeId.fxPreset);
        return null;
      }
      saved(name.trim());
      return name.trim();
    }
    final replace = await showSystemSheet<bool>(
      context,
      overStage: overStage,
      builder: (_) => FxReplaceSoundSheet(name: existing.name),
    );
    if (replace ?? false) {
      try {
        await presets.save(
          name: existing.name,
          entries: entries,
          art: art,
          replacing: existing.id,
        );
      } on Object {
        if (context.mounted) showStorageFailed(context, AppNoticeId.fxPreset);
        return null;
      }
      saved(existing.name);
      return existing.name;
    }
    if (replace == null || !context.mounted) return null;
  }
}

/// The question when a sound is saved under the [name] of one that is
/// already there. Pops true for Replace, false for Use another name and
/// null for Cancel.
class FxReplaceSoundSheet extends StatelessWidget {
  /// Creates the sheet.
  const new({required this.name, super.key});

  /// The name of the sound that is there.
  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return QuestionSheet(
      title: l10n.fxReplacePresetTitle(name),
      body: l10n.fxPresetExists,
      cancelKey: const Key('fx_replace_sound_cancel'),
      answers: [
        SystemButton(
          key: const Key('fx_replace_sound_replace'),
          label: l10n.fxReplacePreset,
          onPressed: () => Navigator.of(context).pop(true),
        ),
        SystemButton(
          key: const Key('fx_replace_sound_another'),
          label: l10n.fxUseAnotherName,
          primary: true,
          onPressed: () => Navigator.of(context).pop(false),
        ),
      ],
    );
  }
}

/// Plays [choice] on [destination]'s chain, or at the end of its [rack],
/// without adding it: until [keepFxChoice] or [FxCubit.stopTrial]. Says why
/// when it cannot, and answers whether it plays.
Future<bool> tryFxChoice(
  BuildContext context, {
  required FxDestination destination,
  required FxLibraryChoice choice,
  String? rack,
}) async {
  final address = destination.address;
  if (address == null) return false;
  final result = await context.read<FxCubit>().tryChoice(
    address,
    choice,
    placement: destination.defaultPlacement,
    rackId: rack,
  );
  if (context.mounted) notifyFxEditResult(context, result);
  return result.committed;
}

/// Keeps [choice], the sound being tried on [destination]'s chain [entries].
///
/// The same factory rack again replaces the one built from it. Its modules
/// get new identities, so the pedals and controls assigned to the old ones
/// are removed with them: asked first when there are any. Anything else is
/// appended. Answers whether the chain changed.
Future<bool> keepFxChoice(
  BuildContext context, {
  required FxDestination destination,
  required List<TrackEffect> entries,
  required FxLibraryChoice choice,
}) async {
  final address = destination.address;
  if (address == null) return false;
  final fx = context.read<FxCubit>();
  final looper = context.read<LooperBloc>();
  final edits = context.read<StageEditCubit>();
  final generation = looper.state.mixGeneration;
  final sameRack = choice is FxRackChoice
      ? fxRackFromPreset(entries, choice.preset.id)
      : null;
  FxEditResult result;
  if (choice is FxRackChoice && sameRack != null) {
    final control = context.read<ControlCubit>();
    final oldSlots = {for (final entry in sameRack.entries) ?entry.slotId};
    final oldRacks = {sameRack.rack!.id};
    final count = fxAssignmentsTo(
      control.state,
      address,
      oldSlots,
      rackIds: oldRacks,
    );
    if (count > 0) {
      final l10n = context.l10n;
      final confirmed = await showConfirmSheet(
        context,
        overStage: true,
        title: l10n.fxReAddRackTitle(sameRack.rack!.name),
        body: l10n.fxReAddRackBody(count),
        confirmLabel: l10n.fxReAddRack,
      );
      // The answer counts only for the chain it was asked about: a session
      // loaded or another chain opened meanwhile makes it moot.
      if (!confirmed ||
          !context.mounted ||
          !looper.hasMixGeneration(generation) ||
          edits.state.destination != destination) {
        unawaited(fx.stopTrial());
        return false;
      }
    }
    result = await fx.replaceRack(destination, sameRack.rack!.id, choice);
    if (count > 0 && result.committed) {
      final removed = await control.removeFxAssignments(
        address,
        oldSlots,
        rackIds: oldRacks,
      );
      if (!removed && result.status == FxEditStatus.applied) {
        result = FxEditResult(FxEditStatus.unsaved, groupId: result.groupId);
      } else if (!removed &&
          result.status == FxEditStatus.stale &&
          context.mounted) {
        // A stale result shows nothing, so the failure is shown here.
        notifyFxEditResult(context, const FxEditResult(FxEditStatus.unsaved));
      }
    }
  } else {
    result = await fx.appendChoice(destination, choice);
  }
  if (!result.committed) unawaited(fx.stopTrial());
  if (context.mounted) notifyFxEditResult(context, result);
  return result.committed;
}

/// What [destination] is called on the console: the input's, track's or
/// output's own name. Watched, so a rename shows at once.
String watchFxDestinationName(BuildContext context, FxDestination destination) {
  final l10n = context.l10n;
  return switch (destination.kind) {
    FxDestinationKind.liveInput => l10n.inputName(
      context.select<InputsCubit, Map<int, String>>((c) => c.state.names),
      destination.index,
      sources: context.select<LooperBloc, List<LiveSource>>(
        (b) => b.state.liveSources,
      ),
    ),
    FxDestinationKind.recordedTrack when destination.isAllTracks =>
      l10n.fxAllTracks,
    FxDestinationKind.recordedTrack => l10n.trackName(
      context.select<TracksCubit, List<String>>((c) => c.state.names),
      destination.index,
    ),
    FxDestinationKind.output => l10n.outputName(
      context.select<OutputsCubit, Map<int, String>>((c) => c.state.names),
      destination.index,
      channels: context.select<LooperBloc, int>(
        (b) => b.state.status.outputChannels,
      ),
    ),
  };
}

/// What the panel calls [destination] in its title and its lines: a named
/// track with its number (`2 BOOM`), anything else by its own name.
String watchFxPanelName(BuildContext context, FxDestination destination) =>
    destination.kind == FxDestinationKind.recordedTrack &&
        !destination.isAllTracks
    ? context.l10n.numberedTrackName(
        context.select<TracksCubit, List<String>>((c) => c.state.names),
        destination.index,
      )
    : watchFxDestinationName(context, destination);

/// The input [destination] was recorded from when it is one of a track's
/// inputs (`FxParts`), by its name, else null. Watched.
String? watchFxPartName(BuildContext context, FxDestination destination) {
  final lane = switch (destination.part) {
    FxRecordedPart(:final lane)
        when destination.kind == FxDestinationKind.recordedTrack &&
            !destination.isAllTracks =>
      lane,
    _ => null,
  };
  final input = context.select<LooperBloc, int?>(
    (b) => lane == null
        ? null
        : fxTrackInputs(b.state.tracks.elementAtOrNull(destination.index))
              .where((each) => each.lane == lane)
              .firstOrNull
              ?.input,
  );
  final names = context.select<InputsCubit, Map<int, String>>(
    (c) => c.state.names,
  );
  final sources = context.select<LooperBloc, List<LiveSource>>(
    (b) => b.state.liveSources,
  );
  if (lane == null || input == null) return null;
  return context.l10n.inputName(names, input, sources: sources);
}

/// Whether a sound tried at [address] can be heard: an input always, a
/// track or loop once it holds a recording, the outputs never.
bool fxCanTest(LooperState rig, FxAddress address) {
  final track = rig.tracks
      .where((track) => track.channel == address.index)
      .firstOrNull;
  return switch (address.stage) {
    FxStage.input => true,
    FxStage.loop =>
      track?.lanes.elementAtOrNull(address.lane ?? 0)?.hasContent ?? false,
    FxStage.track => track?.hasContent ?? false,
    FxStage.allTracks => rig.tracks.any((track) => track.hasContent),
    FxStage.output => false,
  };
}

/// What [choice] is called.
String fxChoiceName(AppLocalizations l10n, FxLibraryChoice choice) =>
    switch (choice) {
      FxRackChoice(:final preset) => preset.name,
      FxSingleChoice(:final type) => l10n.effectTypeLabel(type),
      FxModuleChoice(:final module) => l10n.fxModuleLabel(module) ?? module,
      FxSavedChoice(:final preset) => preset.name,
    };
