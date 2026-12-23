import 'package:segno/audio_setup/cubit/alias_rename_result.dart';
import 'package:segno/l10n/l10n.dart';

/// What a rename sheet says about a name that was not kept.
extension AliasRenameProblem on AppLocalizations {
  /// The problem with [result], or null when the name is kept.
  String? aliasRenameProblem(AliasRenameResult result) => switch (result) {
    AliasRenameResult.applied => null,
    AliasRenameResult.refused => routingNameChangedDevice,
    AliasRenameResult.storageFailed => routingNameSaveFailed,
    AliasRenameResult.recoveryRequired => routingNameRecoveryRequired,
  };
}
