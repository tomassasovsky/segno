import 'package:ableton_preset/ableton_preset.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:instrument_repository/src/ableton_effects.dart';
import 'package:instrument_repository/src/models/sound.dart';

/// The element name of a rack that plays as an instrument.
const abletonInstrumentRack = 'InstrumentGroupDevice';

/// Whether an instrument can play [rack] ([soundOfRack]).
bool playsRack(AbletonPreset rack) => soundOfRack(rack) != null;

/// The sound of the instrument rack [rack]: its one instrument, then its
/// effects and its chains' mixers in series, racks inside it included. The
/// values are the stored ones, which already follow the rack's macros. A
/// device that is off is left out.
///
/// Null when the rack plays two chains side by side, plays only some keys,
/// or needs a device or a part of one this build does not have.
AbletonSound? soundOfRack(AbletonPreset rack) {
  if (rack.device != abletonInstrumentRack || !_Series._isOn(rack)) return null;
  final series = _Series();
  if (!series.addRack(rack)) return null;
  final instrument = series.instrument;
  final sound = instrument == null
      ? null
      : abletonDevices[instrument.device]!.soundOf(instrument);
  if (sound == null || engineEffects(series.effects) == null) return null;
  return AbletonSound(
    device: sound.device,
    presetName: rack.name,
    values: sound.values,
    wavetables: sound.wavetables,
    zones: sound.zones,
    effects: List.unmodifiable(series.effects),
  );
}

/// A rack's devices in the order the sound passes them.
final class _Series {
  AbletonPreset? instrument;
  final effects = <AbletonEffect>[];

  /// Adds what [rack] plays; false when this build cannot play it.
  bool addRack(AbletonPreset rack) {
    final contents = rack.rack;
    if (contents == null) return false;
    final chains = _heard(contents);
    if (chains.length != 1 || !_playsAllKeys(chains.single)) return false;
    final chain = chains.single;
    for (final device in chain.devices) {
      if (!_isOn(device)) continue;
      if (!_add(device)) return false;
    }
    return _addMixer(chain.mixer);
  }

  bool _add(AbletonPreset device) {
    // A drum rack's pads play one key each.
    if (device.device == 'DrumGroupDevice') return false;
    if (device.kind == PresetKind.rack) return addRack(device);
    if (abletonDevices.containsKey(device.device)) {
      if (instrument != null) return false;
      instrument = device;
      return true;
    }
    final effect = abletonEffects[device.device]?.effectOf(
      device.device,
      device.values,
    );
    if (effect == null) return false;
    effects.add(effect);
    return true;
  }

  /// A mixer at its start, or a chain of notes, which has none, adds nothing.
  bool _addMixer(Map<String, StoredValue> mixer) {
    if (!mixer.containsKey('Volume')) return true;
    final effect = abletonEffects[abletonChainMixer]!.effectOf(
      abletonChainMixer,
      mixer,
    );
    if (effect == null) return false;
    if (effect.values['Volume'] != 1 || effect.values['Panorama'] != 0) {
      effects.add(effect);
    }
    return true;
  }

  static bool _isOn(AbletonPreset device) =>
      (device.rack?.values ?? device.values)['On']?.raw != 'false';

  /// The chains of [rack] that sound: not muted, among the soloed ones when
  /// there are any, and within the chain selector's reach.
  static List<RackChain> _heard(RackContents rack) {
    final selector = double.tryParse(rack.values['ChainSelector']?.raw ?? '');
    final soloed = rack.chains.where((chain) => chain.soloed);
    return [
      for (final chain in soloed.isEmpty ? rack.chains : soloed)
        if (chain.mixer['Speaker']?.raw != 'false' && _reached(chain, selector))
          chain,
    ];
  }

  static bool _reached(RackChain chain, double? selector) {
    final min = double.tryParse(
      chain.zone['BranchSelectorRange/Min']?.raw ?? '',
    );
    final max = double.tryParse(
      chain.zone['BranchSelectorRange/Max']?.raw ?? '',
    );
    return selector == null ||
        min == null ||
        max == null ||
        (selector >= min && selector <= max);
  }

  /// Whether [chain] takes every key at every velocity, at full level.
  static bool _playsAllKeys(RackChain chain) => const {
    'KeyRange/Min': '0',
    'KeyRange/CrossfadeMin': '0',
    'KeyRange/Max': '127',
    'KeyRange/CrossfadeMax': '127',
    'VelocityRange/Min': '1',
    'VelocityRange/CrossfadeMin': '1',
    'VelocityRange/Max': '127',
    'VelocityRange/CrossfadeMax': '127',
  }.entries.every((e) => (chain.zone[e.key]?.raw ?? e.value) == e.value);
}
