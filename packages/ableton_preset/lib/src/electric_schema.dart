import 'package:ableton_preset/src/device_schema.dart';

/// Every parameter Segno's Electric plays, typed. Its presets store it as
/// `LoungeLizard`: knob positions 0..1, the transpose in semitones with 12 in
/// tune, the voice count and the pickup model by index.
///
/// The parameters are in the order Segno's device takes them, each over the
/// range it keeps. What else a preset stores (the device's own On switch, how
/// Live draws it) is not here, so reading one lists it as unmapped.
final class ElectricSchema extends DeviceSchema {
  /// Electric's schema.
  new() : super(device: 'LoungeLizard', parameters: _parameters);

  static final List<ParameterSpec> _parameters = List.unmodifiable(
    <ParameterSpec>[
      const IndexSpec('Polyphony', 31),
      const NumberSpec('PitchBendRange', 0, 1),
      const NumberSpec('PerNotePitchBendRange', 0, 48),
      const NumberSpec('Volume', 0, 1),
      const IntegerSpec('KeyboardTranspose', 0, 24),
      const NumberSpec('KeyboardFineTune', 0, 1),
      const NumberSpec('KeyboardStretch', 0, 1),
      const NumberSpec('MalletStiffness', 0, 1),
      const NumberSpec('MalletStiffnessKeyboard', 0, 1),
      const NumberSpec('MalletStiffnessVelocity', 0, 1),
      const NumberSpec('MalletForceStrength', 0, 1),
      const NumberSpec('MalletForceKeyboard', 0, 1),
      const NumberSpec('MalletForceVelocity', 0, 1),
      const NumberSpec('MalletNoisePitch', 0, 1),
      const NumberSpec('MalletNoiseDecay', 0, 1),
      const NumberSpec('MalletNoiseAmount', 0, 1),
      const NumberSpec('MalletNoiseKeyboardScaling', 0, 1),
      const NumberSpec('ForkReleaseTime', 0, 1),
      const NumberSpec('ForkTineDecay', 0, 1),
      const NumberSpec('ForkTineVolume', 0, 1),
      const NumberSpec('ForkTineKeyboardScaling', 0, 1),
      const NumberSpec('ForkTineColor', 0, 1),
      const NumberSpec('ForkToneBarDecay', 0, 1),
      const NumberSpec('ForkToneBarVolume', 0, 1),
      const NumberSpec('PickupSymmetry', 0, 1),
      const NumberSpec('PickupDistance', 0, 1),
      const IndexSpec('PickupModel', 2),
      const NumberSpec('PickupAmpIn', 0, 1),
      const NumberSpec('PickupAmpOut', 0, 1),
      const NumberSpec('PickupAmpKeyboardScaling', 0, 1),
      const NumberSpec('DamperTone', 0, 1),
      const NumberSpec('DamperAmount', 0, 1),
      const NumberSpec('DamperBalance', 0, 1),
    ],
  );
}
