import 'package:settings_repository/settings_repository.dart';

/// The dimmest a panel can be SET to (`0..1`): 20%, the accepted range's
/// floor. The settings store holds the same number.
const double kMinDisplayBrightness = SettingsRepository.minDisplayBrightness;

/// Where a panel's brightness starts, and what a double tap on its slider
/// puts it back to: 80%.
const double kDefaultDisplayBrightness =
    SettingsRepository.defaultDisplayBrightness;

/// What dimming while idle leaves of a panel's set brightness: 30%.
const double kIdleDimFactor = 0.3;

/// The dimmest a panel ever SHOWS (`0..1`): 10%, the idle dim's floor.
///
/// Software dim multiplies RGB, and `0` is a black screen nobody could find a
/// control on to recover. Keep a visible minimum.
const double kMinShownBrightness = 0.1;

/// Clamps a set [brightness] into `[kMinDisplayBrightness, 1.0]`.
double clampDisplayBrightness(double brightness) =>
    brightness.clamp(kMinDisplayBrightness, 1.0);

/// What a panel set to [brightness] shows: the setting itself, or, while
/// [dimmed], [kIdleDimFactor] of it with a [kMinShownBrightness] floor.
double shownBrightness(double brightness, {required bool dimmed}) => dimmed
    ? (brightness * kIdleDimFactor).clamp(kMinShownBrightness, 1.0)
    : brightness;
