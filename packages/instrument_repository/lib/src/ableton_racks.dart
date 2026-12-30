import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:instrument_repository/src/ableton_effect_path.dart';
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

/// The element name of a rack of effects.
const abletonEffectRack = 'AudioEffectGroupDevice';

/// The element name of a rack of note effects.
const abletonNoteEffectRack = 'MidiEffectGroupDevice';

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
/// So is a chain whose sound goes through effects side by side: a rack of that
/// one chain, with returns for them.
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
  final selector = drums ? null : _selectorOf(contents);
  final chains = [
    for (final chain in _heard(contents, selector))
      ?_chainOf(chain, name, selector, drums: drums),
  ];
  if (chains.isEmpty) return null;
  final router = EffectRouter([
    for (final (i, each) in contents.returns.indexed)
      (_returnPathOf(each), _returnRouteOf(each, i)),
  ]);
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
    returns: router.returns,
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
  var noteEffects = <AbletonEffect>[];
  var rests = const ChainRests();
  final path = <EffectStage>[];
  for (final device in _devicesOf(chain)) {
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
      path.addAll(_stagesOf(device));
    }
  }
  if (instruments > 1) throw const _NotPlayed();
  if (sound == null) return null;
  path.addAll(_mixerOf(chain, _selectorGain(chain, selector)!));
  var (:effects, :split, :after) = firstSplitOf(path);
  while (split != null) {
    final router = EffectRouter();
    final (:output, :sends) = router.into(split.paths, _rackSoundItself);
    sound = AbletonSound(
      device: abletonInstrumentRack,
      presetName: name,
      values: const {},
      chains: List.unmodifiable([
        AbletonChain(
          sound: _withEffects(sound!, name, effects),
          noteEffects: List.unmodifiable(noteEffects),
          rests: rests,
          output: output,
          sends: sends,
        ),
      ]),
      returns: router.returns,
    );
    noteEffects = [];
    rests = const ChainRests();
    (:effects, :split, :after) = firstSplitOf(after);
  }
  final note = drums ? chain.padNote : null;
  return AbletonChain(
    sound: _withEffects(sound!, name, effects),
    noteEffects: List.unmodifiable(noteEffects),
    rests: rests,
    pad: note == null ? null : _padOf(chain, note),
    keys: _rangeOf(chain, 'KeyRange'),
    velocities: _velocitiesOf(chain),
    output: _outputOf(chain),
    sends: _sendsOf(chain),
  );
}

const EffectRoute _rackSoundItself = (output: null, sends: []);

/// The velocities [chain] plays, of which 1 is the softest there is.
ChainRange _velocitiesOf(RackChain chain) {
  final range = _rangeOf(chain, 'VelocityRange');
  return range.low == 1 && range.fadeLow == 1
      ? ChainRange(high: range.high, fadeHigh: range.fadeHigh)
      : range;
}

/// The devices of [chain] that are on, with those of a rack of note effects
/// in its place: of its one chain, when that plays every note.
Iterable<AbletonPreset> _devicesOf(RackChain chain) sync* {
  for (final device in chain.devices.where(_isOn)) {
    if (device.device != abletonNoteEffectRack) {
      yield device;
      continue;
    }
    final rack = device.rack;
    final selector = _selectorOf(rack);
    if (_heard(rack!, selector) case [final only]
        when _selectorGain(only, selector) == 1 &&
            _rangeOf(only, 'KeyRange') == const ChainRange() &&
            _velocitiesOf(only) == const ChainRange()) {
      yield* _devicesOf(only);
    } else {
      throw const _NotPlayed();
    }
  }
}

/// [sound] with [more] after its effects.
AbletonSound _withEffects(
  AbletonSound sound,
  String name,
  List<AbletonEffect> more,
) => AbletonSound(
  device: sound.device,
  presetName: name,
  values: sound.values,
  wavetables: sound.wavetables,
  zones: sound.zones,
  effects: List.unmodifiable([...sound.effects, ...more]),
  chains: sound.chains,
  returns: sound.returns,
);

List<EffectStage> _returnPathOf(RackChain chain) => [
  if (chain.mixer['Speaker']?.raw == 'false')
    _silence
  else ...[
    for (final device in chain.devices.where(_isOn)) ..._stagesOf(device),
    ..._mixerOf(chain, 1),
  ],
];

/// A return whose speaker is off: it takes what it is sent and gives nothing.
const _silence = SingleEffect(
  AbletonEffect(
    device: abletonChainMixer,
    values: {'On': 1, 'Volume': 0, 'Panorama': 0},
  ),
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

/// The effects [device] plays: itself, or a rack's chains of them.
List<EffectStage> _stagesOf(AbletonPreset device) {
  if (device.device == abletonEffectRack) {
    final rack = device.rack;
    final selector = _selectorOf(rack);
    final paths = [
      for (final chain in _heard(rack!, selector))
        [
          for (final each in chain.devices.where(_isOn)) ..._stagesOf(each),
          ..._mixerOf(chain, _selectorGain(chain, selector)!),
        ],
    ];
    return switch (paths) {
      [] => throw const _NotPlayed(),
      [final only] => only,
      _ => [SideBySide(paths)],
    };
  }
  final effect = abletonEffects[device.device]?.effectOf(
    device.device,
    device.values,
  );
  if (effect == null) throw const _NotPlayed();
  return [SingleEffect(effect)];
}

/// Where the chain selector of [rack] stands; throws when nothing was read
/// of what it holds.
double? _selectorOf(RackContents? rack) {
  if (rack == null) throw const _NotPlayed();
  return double.tryParse(rack.values['ChainSelector']?.raw ?? '');
}

/// [chain]'s mixer, with the [gain] the chain selector gives it. One at its
/// start, or a chain of notes, which has none, adds nothing.
List<EffectStage> _mixerOf(RackChain chain, double gain) {
  if (!chain.mixer.containsKey('Volume')) return const [];
  final mixer = abletonEffects[abletonChainMixer]!.effectOf(
    abletonChainMixer,
    chain.mixer,
  );
  if (mixer == null) throw const _NotPlayed();
  final volume = mixer.values['Volume']! * gain;
  if (volume == 1 && mixer.values['Panorama'] == 0) return const [];
  return [
    SingleEffect(
      AbletonEffect(
        device: mixer.device,
        values: Map.unmodifiable({...mixer.values, 'Volume': volume}),
      ),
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

/// Where the return [chain] at [place] plays to; throws when that is itself,
/// which effects side by side would hide from [rackPartsOf].
EffectRoute _returnRouteOf(RackChain chain, int place) {
  final (:output, :sends) = (output: _outputOf(chain), sends: _sendsOf(chain));
  if (output == place || (sends.elementAtOrNull(place) ?? 0) != 0) {
    throw const _NotPlayed();
  }
  return (output: output, sends: sends);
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
