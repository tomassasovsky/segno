import 'dart:math' as math;

import 'package:ableton_preset/ableton_preset.dart';
import 'package:instrument_repository/src/models/sound.dart';
import 'package:segno_engine/segno_engine.dart'
    show InstrumentNoteEffect, InstrumentNoteEffectValues, kNoteEffectsMax;

/// A Live MIDI effect this build plays before an instrument: the engine's
/// effect, and its parameters by preset name in the engine's order.
final class AbletonNoteEffectTable {
  /// A note effect's table.
  const new({
    required this.engine,
    required this.parameters,
    this.off = const [],
    this.most = const {},
    this.idle = const {},
  });

  /// The engine's effect.
  final InstrumentNoteEffect engine;

  /// Every parameter the engine takes, by its name in the preset, in the
  /// engine's order. The engine keeps each in its range.
  final List<String> parameters;

  /// The parameters of what the engine does not play, by their names in the
  /// preset: each at 0 or off.
  final List<String> off;

  /// The highest value the engine plays of a parameter that has higher ones.
  final Map<String, double> most;

  /// The settings with which it leaves the notes as they are.
  final Map<String, double> idle;

  /// The effect [device] stores, or null when it does not store every
  /// parameter as a finite number, has one of [off] on or one above its
  /// [most].
  AbletonEffect? effectOf(AbletonPreset device) {
    double? stored(String name) {
      final value = switch (device.values[name]?.raw) {
        'true' => 1.0,
        'false' => 0.0,
        final raw => double.tryParse(raw ?? ''),
      };
      return value != null && value.isFinite ? value : null;
    }

    if (off.any((name) => (stored(name) ?? 0) != 0)) return null;
    final values = <String, double>{};
    for (final name in [...parameters, ...idle.keys]) {
      final value = stored(name);
      if (value == null || value > (most[name] ?? value)) return null;
      values[name] = value;
    }
    return AbletonEffect(
      device: device.device,
      values: Map.unmodifiable(values),
    );
  }

  /// Whether [effect], one of these, does anything to a note.
  bool plays(AbletonEffect effect) => !idle.entries.any(
    (setting) => effect.values[setting.key] == setting.value,
  );
}

/// The MIDI effects this build plays from presets, by their element name.
const Map<String, AbletonNoteEffectTable> abletonNoteEffects = {
  'MidiVelocity': AbletonNoteEffectTable(
    engine: InstrumentNoteEffect.velocity,
    parameters: [
      'Drive',
      'Compand',
      'Random',
      'Mode',
      'MaxOut',
      'MinOut',
      'Range',
      'Lowest',
    ],
    // At 1 it changes the velocity keys are let go at, which nothing here
    // plays.
    idle: {'Operation': 1},
  ),
  'MidiChord': AbletonNoteEffectTable(
    engine: InstrumentNoteEffect.chord,
    parameters: [
      'Shift1',
      'Shift2',
      'Shift3',
      'Shift4',
      'Shift5',
      'Shift6',
      'Velocity1',
      'Velocity2',
      'Velocity3',
      'Velocity4',
      'Velocity5',
      'Velocity6',
      'Chance1',
      'Chance2',
      'Chance3',
      'Chance4',
      'Chance5',
      'Chance6',
    ],
    off: ['Strum', 'UseCurrentScale'],
  ),
  'MidiPitcher': AbletonNoteEffectTable(
    engine: InstrumentNoteEffect.pitch,
    parameters: ['Pitch', 'Lowest', 'Range', 'RangeMode'],
    off: ['UseCurrentScale'],
  ),
  'MidiScale': AbletonNoteEffectTable(
    engine: InstrumentNoteEffect.scale,
    parameters: [
      'Base',
      'Transpose',
      'Fold',
      'Lowest',
      'Range',
      'Mapping.0',
      'Mapping.1',
      'Mapping.2',
      'Mapping.3',
      'Mapping.4',
      'Mapping.5',
      'Mapping.6',
      'Mapping.7',
      'Mapping.8',
      'Mapping.9',
      'Mapping.10',
      'Mapping.11',
    ],
    off: ['UseCurrentScale'],
  ),
  'MidiRandom': AbletonNoteEffectTable(
    engine: InstrumentNoteEffect.random,
    parameters: ['Chance', 'Choices', 'Scale', 'Sign', 'Alternate'],
    off: ['UseCurrentScale'],
  ),
  'MidiArpeggiator': AbletonNoteEffectTable(
    engine: InstrumentNoteEffect.arpeggiator,
    parameters: [
      'Mode',
      'PatternOffset',
      'RepeatCount',
      'SyncState',
      'SyncedRate',
      'FreeRate',
      'Gate',
      'Retrigger',
      'RetriggerInterval',
      'Hold',
      'TransposeMode',
      'TransposeKey',
      'TransposeSteps',
      'TransposeDistance',
      'VelocitySwitch',
      'RetriggerVelocity',
      'VelocityDecay',
      'VelocityTarget',
      'RandomStepsCompatibilityMode',
    ],
    off: ['Groove', 'UseCurrentScale'],
    // Semitones, major and minor; the other scales come after them.
    most: {'TransposeMode': 2},
  ),
  'MidiNoteLength': AbletonNoteEffectTable(
    engine: InstrumentNoteEffect.noteLength,
    parameters: [
      'Mode',
      'Latch',
      'SyncState',
      'SyncedLength',
      'TimeLength',
      'Gate',
      'Balance',
      'DecayTime',
      'DecayKeyScale',
    ],
  ),
};

