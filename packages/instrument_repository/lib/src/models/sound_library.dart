import 'dart:math' as math;

import 'package:equatable/equatable.dart';

/// A sound family, in catalogue order. Each family names three parameters.
enum SoundFamily {
  /// Piano, electric keys, clavinet.
  keys,

  /// Tonewheel and reed organs.
  organs,

  /// Lead, pad, pluck.
  synths,

  /// Fingered, synth and sub bass.
  bass,

  /// Ensemble, violin, cello.
  strings,

  /// Acoustic and electronic kits.
  drums,

  /// Marimba, vibraphone, bells.
  percussion,
}

/// The unit a sound parameter's value reads in.
enum SoundUnit {
  /// 0..100 percent.
  percent,

  /// Seconds.
  seconds,

  /// Hertz.
  hertz,
}

/// One sound an instrument can play.
class InstrumentSound extends Equatable {
  /// Creates an [InstrumentSound].
  const new({required this.id, required this.family, required this.defaults});

  /// The stable sound id (`piano`, `synth-bass`, …) definitions store.
  final String id;

  /// The family, which names the three parameters.
  final SoundFamily family;

  /// The three parameters' defaults, 0..100 each.
  final List<double> defaults;

  /// Whether the sound is a drum kit, played from pads rather than keys.
  bool get isDrums => family == SoundFamily.drums;

  @override
  List<Object?> get props => [id, family, defaults];
}

/// One family parameter: every surface edits it on the 0..100 scale, and
/// [valueAt] gives the value the sound uses, in [unit].
class SoundParameter extends Equatable {
  /// Creates a [SoundParameter].
  const new({
    required this.key,
    required this.unit,
    required this.atMin,
    required this.atMax,
    this.exponential = false,
  });

  /// The parameter key (`brightness`, `decay`, `cutoff`, …).
  final String key;

  /// The unit [valueAt] returns.
  final SoundUnit unit;

  /// The value at setting 0.
  final double atMin;

  /// The value at setting 100.
  final double atMax;

  /// Whether the mapping is exponential rather than linear.
  final bool exponential;

  /// The value [setting] (clamped to 0..100) stands for.
  double valueAt(double setting) {
    final v = setting.isNaN ? 0.0 : setting.clamp(0.0, 100.0);
    if (exponential) return atMin * math.pow(atMax / atMin, v / 100.0);
    return atMin + (atMax - atMin) * v / 100.0;
  }

  @override
  List<Object?> get props => [key, unit, atMin, atMax, exponential];
}
