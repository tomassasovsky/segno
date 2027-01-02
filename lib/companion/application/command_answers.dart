import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/control/application/footswitch_edits.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/model/owned_setting.dart';

/// What the companion app is told about a [result] that is not
/// [EngineResult.ok].
CommandReason reasonOf(EngineResult result) => switch (result) {
  EngineResult.syncLocked ||
  EngineResult.modeMismatch ||
  EngineResult.wouldClear => CommandReason.locked,
  EngineResult.externalClock => CommandReason.externalClock,
  EngineResult.invalid ||
  EngineResult.unsupported ||
  EngineResult.tooLong ||
  EngineResult.noCommonCycle => CommandReason.invalid,
  EngineResult.capacity => CommandReason.noRoom,
  EngineResult.ok ||
  EngineResult.alreadyRunning ||
  EngineResult.notRunning ||
  EngineResult.device ||
  EngineResult.notReady ||
  EngineResult.reversed ||
  EngineResult.transformed ||
  EngineResult.tracksChanged ||
  EngineResult.noInstrument ||
  EngineResult.unknownPatch => CommandReason.notReady,
};

/// The answer to a command that ended in [result].
CommandAnswer answerOf(EngineResult result) => result.isOk
    ? const CommandAnswer.ok()
    : CommandAnswer.refused(reasonOf(result));

/// The answer to a command that ended in the mix edit [outcome].
CommandAnswer answerOfMix(MixSettingsOutcome outcome) =>
    switch (outcome.status) {
      MixSettingsStatus.applied => const CommandAnswer.ok(),
      MixSettingsStatus.rejected => CommandAnswer.refused(
        reasonOf(outcome.engineResult ?? EngineResult.invalid),
      ),
      // The rig changed under the edit: another session or another interface.
      MixSettingsStatus.superseded => const CommandAnswer.refused(
        CommandReason.sessionBusy,
      ),
      MixSettingsStatus.storageFailed || MixSettingsStatus.recoveryRequired =>
        const CommandAnswer.failed(CommandReason.notSaved),
    };

/// The answer to a command that ended in the setting edit [outcome].
CommandAnswer answerOfSetting(SettingOutcome outcome) =>
    switch (outcome.status) {
      SettingStatus.applied => const CommandAnswer.ok(),
      // By a newer value or another session, and the player sees either.
      SettingStatus.superseded => const CommandAnswer.refused(
        CommandReason.replaced,
      ),
      SettingStatus.rejected when outcome.engineResult != null =>
        CommandAnswer.refused(reasonOf(outcome.engineResult!)),
      SettingStatus.rejected || SettingStatus.recoveryRequired =>
        const CommandAnswer.failed(CommandReason.notSaved),
    };

/// The answer to a command that ended in the effects edit [status], which the
/// app takes back with [undo].
CommandAnswer answerOfFx(
  FxEditStatus status, {
  String? undo,
}) => switch (status) {
  FxEditStatus.applied ||
  FxEditStatus.unchanged => CommandAnswer.ok(undo: undo),
  FxEditStatus.unsaved => CommandAnswer.ok(
    reason: CommandReason.notSaved,
    undo: undo,
  ),
  FxEditStatus.overBudget => const CommandAnswer.refused(CommandReason.noRoom),
  FxEditStatus.stale => const CommandAnswer.refused(CommandReason.notFound),
  FxEditStatus.refused => const CommandAnswer.refused(CommandReason.notReady),
};

/// The answer to a command that ended in the footswitch edit [result].
CommandAnswer answerOfFootswitch(FootswitchResult result) => switch (result) {
  FootswitchResult.done => const CommandAnswer.ok(),
  FootswitchResult.overBudget => const CommandAnswer.refused(
    CommandReason.noRoom,
  ),
  FootswitchResult.notSaved => const CommandAnswer.failed(
    CommandReason.notSaved,
  ),
};

/// Why [value] cannot be set, or null when it is between [from] and [to].
/// Also refuses what is no number.
CommandReason? refusalOutside(double value, {double from = 0, double to = 1}) =>
    value >= from && value <= to ? null : CommandReason.invalid;

/// Why nothing can be set for the interface of [state], or null. The mix owner
/// keeps its settings under its name, so it takes none for one without, and
/// says so on the console.
CommandReason? refusalOfInterface(LooperState state) =>
    state.status.deviceName.isEmpty ? CommandReason.notReady : null;

/// Why [owner] would take no value now, or null. It says so on the console
/// too, where nobody has done anything, so it is asked first.
CommandReason? refusalOfSetting(SettingsOwner<Object, Object?> owner) =>
    owner.captureLocked
    ? CommandReason.locked
    : owner.ready
    ? null
    : owner.initialized
    ? CommandReason.notSaved
    : CommandReason.notReady;

/// [refusalOfSetting], and while a session loads, which brings its own value.
CommandReason? refusalOfSettingNow(
  SettingsOwner<Object, Object?> owner, {
  required FxChainPersistence fxPersistence,
}) => fxPersistence.sessionTransitionActive
    ? CommandReason.sessionBusy
    : refusalOfSetting(owner);

/// Why nothing can be changed while a session loads, or while the console
/// starts its audio or shuts down ([takeLocked]).
CommandReason? refusalWhileBusy({
  required FxChainPersistence fxPersistence,
  required bool Function() takeLocked,
}) => fxPersistence.sessionTransitionActive
    ? CommandReason.sessionBusy
    : takeLocked()
    ? CommandReason.notReady
    : null;

/// Runs [write], an edit of [owner], unless something speaks against it.
Future<CommandAnswer> editSetting(
  SettingsOwner<Object, Object?> owner, {
  required FxChainPersistence fxPersistence,
  required Future<SettingOutcome> Function() write,
  CommandReason? refusal,
}) async {
  final refused =
      refusal ?? refusalOfSettingNow(owner, fxPersistence: fxPersistence);
  return refused == null
      ? answerOfSetting(await write())
      : CommandAnswer.refused(refused);
}