/// [effects] as the engine takes them, or null when they are more than a
/// chain holds ([kNoteEffectsMax]), or one is not one this build plays.
List<InstrumentNoteEffectValues>? engineNoteEffects(
  List<AbletonEffect> effects,
) {
  if (effects.length > kNoteEffectsMax) return null;
  final out = <InstrumentNoteEffectValues>[];
  for (final effect in effects) {
    final table = abletonNoteEffects[effect.device];
    if (table == null) return null;
    final values = [for (final name in table.parameters) ?effect.values[name]];
    if (values.length != table.parameters.length) return null;
    out.add(InstrumentNoteEffectValues(table.engine, values));
  }
  return out;
}

/// Whether [device] is Live's MPE Control, which gives the notes of a
/// keyboard that sends none the pressure and slide a sound is made for.
bool isMpeControl(AbletonPreset device) =>
    device.device == 'MxDeviceMidiEffect' &&
    device.values['Patch']?.raw == 'MPE Control.amxd';

/// Where the MPE Control [device] has the expression after it rest, or null
/// when it stores something that is no number.
ChainRests? restsOf(AbletonPreset device) {
  var whole = true;
  double stored(String name, double fallback) {
    final raw = device.values[name]?.raw;
    if (raw == null) return fallback;
    final value = double.tryParse(raw);
    whole &= value != null && value.isFinite;
    return value ?? fallback;
  }

  double? rest(String source, String on, double start) {
    if (stored(on, 1) == 0) return null;
    double setting(String name, double fallback) =>
        stored('${source}_$name', fallback);
    return _shaped(
      start,
      least: setting('Min', 0),
      most: setting('Max', 127),
      bend: setting('Curve1', 0),
      lowerBend: setting('Curve_link', 1) == 0
          ? setting('Curve2', 0)
          : -setting('Curve1', 0),
      middle: setting('CurveType', 0) == 0
          ? null
          : (setting('Mid X', 64), setting('Mid Y', 64)),
    );
  }

  bool set(String name) => stored('Settings/$name', 0) != 0;
  // Relative, a slide starts in the middle.
  final relative = stored('Settings/SlideBehavior', 0) == 1;
  var pressure = rest('press', 'Pressure On', stored('Press Default', 0));
  var slide = rest(
    'slide',
    'Slide On',
    relative ? 64 : stored('Slide Default', 0),
  );
  if (set('Press <> Slide')) (pressure, slide) = (slide, pressure);
  final wheel = set('Slide-->Modwheel');
  return whole
      ? ChainRests(
          modulation: wheel ? slide : null,
          pressure: pressure,
          slide: wheel ? null : slide,
        )
      : null;
}

/// [value], 0..127, along a curve from [least] to [most], 0..1: one curve, or
/// two that meet at [middle].
double _shaped(
  double value, {
  required double least,
  required double most,
  required double bend,
  required double lowerBend,
  required (double, double)? middle,
}) {
  final at = value.clamp(0, 127).toDouble();
  final y = switch (middle) {
    (final x, final y) when at < x => y * _curve(at / x, lowerBend) / 127,
    (final x, final y) when x < 127 =>
      (y + (127 - y) * _curve((at - x) / (127 - x), bend)) / 127,
    _ => _curve(at / 127, bend),
  };
  // A whole number of 127ths, as Live gives it.
  return (least * (1 - y) + most * y).truncate().clamp(0, 127) / 127;
}

/// [x], 0..1, along the curve Max draws between two points for [bend], -1..1.
double _curve(double x, double bend) {
  if (bend == 0) return x;
  if (bend < 0) return 1 - _curve(1 - x, -bend);
  final steep = 0.91 * math.pow(1.2 * bend, 0.41);
  final power = steep / (1 - steep);
  return (math.exp(power * x) - 1) / (math.exp(power) - 1);
}
