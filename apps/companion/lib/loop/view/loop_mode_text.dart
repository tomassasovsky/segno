import 'package:companion/l10n/l10n.dart';
import 'package:companion_protocol/companion_protocol.dart';

/// What the loop modes are called.
extension LoopModeText on AppLocalizations {
  /// The name of [mode].
  String nameOfMode(LooperMode mode) => switch (mode) {
    LooperMode.multi => loopModeMulti,
    LooperMode.sync => loopModeSync,
    LooperMode.song => loopModeSong,
    LooperMode.band => loopModeBand,
    LooperMode.free => loopModeFree,
  };

  /// What the tracks do in [mode].
  String lineOfMode(LooperMode mode) => switch (mode) {
    LooperMode.multi => loopModeMultiLine,
    LooperMode.sync => loopModeSyncLine,
    LooperMode.song => loopModeSongLine,
    LooperMode.band => loopModeBandLine,
    LooperMode.free => loopModeFreeLine,
  };

  /// [names] one after the other, as in a sentence.
  String listOf(List<String> names) => names.length < 2
      ? names.join()
      : loopModeTracks(names.take(names.length - 1).join(', '), names.last);
}
