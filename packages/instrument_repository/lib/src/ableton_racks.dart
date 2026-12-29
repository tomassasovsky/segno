import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:instrument_repository/src/ableton_effects.dart';
import 'package:instrument_repository/src/ableton_note_effects.dart';
import 'package:instrument_repository/src/models/sound.dart';
import 'package:segno_engine/segno_engine.dart'
    show
        InstrumentDevice,
        InstrumentEffectSound,
        InstrumentEffectValues,
        InstrumentPad,
        InstrumentRackChain,
        InstrumentRange,
        InstrumentSampleZone,
        PadSample,
        kRackChainsMax,
        kRackReturnsMax;

/// The element name of a rack that plays as an instrument.
const abletonInstrumentRack = 'InstrumentGroupDevice';

/// The element name of a rack whose chains are pads.
const abletonDrumRack = 'DrumGroupDevice';

/// Whether [device] is a rack an instrument may play.
bool isPlayableRack(String device) =>
    device == abletonInstrumentRack || device == abletonDrumRack;

/// Whether an instrument can play [rack] ([soundOfRack]).
bool playsRack(AbletonPreset rack) => soundOfRack(rack) != null;

/// The sound of the instrument or drum rack [rack]. The values are the
/// stored ones, which already follow the rack's macros. A device that is off
/// is left out, and so is a chain that does not sound.
///
/// A rack with one chain that plays every key is that chain's sound, with its
/// effects and mixer in series; another is a sound of [AbletonSound.chains].
///
/// Null when nothing in the rack sounds, or it needs a device or a part of
/// one this build does not have.
AbletonSound? soundOfRack(AbletonPreset rack) {
  if (!isPlayableRack(rack.device) || !_isOn(rack)) return null;
  try {
    final sound = _rackSound(rack, rack.name);
    return sound == null || !_playable(sound) ? null : sound;
  } on _NotPlayed {
    return null;
  }
}

/// A rack asks for something this build does not play.
final class _NotPlayed implements Exception {
  const new();
}

bool _playable(AbletonSound sound) => isPlayableRack(sound.device)
    ? rackPartsOf(sound) != null
    : engineEffects(sound.effects) != null;

/// The sound [rack] plays, or null when nothing in it sounds. Throws
/// [_NotPlayed] for what this build does not play.
AbletonSound? _rackSound(AbletonPreset rack, String name) {
  final contents = rack.rack;
  if (contents == null) throw const _NotPlayed();
  // A soloed return is heard alone, with what is sent to it.
  if (contents.returns.any((each) => each.soloed)) throw const _NotPlayed();
  final drums = rack.device == abletonDrumRack;
  final selector = drums
      ? null
      : double.tryParse(contents.values['ChainSelector']?.raw ?? '');
  final chains = [
    for (final chain in _heard(contents, selector))
      ?_chainOf(chain, name, selector, drums: drums),
  ];
  if (chains.isEmpty) return null;
  final returns = [for (final each in contents.returns) _returnOf(each)];
  if (chains case [final only]
      when only.pad == null &&
          only.noteEffects.isEmpty &&
          only.rests == const ChainRests() &&
          only.keys == const ChainRange() &&
          only.velocities == const ChainRange() &&
          only.output == null &&
          only.sends.isEmpty) {
    return only.sound;
  }
  return AbletonSound(
    device: rack.device,
    presetName: name,
    values: const {},
    chains: List.unmodifiable(chains),
    returns: List.unmodifiable(returns),
  );
}

bool _isOn(AbletonPreset device) =>
    (device.rack?.values ?? device.values)['On']?.raw != 'false';

/// The chains of [rack] that sound: the soloed ones, muted or not, or when
/// there are none those not muted, and where the chain [selector] stands.
List<RackChain> _heard(RackContents rack, double? selector) {
  final soloed = rack.chains.where((chain) => chain.soloed);
  return [
    for (final chain in soloed.isEmpty ? rack.chains : soloed)
      if ((chain.soloed || chain.mixer['Speaker']?.raw != 'false') &&
          _selectorGain(chain, selector) != null)
        chain,
  ];
}

