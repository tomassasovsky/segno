import 'package:pedal_repository/pedal_repository.dart';

/// How a frame's pedals read on the floor: on at full, dim, or dark.
/// Every default colour has a channel over half, and a dim one has none.
extension PedalLights on PedalStateFrame {
  static bool _full(PedalColor colour) =>
      colour.r > 127 || colour.g > 127 || colour.b > 127;

  /// Whether [button] is on.
  bool isOn(PedalButton button) => isLit(button) && _full(colorFor(button));

  /// Whether [button] is dim: what it switches is off.
  bool isDim(PedalButton button) => isLit(button) && !_full(colorFor(button));

  /// One bit for each pedal that is on.
  int get onMask => [
    for (final button in PedalButton.values)
      if (isOn(button)) 1 << button.index,
  ].fold(0, (mask, bit) => mask | bit);
}
