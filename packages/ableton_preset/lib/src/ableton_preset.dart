// cspell:words Wavetable

import 'package:ableton_preset/src/ableton_rack.dart';
import 'package:meta/meta.dart';

/// What a preset file holds: one device, or a rack of devices.
enum PresetKind {
  /// An `.adv`: one device and its parameters.
  device,

  /// An `.adg`: a rack (Instrument, Audio Effect, MIDI Effect or Drum Rack)
  /// holding devices in chains ([AbletonPreset.rack]).
  rack,
}

/// A parameter's value as the preset stores it.
///
/// [raw] is the `Value` attribute, unparsed: a number in the parameter's
/// own unit, an enum index, or `true`/`false`. The parameter's stored
/// `MidiControllerRange` is not read: it is the range a MIDI controller
/// maps onto, which a user can narrow, so it is not the device's range.
@immutable
final class StoredValue {
  /// A stored value.
  const new(this.raw);

  /// The `Value` attribute as written in the file.
  final String raw;

  @override
  bool operator ==(Object other) => other is StoredValue && other.raw == raw;

  @override
  int get hashCode => raw.hashCode;

  @override
  String toString() => 'StoredValue($raw)';
}

/// One Live device preset, as read from its file.
final class AbletonPreset {
  /// A read preset.
  const new({
    required this.device,
    required this.kind,
    required this.name,
    required this.folderPath,
    required this.values,
    required this.unread,
    this.sampleParts = const [],
    this.rack,
  });

  /// The device's element name in the file: `Drift`, `Operator`,
  /// `InstrumentVector` (Wavetable) and so on. For a rack, the rack's own
  /// device (`InstrumentGroupDevice`, `AudioEffectGroupDevice` ...).
  final String device;

  /// Whether the file is one device or a rack.
  final PresetKind kind;

  /// The preset's name: its file name without the extension, as Live's
  /// browser shows it.
  final String name;

  /// The folders between the library's root and the file, outermost first
  /// (`['Instruments', 'Drift', 'Bass']`). Empty when read on its own.
  final List<String> folderPath;

  /// Every parameter of the device, by name, in file order. Empty for a
  /// rack, whose own are in [rack]. The name is the element's
  /// (`Filter_Frequency`), after the names of the elements it sits in
  /// (`Operator.0/Tune/Coarse`). A connection's is the target it names
  /// (`ModulationConnections/MeldVoice_EngineA_Pan/ModulationAmounts.0`).
  final Map<String, StoredValue> values;

  /// Elements of the device the reader could not read as a parameter and
  /// does not know to be Live's own bookkeeping, named as in [values].
  final List<String> unread;

  /// The sample zones of a sample player (Simpler, Sampler), in file order:
  /// each zone's settings by name inside its `MultiSamplePart`, read as
  /// [values] reads the device's (`KeyRange/Min`,
  /// `SampleRef/FileRef/RelativePath`). Kept out of [values], where zones
  /// would share their names. Empty for other devices.
  final List<Map<String, StoredValue>> sampleParts;

  /// What a rack holds; null for one device, and for a rack read without its
  /// contents.
  final RackContents? rack;
}