/// How loud the chain [selector] makes [chain], or null when it does not
/// reach it.
double? _selectorGain(RackChain chain, double? selector) {
  if (selector == null) return 1;
  final ChainRange(:low, :high, :fadeLow, :fadeHigh) = _rangeOf(
    chain,
    'BranchSelectorRange',
  );
  final at = selector.truncate();
  if (at < low || at > high) return null;
  double rise(double from, int over) => math.sin(math.pi / 2 * from / over);
  return (selector < fadeLow
          ? rise(selector - low + 1, fadeLow - low + 1)
          : 1) *
      (selector > fadeHigh
          ? rise(high - selector + 1, high - fadeHigh + 1)
          : 1);
}

/// The range [chain] stores as [name], whole where it stores none.
ChainRange _rangeOf(RackChain chain, String name) {
  int end(String end, int fallback) =>
      int.tryParse(chain.zone['$name/$end']?.raw ?? '') ?? fallback;
  final low = end('Min', 0).clamp(0, 127);
  final high = end('Max', 127).clamp(low, 127);
  final fadeLow = end('CrossfadeMin', low).clamp(low, high);
  return ChainRange(
    low: low,
    high: high,
    fadeLow: fadeLow,
    fadeHigh: end('CrossfadeMax', high).clamp(fadeLow, high),
  );
}

/// What [chain] plays in a rack named [name], or null when it has no
/// instrument that sounds.
AbletonChain? _chainOf(
  RackChain chain,
  String name,
  double? selector, {
  required bool drums,
}) {
  AbletonSound? sound;
  var instruments = 0;
  final noteEffects = <AbletonEffect>[];
  var rests = const ChainRests();
  final effects = <AbletonEffect>[];
  for (final device in chain.devices) {
    if (!_isOn(device)) continue;
    if (isPlayableRack(device.device)) {
      instruments++;
      sound = _rackSound(device, name);
    } else if (abletonDevices[device.device] case final table?) {
      instruments++;
      sound = table.soundOf(device) ?? (throw const _NotPlayed());
    } else if (abletonNoteEffects[device.device] case final table?) {
      final effect = table.effectOf(device) ?? (throw const _NotPlayed());
      if (table.plays(effect)) noteEffects.add(effect);
    } else if (isMpeControl(device)) {
      if (rests != const ChainRests()) throw const _NotPlayed();
      rests = restsOf(device) ?? (throw const _NotPlayed());
    } else {
      effects.addAll(_effectsOf(device));
    }
  }
  if (instruments > 1) throw const _NotPlayed();
  if (sound == null) return null;
  final velocities = _rangeOf(chain, 'VelocityRange');
  final note = drums ? chain.padNote : null;
  return AbletonChain(
    sound: AbletonSound(
      device: sound.device,
      presetName: name,
      values: sound.values,
      wavetables: sound.wavetables,
      zones: sound.zones,
      effects: List.unmodifiable([
        ...sound.effects,
        ...effects,
        ..._mixerOf(chain, _selectorGain(chain, selector)!),
      ]),
      chains: sound.chains,
      returns: sound.returns,
    ),
    noteEffects: List.unmodifiable(noteEffects),
    rests: rests,
    pad: note == null ? null : _padOf(chain, note),
    keys: _rangeOf(chain, 'KeyRange'),
    // Velocity 1 is the softest there is.
    velocities: velocities.low == 1 && velocities.fadeLow == 1
        ? ChainRange(high: velocities.high, fadeHigh: velocities.fadeHigh)
        : velocities,
    output: _outputOf(chain),
    sends: _sendsOf(chain),
  );
}

