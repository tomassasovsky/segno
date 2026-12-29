import 'package:ableton_preset/src/ableton_preset.dart';
import 'package:meta/meta.dart';

/// What a rack holds: its macros, and its chains side by side.
///
/// Live stores a mapped parameter at the value its macro gives it, so a rack
/// plays from its devices' own values without working its macros out.
@immutable
final class RackContents {
  /// A rack's contents.
  const new({
    required this.values,
    required this.chains,
    this.returns = const [],
  });

  /// The rack device's own parameters, by name: `On`, `ChainSelector`,
  /// `MacroControls.0` to `.15` and their `MacroDisplayNames`.
  final Map<String, StoredValue> values;

  /// Its chains, in Live's order.
  final List<RackChain> chains;

  /// Its return chains, which the chains' `Send`s feed. Only a Drum Rack
  /// has them.
  final List<RackChain> returns;
}

/// One chain of a rack: devices in series, then the chain's mixer.
@immutable
final class RackChain {
  /// A chain.
  const new({
    required this.name,
    required this.soloed,
    required this.zone,
    required this.mixer,
    required this.devices,
    this.output,
    this.sends = const [],
  });

  /// The chain's name; empty when Live names it after its devices.
  final String name;

  /// Whether the chain is soloed.
  final bool soloed;

  /// What the chain plays, by name: `KeyRange/Min`, `VelocityRange/Max`,
  /// `BranchSelectorRange/CrossfadeMin` and so on; for a Drum Rack's pad,
  /// `ReceivingNote`, `SendingNote` and `ChokeGroup`.
  final Map<String, StoredValue> zone;

  /// The chain's mixer, by name: `Volume` (a gain), `Panorama` (-1 to 1)
  /// and `Speaker` (off when the chain is muted).
  final Map<String, StoredValue> mixer;

  /// The chain's devices, in series; a rack among them has its own
  /// [AbletonPreset.rack]. A device's `On` is among its values.
  final List<AbletonPreset> devices;

  /// Where its sound goes, as Live stores it: null or `AudioOut/None` for the
  /// rack's own sum, or one of the rack's returns ([returnOutput]).
  final String? output;

  /// The gain it sends each return of its rack, in their order; null for one
  /// that is not connected.
  final List<double?> sends;

  /// The return of its rack [output] names, or null when it names none.
  int? get returnOutput {
    final match = RegExp(
      r'^AudioOut/RELATIVE/DeviceIn\.PARENT\.R(\d+),ChainIn$',
    ).firstMatch(output ?? '');
    return match == null ? null : int.parse(match[1]!);
  }

  /// The MIDI note a Drum Rack's pad answers; null for another rack's chain,
  /// and for a stored value that is no note.
  /// Live stores pads from the top of the keyboard down.
  int? get padNote {
    final stored = int.tryParse(zone['ReceivingNote']?.raw ?? '');
    return stored == null || stored < 1 || stored > 128 ? null : 128 - stored;
  }
}
