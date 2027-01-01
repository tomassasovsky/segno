import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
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