AbletonReturn _returnOf(RackChain chain) => AbletonReturn(
  effects: List.unmodifiable([
    if (chain.mixer['Speaker']?.raw == 'false')
      _silence
    else ...[
      for (final device in chain.devices)
        if (_isOn(device)) ..._effectsOf(device),
      ..._mixerOf(chain, 1),
    ],
  ]),
  output: _outputOf(chain),
  sends: _sendsOf(chain),
);

/// A return whose speaker is off: it takes what it is sent and gives nothing.
const _silence = AbletonEffect(
  device: abletonChainMixer,
  values: {'On': 1, 'Volume': 0, 'Panorama': 0},
);

ChainPad _padOf(RackChain chain, int note) {
  int stored(String name, int fallback, int most) =>
      (int.tryParse(chain.zone[name]?.raw ?? '') ?? fallback).clamp(0, most);
  return ChainPad(
    note: note,
    plays: stored('SendingNote', 60, 127),
    choke: stored('ChokeGroup', 0, 16),
  );
}

/// The effects [device] plays: itself, or a rack's one chain of them.
List<AbletonEffect> _effectsOf(AbletonPreset device) {
  if (device.device == 'AudioEffectGroupDevice') {
    final contents = device.rack;
    final chains = contents == null
        ? const <RackChain>[]
        : _heard(
            contents,
            double.tryParse(contents.values['ChainSelector']?.raw ?? ''),
          );
    if (chains.length != 1) throw const _NotPlayed();
    final chain = chains.single;
    final gain = _selectorGain(
      chain,
      double.tryParse(contents!.values['ChainSelector']?.raw ?? ''),
    );
    return [
      for (final each in chain.devices)
        if (_isOn(each)) ..._effectsOf(each),
      ..._mixerOf(chain, gain!),
    ];
  }
  final effect = abletonEffects[device.device]?.effectOf(
    device.device,
    device.values,
  );
  if (effect == null) throw const _NotPlayed();
  return [effect];
}

/// [chain]'s mixer, with the [gain] the chain selector gives it. One at its
/// start, or a chain of notes, which has none, adds nothing.
List<AbletonEffect> _mixerOf(RackChain chain, double gain) {
  if (!chain.mixer.containsKey('Volume')) return const [];
  final mixer = abletonEffects[abletonChainMixer]!.effectOf(
    abletonChainMixer,
    chain.mixer,
  );
  if (mixer == null) throw const _NotPlayed();
  final volume = mixer.values['Volume']! * gain;
  if (volume == 1 && mixer.values['Panorama'] == 0) return const [];
  return [
    AbletonEffect(
      device: mixer.device,
      values: Map.unmodifiable({...mixer.values, 'Volume': volume}),
    ),
  ];
}

int? _outputOf(RackChain chain) {
  final output = chain.returnOutput;
  if (output == null &&
      !const {null, '', 'AudioOut/None'}.contains(chain.output)) {
    throw const _NotPlayed();
  }
  return output;
}

/// The gain [chain] sends each return, without the ones after the last it
/// sends to.
List<double> _sendsOf(RackChain chain) {
  final last = chain.sends.lastIndexWhere((gain) => gain != null);
  return List.unmodifiable([
    for (final gain in chain.sends.take(last + 1)) gain ?? 0.0,
  ]);
}

/// One chain or return of a rack's sound, in the order the engine takes them.
final class RackPart {
  const new _chain(AbletonChain this.chain, this.rack) : back = null;

  const new _return(AbletonReturn this.back, this.rack) : chain = null;

  /// The chain it is; null for a return.
  final AbletonChain? chain;

  /// The return it is; null for a chain.
  final AbletonReturn? back;

  /// The part, by its place, that is the rack this is in; null for the
  /// slot's own.
  final int? rack;

  /// Its effects.
  List<AbletonEffect> get effects => chain?.sound.effects ?? back!.effects;

