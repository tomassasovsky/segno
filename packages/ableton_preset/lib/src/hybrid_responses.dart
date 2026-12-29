import 'package:ableton_preset/src/sampler_schema.dart';

/// Where a Hybrid Reverb names the impulse response it plays: its place
/// among Live's samples (`Samples/...`), as a value of the device. The
/// second file is there when the response has one for each side of the
/// input.
const hybridResponsePlaces = [
  'ImpulseResponseHandler/SampleSlot/Value/$samplerZonePlace',
  'ImpulseResponseHandler/SampleSlotTrueStereo/Value/$samplerZonePlace',
];
