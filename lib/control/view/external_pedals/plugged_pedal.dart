import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';

/// Whether [setup] already knows the pedal [kind] says is plugged in: an
/// expression pedal it was taught or given a value, or a footswitch with
/// anything set on it. Such a pedal just works when it is plugged in again.
bool jackKnows(ExternalJackSetup setup, PedalCtrlKind kind) => switch (kind) {
  PedalCtrlKind.expression =>
    setup.type == ExternalJackType.expression && !setup.expression.isEmpty,
  PedalCtrlKind.switchPedal =>
    setup.type != ExternalJackType.expression &&
        [for (var i = 0; i < setup.type.switchCount; i++) setup.switchAt(i)!]
            .any((button) => !button.isEmpty),
  PedalCtrlKind.none => true,
};

/// What [state] says is plugged into [jack], or null while the jack has
/// reported nothing.
///
/// An expression pedal reports as soon as it is plugged in. A footswitch
/// reports at its first press: until then the board cannot tell it from an
/// empty jack, and sends nothing.
PedalCtrlKind? pluggedKind(PedalState state, PedalCtrlJack jack) {
  if (state.status != PedalLinkStatus.connected) return null;
  return [
    for (final contact in PedalCtrlContact.values)
      ?state.ctrl[PedalCtrlInput(jack, contact)]?.kind,
  ].firstOrNull;
}

/// The jack whose pedal has just appeared between [previous] and [current]
/// and that [setup] does not know (`EXTERNAL / Plugged`), or null.
PedalCtrlJack? pluggedPedal(
  PedalState previous,
  PedalState current,
  ExternalPedalSetup setup,
) {
  for (final jack in PedalCtrlJack.values) {
    final kind = pluggedKind(current, jack);
    if (kind == null || pluggedKind(previous, jack) == kind) continue;
    if (!jackKnows(setup.forJack(jack), kind)) return jack;
  }
  return null;
}
