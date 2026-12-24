import 'package:meta/meta.dart';

/// How bright the console's LEDs (the pills and the ring) are, and how the
/// automatic brightness is shifted (#1564).
///
/// [brightness] is on a perceptual scale, `0..1` of the LEDs' full output as
/// the eye sees it; the app converts it to the board's linear level.
@immutable
class ConsoleLedSettings {
  /// Creates a [ConsoleLedSettings].
  const new({
    this.brightness = maxBrightness,
    this.automatic = false,
    this.offset = 0,
  });

  /// The dimmest a manual or automatic brightness can be.
  static const double minBrightness = 0.2;

  /// Full output: the brightness every console showed before there was a
  /// setting, and the default.
  static const double maxBrightness = 1;

  /// The manual brightness, and the one automatic brightness falls back to
  /// while no sensor reports. In `[minBrightness, maxBrightness]`.
  final double brightness;

  /// Whether the brightness follows the light sensor.
  final bool automatic;

  /// The player's brighter (+) or darker (-) shift of the automatic
  /// brightness, `-1..1`.
  final double offset;

  /// A copy with the given fields replaced.
  ConsoleLedSettings copyWith({
    double? brightness,
    bool? automatic,
    double? offset,
  }) => ConsoleLedSettings(
    brightness: brightness ?? this.brightness,
    automatic: automatic ?? this.automatic,
    offset: offset ?? this.offset,
  );

  @override
  bool operator ==(Object other) =>
      other is ConsoleLedSettings &&
      other.brightness == brightness &&
      other.automatic == automatic &&
      other.offset == offset;

  @override
  int get hashCode => Object.hash(brightness, automatic, offset);

  @override
  String toString() =>
      'ConsoleLedSettings($brightness, automatic: $automatic, '
      'offset: $offset)';
}
