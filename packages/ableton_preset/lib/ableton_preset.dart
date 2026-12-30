/// Reads Ableton Live device presets from the user's own library.
///
/// `AbletonPresetReader` reads one `.adv` or `.adg` into an `AbletonPreset`
/// (the device, every parameter's stored value, and what it could not
/// read). A `DeviceSchema` such as `DriftSchema` types those values, and
/// `PresetLibrary.scan` lists a folder's presets by device and Live's
/// folder names. No Ableton presets or data are part of this package.
library;

export 'src/ableton_preset.dart';
export 'src/ableton_rack.dart';
export 'src/analog_schema.dart';
export 'src/collision_schema.dart';
export 'src/device_schema.dart';
export 'src/drift_schema.dart';
export 'src/drum_sampler_schema.dart';
export 'src/electric_schema.dart';
export 'src/hybrid_responses.dart';
export 'src/impulse_schema.dart';
export 'src/library_index.dart';
export 'src/live_samples.dart';
export 'src/live_wavetables.dart';
export 'src/meld_schema.dart';
export 'src/operator_schema.dart';
export 'src/preset_library.dart';
export 'src/preset_reader.dart';
export 'src/sampler_schema.dart';
export 'src/tension_schema.dart';
export 'src/wavetable_schema.dart';
