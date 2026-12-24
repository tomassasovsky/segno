import 'dart:math' as math;

import 'package:equatable/equatable.dart';

/// What the console board says about its light sensor (`PEDAL_AMBIENT_*`).
/// Declaration order is the wire value.
enum PedalLightSensor {
  /// Nothing answers on J22.
  none,

  /// The sensor is fitted and [PedalAmbientLight.level] is its light.
  reading,
}

/// The light at the console's plate, as the board reports it once a second
/// (`AmbientLightMessage`, #1564).
///
/// [level] is the smoothed light on a log scale and [lux] the same in lux.
/// The sensor is calibrated at the factory, but it sits behind the plate's
/// white diffuser, so it reads less than the room.
class PedalAmbientLight extends Equatable {
  /// Creates a [PedalAmbientLight].
  const new({required this.sensor, this.level = 0})
    : assert(level >= 0 && level <= 255, 'level must fit a byte'),
      assert(
        sensor != PedalLightSensor.none || level == 0,
        'no level without a sensor',
      );

  /// No sensor fitted.
  static const PedalAmbientLight none = PedalAmbientLight(
    sensor: PedalLightSensor.none,
  );

  /// Level steps per doubling of the light
  /// (`PEDAL_AMBIENT_STEPS_PER_DOUBLING`).
  static const int stepsPerDoubling = 16;

  /// The light at level 0 is one of these per lux
  /// (`PEDAL_AMBIENT_UNITS_PER_LUX`).
  static const int unitsPerLux = 16;

  /// Whether the board has a sensor.
  final PedalLightSensor sensor;

  /// The light on a log scale, `0..255`: 0 for 1/16 lux or less and without
  /// a sensor, 64 for 1 lux, 255 for 3900 lux or more.
  final int level;

  /// Whether a sensor is fitted.
  bool get fitted => sensor != PedalLightSensor.none;

  /// The light in lux, to within 3 %: 0 in the dark and without a sensor.
  double get lux =>
      level == 0 ? 0 : math.pow(2, level / stepsPerDoubling) / unitsPerLux;

  @override
  List<Object?> get props => [sensor, level];

  @override
  String toString() => 'PedalAmbientLight(${sensor.name}, $level)';
}
