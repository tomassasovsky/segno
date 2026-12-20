import 'package:ableton_preset/src/ableton_preset.dart';
import 'package:ableton_preset/src/device_schema.dart';
import 'package:ableton_preset/src/sampler_schema.dart';

/// Impulse's element name in a preset.
const impulseDevice = 'InstrumentImpulse';

/// How many sample slots Impulse has.
const impulseSlotCount = 8;

/// The settings each of Impulse's slots stores, by their name before the
/// slot's index (`StartTune` is `StartTune.0` for the first slot), in the
/// order Segno's device takes them, each over the range it keeps: the
/// sample's start, transpose and stretch, the saturator, the filter, the
/// decay, and volume and pan.
final List<ParameterSpec> impulseSlotParameters = List.unmodifiable(
  const <ParameterSpec>[
    NumberSpec('StartStart', 0, 100),
    SwitchSpec('StartSoft'),
    NumberSpec('StartTune', -48, 48),
    NumberSpec('StartVelocity', 0, 1),
    NumberSpec('StartRandom', 0, 1),
    SwitchSpec('StartStretchType'),
    NumberSpec('StartStretch', -1, 1),
    NumberSpec('StartStretchVel', -1, 1),
    SwitchSpec('DecaySatOn'),
    NumberSpec('DecayDrive', 0, 36),
    SwitchSpec('FilterOn'),
    IndexSpec('FilterType', 7),
    NumberSpec('FilterFreq', 30, 18500),
    NumberSpec('FilterQ', 0.3000000119, 10),
    NumberSpec('FilterVelocity', 0, 1),
    NumberSpec('FilterRandom', 0, 1),
    SwitchSpec('DecayDecayType'),
    NumberSpec('DecayDecay', 5, 10000),
    NumberSpec('VolumePan', -1, 1),
    NumberSpec('VolumePanVel', 0, 1),
    NumberSpec('VolumePanRand', 0, 1),
    NumberSpec('VolumeVolume', -36, 36),
    NumberSpec('VolumeVolumeVel', 0, 1),
    SwitchSpec('VolumeSolo'),
    SwitchSpec('VolumeMute'),
  ],
);

/// Every setting of one of Impulse's slot samples Segno's device takes, in
/// its order: the slot, and the frames the sample plays from and to. A
/// slot's sample also names its place ([samplerZonePlace]), which is text,
/// not a setting.
final List<ParameterSpec> impulseZoneParameters = List.unmodifiable(
  const <ParameterSpec>[
    IntegerSpec('Slot', 0, impulseSlotCount - 1),
    NumberSpec('Start', 0, 2147483647),
    NumberSpec('End', 0, 2147483647),
  ],
);

/// The samples [preset] (an Impulse preset) holds in its slots, each in the
/// form of a sample player's zone: its place ([samplerZonePlace]) and the
/// settings [impulseZoneParameters] names. A slot with no sample has none,
/// and a preset of another device or a rack holds none.
List<Map<String, StoredValue>> impulseSamples(AbletonPreset preset) => [
  if (preset.kind == PresetKind.device && preset.device == impulseDevice)
    for (var slot = 0; slot < impulseSlotCount; slot++)
      if (preset.values['TabSample.$slot/Value/$samplerZonePlace']
          case final place?)
        {
          samplerZonePlace: place,
          'Slot': StoredValue('$slot'),
          'Start': ?preset.values['TabAlpha.$slot'],
          'End': ?preset.values['TabOmega.$slot'],
        },
];

/// Impulse's parameters Segno plays, typed: the device's global volume,
/// time and transpose and its slot 7 and 8 link, then each slot's
/// [impulseSlotParameters], in the order Segno's device takes them. The
/// slots' samples are read apart ([impulseSamples]).
final class ImpulseSchema extends DeviceSchema {
  /// Impulse's schema.
  new() : super(device: impulseDevice, parameters: _parameters);

  static final List<ParameterSpec> _parameters = List.unmodifiable(
    <ParameterSpec>[
      const NumberSpec('GlobalVolume', -36, 36),
      const NumberSpec('GlobalTime', -1, 1),
      const NumberSpec('GlobalPitch', -48, 48),
      const SwitchSpec('LinkVoices7and8'),
      for (var slot = 0; slot < impulseSlotCount; slot++)
        for (final spec in impulseSlotParameters) _inSlot(spec, slot),
    ],
  );

  /// [spec] as slot [slot] stores it.
  static ParameterSpec _inSlot(ParameterSpec spec, int slot) {
    final name = '${spec.name}.$slot';
    return switch (spec) {
      NumberSpec(:final min, :final max) => NumberSpec(name, min, max),
      IndexSpec(:final count) => IndexSpec(name, count),
      _ => SwitchSpec(name),
    };
  }
}
