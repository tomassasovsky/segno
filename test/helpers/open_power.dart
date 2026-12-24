import 'package:clock/clock.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/power_gate.dart';

/// Opens the power UI for a test that commits at once.
extension OpenPower on PowerCubit {
  /// A [press] far enough in the past that Power options take their commits.
  void open(PowerSnapshot snapshot) => withClock(
    Clock.fixed(clock.now().subtract(PowerCubit.turnedHold)),
    () => press(snapshot),
  );
}