  /// This part with [load], what it plays that had to be read, or null when
  /// this build does not play it.
  InstrumentRackChain? loaded([RackLoad load = const RackLoad()]) {
    final values = engineEffects(effects);
    if (values == null) return null;
    final effectValues = [
      for (final (i, effect) in values.indexed)
        InstrumentEffectValues(
          effect.effect,
          effect.values,
          sound: load.responses[i],
        ),
    ];
    final chain = this.chain;
    if (chain == null) {
      return InstrumentRackChain.returning(
        rack: rack,
        effects: effectValues,
        out: back!.output,
        sends: back!.sends,
      );
    }
    final AbletonChain(:sound, :rests, :pad) = chain;
    final noteEffects = engineNoteEffects(chain.noteEffects);
    final nested = isPlayableRack(sound.device);
    final table = abletonDevices[sound.device];
    final deviceValues = nested ? const <double>[] : table?.engineValues(sound);
    if (deviceValues == null || noteEffects == null) return null;
    return InstrumentRackChain(
      device: nested ? InstrumentDevice.rack : table!.engine,
      rack: rack,
      values: deviceValues,
      zones: load.zones,
      samples: load.pads,
      wavetables: load.wavetables,
      effects: effectValues,
      noteEffects: noteEffects,
      modulation: rests.modulation,
      pressure: rests.pressure,
      slide: rests.slide,
      pad: pad == null
          ? null
          : InstrumentPad(note: pad.note, plays: pad.plays, choke: pad.choke),
      keys: _engineRange(chain.keys),
      velocities: _engineRange(chain.velocities),
      out: chain.output,
      sends: chain.sends,
    );
  }

  static InstrumentRange _engineRange(ChainRange range) => InstrumentRange(
    low: range.low,
    high: range.high,
    fadeLow: range.fadeLow,
    fadeHigh: range.fadeHigh,
  );
}

/// What a [RackPart] plays that is read from files.
final class RackLoad {
  /// A load; nothing unless it says otherwise.
  const new({
    this.zones = const [],
    this.pads = const [],
    this.wavetables = const [],
    this.responses = const {},
  });

  /// The zones of its sample player.
  final List<InstrumentSampleZone> zones;

  /// The pads' samples of its drum sampler.
  final List<PadSample> pads;

  /// The wavetables of its oscillators.
  final List<Float32List> wavetables;

  /// The responses its effects play, by their places among them.
  final Map<int, InstrumentEffectSound> responses;
}

/// The parts of the rack [sound], a rack before what it holds and its chains
/// before its returns, or null when this build does not play one of them.
List<RackPart>? rackPartsOf(AbletonSound sound) {
  final parts = <RackPart>[];
  return _addParts(sound, null, parts) &&
          parts.length <= kRackChainsMax &&
          engineEffects(sound.effects) != null
      ? parts
      : null;
}

bool _addParts(AbletonSound rack, int? within, List<RackPart> parts) {
  final AbletonSound(:returns) = rack;
  if (rack.values.isNotEmpty || returns.length > kRackReturnsMax) return false;
  bool routed(int? output, List<double> sends) =>
      (output == null || (output >= 0 && output < returns.length)) &&
      sends.length <= returns.length;
  for (final chain in rack.chains) {
    final part = RackPart._chain(chain, within);
    if (!routed(chain.output, chain.sends) ||
        !(part.loaded()?.isValid ?? false)) {
      return false;
    }
    final at = parts.length;
    parts.add(part);
    if (isPlayableRack(chain.sound.device) &&
        !_addParts(chain.sound, at, parts)) {
      return false;
    }
  }
  for (final (i, back) in returns.indexed) {
    final part = RackPart._return(back, within);
    // A return does not feed itself.
    if (!routed(back.output, back.sends) ||
        back.output == i ||
        (back.sends.elementAtOrNull(i) ?? 0) != 0 ||
        !(part.loaded()?.isValid ?? false)) {
      return false;
    }
    parts.add(part);
  }
  return true;
}
