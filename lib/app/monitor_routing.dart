import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:settings_repository/settings_repository.dart';

/// Where live inputs play, as jack masks, and when they are heard.
typedef MonitorRoutes = ({Map<int, int> masks, Map<int, MonitorMode> modes});

/// What changes when an input, or both of a pair, play through [mask].
/// [members] are its inputs with when each is heard now, the left one first.
///
/// With [hear], for an output the player just chose, an input that is off is
/// heard from then on, and both of a pair are heard as its left one is.
MonitorRoutes monitorRoutes(
  Map<int, MonitorMode> members,
  int mask, {
  required bool hear,
}) {
  final shown = members.values.first;
  final heard = shown == MonitorMode.off ? MonitorMode.on : shown;
  return (
    masks: {for (final input in members.keys) input: mask},
    modes: {
      if (hear)
        for (final MapEntry(key: input, value: mode) in members.entries)
          if (mode != heard) input: heard,
    },
  );
}

/// Puts [routes] into the rig at once, and ends when they are saved. What the
/// console saved for its inputs has to be restored first.
Future<void> applyMonitorRoutes({
  required LooperRepository repository,
  required SettingsRepository settings,
  required FxChainPersistence persistence,
  required MonitorRoutes routes,
}) async {
  // The outputs first: it is never heard where it played before.
  for (final MapEntry(key: input, value: mask) in routes.masks.entries) {
    repository.setMonitorOutput(input: input, mask: mask);
  }
  for (final MapEntry(key: input, value: mode) in routes.modes.entries) {
    repository.setMonitorInputMode(input: input, mode: mode);
  }
  await Future.wait([
    for (final input in {...routes.masks.keys, ...routes.modes.keys})
      persistence.saveConfirmed(
        FxAddress(stage: FxStage.input, index: input),
        settings,
      ),
  ]);
}
