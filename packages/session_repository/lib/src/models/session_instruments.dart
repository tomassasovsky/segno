import 'package:meta/meta.dart';
import 'package:segno_engine/segno_engine.dart'
    show kMaxInstruments, kSynthFamilyParams;

/// The instruments a session owns (#1197 D7, schema 20; device sounds from
/// schema 21, SEG-109; button notes from schema 22; layers from schema
/// 33, SEG-308): every definition
/// and every removed instrument's label (tombstone), as the instruments'
/// working copy holds them.
///
/// Plain values rather than the instrument domain's models: this package does
/// not know that domain (the rule the chain strings and the backing follow).
/// The app maps between the two. A sound is kept as written even when this
/// build cannot play it (a patch id it lacks, a device it does not have, or
/// values that device does not take): the recall leaves that slot silent and
/// keeps the definition (D6), so it is never a reason to refuse a bundle.
///
/// Always written, both keys present; the current schema refuses a manifest
/// without it.
@immutable
class SessionInstruments {
  /// Creates a [SessionInstruments]; the default is no instruments.
  const new({this.definitions = const [], this.tombstones = const []});

  /// Reads the current schema's block strictly: exactly `definitions` and
  /// `tombstones`, each entry well formed, no slot held twice, every slot an
  /// engine slot, and no instrument id twice. A slot recalls on its own, so
  /// nothing here depends on another slot or on this build's sounds.
  factory fromJson(Object? json) {
    final block = _object(json, const {'definitions', 'tombstones'});
    final definitions = List<SessionInstrument>.unmodifiable(
      _list(block['definitions']).map(SessionInstrument.fromJson),
    );
    final tombstones = List<SessionTombstone>.unmodifiable(
      _list(block['tombstones']).map(SessionTombstone.fromJson),
    );
    final slots = [
      ...definitions.map((i) => i.slot),
      ...tombstones.map((t) => t.slot),
    ];
    if (slots.any((s) => s < 0 || s >= kMaxInstruments) ||
        slots.toSet().length != slots.length ||
        definitions.map((i) => i.id).toSet().length != definitions.length) {
      throw const FormatException('conflicting session instrument slots');
    }
    return SessionInstruments(definitions: definitions, tombstones: tombstones);
  }

  /// The instrument definitions.
  final List<SessionInstrument> definitions;

  /// The removed instruments whose names still label recorded material.
  final List<SessionTombstone> tombstones;

  /// Serializes the block, both keys present.
  Map<String, dynamic> toJson() => {
    'definitions': [for (final i in definitions) i.toJson()],
    'tombstones': [for (final t in tombstones) t.toJson()],
  };

  @override
  bool operator ==(Object other) =>
      other is SessionInstruments &&
      _listEquals(definitions, other.definitions) &&
      _listEquals(tombstones, other.tombstones);

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(definitions), Object.hashAll(tombstones));
}

/// What a session instrument plays.
@immutable
sealed class SessionSound {
  const new();

  /// Serializes the sound's keys, which sit in its definition.
  Map<String, dynamic> toJson();
}

/// A Segno patch: its id and the family's three parameters, `0..100` each.
/// Stored as the definition's `soundId` and `params`.
final class SessionPatchSound extends SessionSound {
  /// Creates a [SessionPatchSound].
  const new({required this.soundId, required this.params});

  /// The patch id, kept even when this build lacks it.
  final String soundId;

  /// The sound family's three parameters.
  final List<double> params;

  @override
  Map<String, dynamic> toJson() => {'soundId': soundId, 'params': params};

  @override
  bool operator ==(Object other) =>
      other is SessionPatchSound &&
      other.soundId == soundId &&
      _listEquals(params, other.params);

  @override
  int get hashCode => Object.hash(soundId, Object.hashAll(params));
}

/// A Live device's sound (schema 21): the device, the preset it was read
/// from and every parameter's value by its name in the preset, the values
/// Segno plays (the preset file itself is not needed). Since schema 29, also
/// the wavetables and samples it plays, by their places in Live's Core
/// Library, and the effects of the rack it was read from; since schema 30,
/// also the chains that rack plays side by side and its returns. Stored as the
/// definition's `ableton` object with `device`, `preset` and `values`, and
/// `wavetables`, `zones`, `effects`, `chains` and `returns` where it has any.
final class SessionAbletonSound extends SessionSound {
  /// Creates a [SessionAbletonSound].
  const new({
    required this.device,
    required this.preset,
    required this.values,
    this.wavetables = const [],
    this.zones = const [],
    this.effects = const [],
    this.chains = const [],
    this.returns = const [],
  });

  factory _fromJson(Object? json) {
    final m = _object(
      json,
      const {'device', 'preset', 'values'},
      optional: const {'wavetables', 'zones', 'effects', 'chains', 'returns'},
    );
    return SessionAbletonSound(
      device: _string(m['device']),
      preset: _string(m['preset']),
      values: _values(m['values']),
      wavetables: List.unmodifiable(
        _list(m['wavetables'] ?? const <Object>[]).map(_string),
      ),
      zones: List.unmodifiable(
        _list(m['zones'] ?? const <Object>[]).map(SessionSampleZone._fromJson),
      ),
      effects: _soundEffects(m['effects']),
      chains: List.unmodifiable(
        _list(m['chains'] ?? const <Object>[]).map(SessionSoundChain._fromJson),
      ),
      returns: List.unmodifiable(
        _list(m['returns'] ?? const <Object>[])
            .map(SessionSoundReturn._fromJson),
      ),
    );
  }

  /// The device's element name in its presets (`Drift`), kept even when
  /// this build does not play it.
  final String device;

  /// The preset's name.
  final String preset;

  /// Every parameter's value, by name, as written.
  final Map<String, double> values;

  /// The wavetables its oscillators play, by place, in oscillator order.
  final List<String> wavetables;

  /// The samples it plays, and where on the keyboard.
  final List<SessionSampleZone> zones;

  /// The effects its rack plays after it, in series.
  final List<SessionSoundEffect> effects;

  /// What its rack plays side by side, or a drum rack's pads.
  final List<SessionSoundChain> chains;

  /// The returns its rack's chains send to.
  final List<SessionSoundReturn> returns;

  /// This sound with every list and map copied and unmodifiable.
  SessionAbletonSound detached() => SessionAbletonSound(
    device: device,
    preset: preset,
    values: Map.unmodifiable(values),
    wavetables: List.unmodifiable(wavetables),
    zones: List.unmodifiable([
      for (final zone in zones)
        SessionSampleZone(
          place: zone.place,
          values: Map.unmodifiable(zone.values),
        ),
    ]),
    effects: List.unmodifiable([for (final e in effects) e._detached()]),
    chains: List.unmodifiable([for (final c in chains) c._detached()]),
    returns: List.unmodifiable([for (final r in returns) r._detached()]),
  );

  Map<String, dynamic> _body() => {
    'device': device,
    'preset': preset,
    'values': values,
    if (wavetables.isNotEmpty) 'wavetables': wavetables,
    if (zones.isNotEmpty) 'zones': [for (final z in zones) z._toJson()],
    if (effects.isNotEmpty) 'effects': [for (final e in effects) e._toJson()],
    if (chains.isNotEmpty) 'chains': [for (final c in chains) c._toJson()],
    if (returns.isNotEmpty) 'returns': [for (final r in returns) r._toJson()],
  };

  @override
  Map<String, dynamic> toJson() => {'ableton': _body()};

  @override
  bool operator ==(Object other) =>
      other is SessionAbletonSound &&
      other.device == device &&
      other.preset == preset &&
      _mapEquals(values, other.values) &&
      _listEquals(wavetables, other.wavetables) &&
      _listEquals(zones, other.zones) &&
      _listEquals(effects, other.effects) &&
      _listEquals(chains, other.chains) &&
      _listEquals(returns, other.returns);

  @override
  int get hashCode => Object.hash(
    device,
    preset,
    _valuesHash(values),
    Object.hashAll(wavetables),
    Object.hashAll(zones),
    Object.hashAll(effects),
    Object.hashAll(chains),
    Object.hashAll(returns),
  );
}

/// A sample a device's sound plays, and where on the keyboard (schema 29).
@immutable
final class SessionSampleZone {
  /// Creates a [SessionSampleZone].
  const new({required this.place, required this.values});

  factory _fromJson(Object? json) {
    final m = _object(json, const {'place', 'values'});
    return SessionSampleZone(
      place: _string(m['place']),
      values: _values(m['values']),
    );
  }

  /// The sample's place in Live's Core Library.
  final String place;

  /// Each setting, by name, as written.
  final Map<String, double> values;

  Map<String, dynamic> _toJson() => {'place': place, 'values': values};

  @override
  bool operator ==(Object other) =>
      other is SessionSampleZone &&
      other.place == place &&
      _mapEquals(values, other.values);

  @override
  int get hashCode => Object.hash(place, _valuesHash(values));
}

/// An effect a rack plays after its instrument (schema 29).
@immutable
final class SessionSoundEffect {
  /// Creates a [SessionSoundEffect].
  const new({
    required this.device,
    required this.values,
    this.samples = const [],
  });

  factory _fromJson(Object? json) {
    final m = _object(
      json,
      const {'device', 'values'},
      optional: const {'samples'},
    );
    return SessionSoundEffect(
      device: _string(m['device']),
      values: _values(m['values']),
      samples: List.unmodifiable(
        _list(m['samples'] ?? const <Object>[]).map(_string),
      ),
    );
  }

  /// The effect's element name in a preset, kept even when this build does
  /// not play it.
  final String device;

  /// Every parameter's value, by name, as written.
  final Map<String, double> values;

  /// The samples of the impulse response it plays, by their places in Live's
  /// Core Library (schema 30).
  final List<String> samples;

  SessionSoundEffect _detached() => SessionSoundEffect(
    device: device,
    values: Map.unmodifiable(values),
    samples: List.unmodifiable(samples),
  );

  Map<String, dynamic> _toJson() => {
    'device': device,
    'values': values,
    if (samples.isNotEmpty) 'samples': samples,
  };

  @override
  bool operator ==(Object other) =>
      other is SessionSoundEffect &&
      other.device == device &&
      _mapEquals(values, other.values) &&
      _listEquals(samples, other.samples);

  @override
  int get hashCode =>
      Object.hash(device, _valuesHash(values), Object.hashAll(samples));
}

/// The keys or velocities a rack's chain plays, `0..127`: from [low] to
/// [high], at their own velocity from [fadeLow] to [fadeHigh].
@immutable
final class SessionChainRange {
  /// A range, whole unless it says otherwise.
  const new({
    this.low = 0,
    this.high = 127,
    this.fadeLow = 0,
    this.fadeHigh = 127,
  });

  factory _fromJson(Object? json) {
    if (_ints(json) case [final low, final high, final from, final to]) {
      return SessionChainRange(
        low: low,
        high: high,
        fadeLow: from,
        fadeHigh: to,
      );
    }
    throw const FormatException('invalid session chain range');
  }

  /// The lowest it plays.
  final int low;

  /// The highest it plays.
  final int high;

  /// The lowest it plays at full velocity.
  final int fadeLow;

  /// The highest it plays at full velocity.
  final int fadeHigh;

  List<int> _toJson() => [low, high, fadeLow, fadeHigh];

  @override
  bool operator ==(Object other) =>
      other is SessionChainRange && _listEquals(_toJson(), other._toJson());

  @override
  int get hashCode => Object.hash(low, high, fadeLow, fadeHigh);
}

/// Where the expression of a chain's instrument rests while it is not played,
/// `0..1`; null where that of the rack it is in does (schema 32).
@immutable
final class SessionChainRests {
  /// Rests; none unless it says otherwise.
  const new({this.modulation, this.pressure, this.slide});

  factory _fromJson(Object? json) {
    final m = _object(
      json,
      const {},
      optional: const {'modulation', 'pressure', 'slide'},
    );
    double? rest(String key) => switch (m[key]) {
      null when !m.containsKey(key) => null,
      final num value when value >= 0 && value <= 1 => value.toDouble(),
      _ => throw const FormatException('invalid session chain rest'),
    };
    return SessionChainRests(
      modulation: rest('modulation'),
      pressure: rest('pressure'),
      slide: rest('slide'),
    );
  }

  /// The modulation wheel.
  final double? modulation;

  /// The pressure.
  final double? pressure;

  /// The slide.
  final double? slide;

  Map<String, dynamic> _toJson() => {
    'modulation': ?modulation,
    'pressure': ?pressure,
    'slide': ?slide,
  };

  @override
  bool operator ==(Object other) =>
      other is SessionChainRests &&
      other.modulation == modulation &&
      other.pressure == pressure &&
      other.slide == slide;

  @override
  int get hashCode => Object.hash(modulation, pressure, slide);
}

/// What makes a chain a drum rack's pad: the key it answers.
@immutable
final class SessionChainPad {
  /// Creates a [SessionChainPad].
  const new({required this.note, required this.plays, required this.choke});

  factory _fromJson(Object? json) {
    if (_ints(json) case [final note, final plays, final choke]) {
      return SessionChainPad(note: note, plays: plays, choke: choke);
    }
    throw const FormatException('invalid session pad');
  }

  /// The key it answers.
  final int note;

  /// The note it plays its instrument at.
  final int plays;

  /// Its choke group, or 0 for none.
  final int choke;

  List<int> _toJson() => [note, plays, choke];

  @override
  bool operator ==(Object other) =>
      other is SessionChainPad && _listEquals(_toJson(), other._toJson());

  @override
  int get hashCode => Object.hash(note, plays, choke);
}

/// One of the sounds a rack plays side by side (schema 30).
@immutable
final class SessionSoundChain {
  /// Creates a [SessionSoundChain].
  const new({
    required this.sound,
    this.noteEffects = const [],
    this.rests = const SessionChainRests(),
    this.pad,
    this.keys = const SessionChainRange(),
    this.velocities = const SessionChainRange(),
    this.output,
    this.sends = const [],
  });

  factory _fromJson(Object? json) {
    final m = _object(
      json,
      const {'sound'},
      optional: const {
        'noteEffects',
        'rests',
        'pad',
        'keys',
        'velocities',
        'output',
        'sends',
      },
    );
    SessionChainRange range(String key) => m.containsKey(key)
        ? SessionChainRange._fromJson(m[key])
        : const SessionChainRange();
    return SessionSoundChain(
      sound: SessionAbletonSound._fromJson(m['sound']),
      noteEffects: _soundEffects(m['noteEffects']),
      rests: m.containsKey('rests')
          ? SessionChainRests._fromJson(m['rests'])
          : const SessionChainRests(),
      pad: m.containsKey('pad') ? SessionChainPad._fromJson(m['pad']) : null,
      keys: range('keys'),
      velocities: range('velocities'),
      output: m.containsKey('output') ? _int(m['output']) : null,
      sends: _gains(m['sends']),
    );
  }

  /// What it plays, its volume and pan the last of its effects.
  final SessionAbletonSound sound;

  /// What its notes pass before they reach [sound], in series (schema 32).
  final List<SessionSoundEffect> noteEffects;

  /// Where [sound]'s expression rests (schema 32).
  final SessionChainRests rests;

  /// The key it answers in a drum rack, or null for a chain that plays
  /// [keys] and [velocities].
  final SessionChainPad? pad;

  /// The keys it plays.
  final SessionChainRange keys;

  /// The velocities it plays.
  final SessionChainRange velocities;

  /// The return it plays into, or null for the rack's own sound.
  final int? output;

  /// The gain it sends each of its rack's returns, in their order.
  final List<double> sends;

  SessionSoundChain _detached() => SessionSoundChain(
    sound: sound.detached(),
    noteEffects: List.unmodifiable([
      for (final e in noteEffects) e._detached(),
    ]),
    rests: rests,
    pad: pad,
    keys: keys,
    velocities: velocities,
    output: output,
    sends: List.unmodifiable(sends),
  );

  Map<String, dynamic> _toJson() => {
    'sound': sound._body(),
    if (noteEffects.isNotEmpty)
      'noteEffects': [for (final e in noteEffects) e._toJson()],
    if (rests != const SessionChainRests()) 'rests': rests._toJson(),
    if (pad case final pad?) 'pad': pad._toJson(),
    if (keys != const SessionChainRange()) 'keys': keys._toJson(),
    if (velocities != const SessionChainRange())
      'velocities': velocities._toJson(),
    'output': ?output,
    if (sends.isNotEmpty) 'sends': sends,
  };

  @override
  bool operator ==(Object other) =>
      other is SessionSoundChain &&
      other.sound == sound &&
      _listEquals(noteEffects, other.noteEffects) &&
      other.rests == rests &&
      other.pad == pad &&
      other.keys == keys &&
      other.velocities == velocities &&
      other.output == output &&
      _listEquals(sends, other.sends);

  @override
  int get hashCode => Object.hash(
    sound,
    Object.hashAll(noteEffects),
    rests,
    pad,
    keys,
    velocities,
    output,
    Object.hashAll(sends),
  );
}

/// A return of a rack: effects that play what its chains send it
/// (schema 30).
@immutable
final class SessionSoundReturn {
  /// Creates a [SessionSoundReturn].
  const new({this.effects = const [], this.output, this.sends = const []});

  factory _fromJson(Object? json) {
    final m = _object(
      json,
      const {},
      optional: const {'effects', 'output', 'sends'},
    );
    return SessionSoundReturn(
      effects: _soundEffects(m['effects']),
      output: m.containsKey('output') ? _int(m['output']) : null,
      sends: _gains(m['sends']),
    );
  }

  /// Its effects in series, its volume and pan last.
  final List<SessionSoundEffect> effects;

  /// The return it plays into, or null for the rack's own sound.
  final int? output;

  /// The gain it sends each return, in their order.
  final List<double> sends;

  SessionSoundReturn _detached() => SessionSoundReturn(
    effects: List.unmodifiable([for (final e in effects) e._detached()]),
    output: output,
    sends: List.unmodifiable(sends),
  );

  Map<String, dynamic> _toJson() => {
    if (effects.isNotEmpty) 'effects': [for (final e in effects) e._toJson()],
    'output': ?output,
    if (sends.isNotEmpty) 'sends': sends,
  };

  @override
  bool operator ==(Object other) =>
      other is SessionSoundReturn &&
      other.output == output &&
      _listEquals(effects, other.effects) &&
      _listEquals(sends, other.sends);

  @override
  int get hashCode =>
      Object.hash(output, Object.hashAll(effects), Object.hashAll(sends));
}

/// One instrument definition: its identity, engine slot, name, sound, its
/// MIDI input, its computer keys and the notes its buttons play.
@immutable
class SessionInstrument {
  /// Creates a [SessionInstrument].
  const new({
    required this.id,
    required this.slot,
    required this.name,
    required this.sound,
    required this.midi,
    required this.keys,
    required this.buttonNotes,
  });

  /// Reads exactly `id`, `slot`, `name`, `midi`, `keys`, `buttonNotes` and
  /// the sound: a patch's `soundId` and `params` (three in `0..100`), or a
  /// device's
  /// `ableton`.
  factory fromJson(Object? json) {
    const common = {'id', 'slot', 'name', 'midi', 'keys', 'buttonNotes'};
    final device = json is Map<String, dynamic> && json.containsKey('ableton');
    final m = _object(
      json,
      device ? {...common, 'ableton'} : {...common, 'soundId', 'params'},
    );
    final SessionSound sound;
    if (device) {
      sound = SessionAbletonSound._fromJson(m['ableton']);
    } else {
      final params = List<double>.unmodifiable(
        _list(m['params']).map((v) {
          if (v is! num || !v.isFinite || v < 0 || v > 100) {
            throw const FormatException('invalid session instrument parameter');
          }
          return v.toDouble();
        }),
      );
      if (params.length != kSynthFamilyParams) {
        throw const FormatException('invalid session instrument parameters');
      }
      sound = SessionPatchSound(soundId: _string(m['soundId']), params: params);
    }
    return SessionInstrument(
      id: _string(m['id']),
      slot: _int(m['slot']),
      name: _string(m['name']),
      sound: sound,
      midi: SessionMidiInput.fromJson(m['midi']),
      keys: SessionComputerKeys.fromJson(m['keys']),
      buttonNotes: _ints(m['buttonNotes']),
    );
  }

  /// The identity bindings name; never reused.
  final String id;

  /// The engine slot, `0..7`.
  final int slot;

  /// The player's name for it.
  final String name;

  /// What it plays.
  final SessionSound sound;

  /// The MIDI input.
  final SessionMidiInput midi;

  /// The computer keys.
  final SessionComputerKeys keys;

  /// The notes pedals and MIDI buttons are offered for it.
  final List<int> buttonNotes;

  /// Serializes the definition.
  Map<String, dynamic> toJson() => {
    'id': id,
    'slot': slot,
    'name': name,
    ...sound.toJson(),
    'midi': midi.toJson(),
    'keys': keys.toJson(),
    'buttonNotes': buttonNotes,
  };

  @override
  bool operator ==(Object other) =>
      other is SessionInstrument &&
      other.id == id &&
      other.slot == slot &&
      other.name == name &&
      other.sound == sound &&
      other.midi == midi &&
      other.keys == keys &&
      _listEquals(buttonNotes, other.buttonNotes);

  @override
  int get hashCode => Object.hash(
    id,
    slot,
    name,
    sound,
    midi,
    keys,
    Object.hashAll(buttonNotes),
  );
}

/// How an instrument plays its MIDI device. A device that is not plugged in
/// stays named: the instrument shows it disconnected until it returns.
///
/// Note numbers and channels are kept as written; the instruments' route
/// compiler reports a field the engine cannot take for that instrument alone.
@immutable
class SessionMidiInput {
  /// Creates a [SessionMidiInput].
  const new({
    required this.enabled,
    required this.layer,
    required this.low,
    required this.high,
    this.deviceId,
    this.channel,
    this.remaps = const [],
  });

  /// Reads `enabled`, `layer`, `low`, `high`, `remaps` and, when set,
  /// `deviceId` and `channel`.
  factory fromJson(Object? json) {
    final m = _object(
      json,
      const {'enabled', 'layer', 'low', 'high', 'remaps'},
      optional: const {'deviceId', 'channel'},
    );
    return SessionMidiInput(
      enabled: _bool(m['enabled']),
      layer: _bool(m['layer']),
      deviceId: m.containsKey('deviceId') ? _string(m['deviceId']) : null,
      channel: m.containsKey('channel') ? _int(m['channel']) : null,
      low: _int(m['low']),
      high: _int(m['high']),
      remaps: List.unmodifiable(
        _list(m['remaps']).map(SessionNoteRemap.fromJson),
      ),
    );
  }

  /// Whether the device plays the instrument.
  final bool enabled;

  /// Whether the device always plays it, whichever instrument the keyboard
  /// plays (schema 33).
  final bool layer;

  /// The device's inventory id, or null for none chosen.
  final String? deviceId;

  /// The MIDI channel `1..16`, or null for All.
  final int? channel;

  /// The lowest note played.
  final int low;

  /// The highest note played.
  final int high;

  /// Pad remaps.
  final List<SessionNoteRemap> remaps;

  /// Serializes the input; [deviceId] and [channel] only when set.
  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'layer': layer,
    if (deviceId != null) 'deviceId': deviceId,
    if (channel != null) 'channel': channel,
    'low': low,
    'high': high,
    'remaps': [for (final r in remaps) r.toJson()],
  };

  @override
  bool operator ==(Object other) =>
      other is SessionMidiInput &&
      other.enabled == enabled &&
      other.layer == layer &&
      other.deviceId == deviceId &&
      other.channel == channel &&
      other.low == low &&
      other.high == high &&
      _listEquals(remaps, other.remaps);

  @override
  int get hashCode => Object.hash(
    enabled,
    layer,
    deviceId,
    channel,
    low,
    high,
    Object.hashAll(remaps),
  );
}

/// A pad remap: one incoming note or controller plays [notes] as a chord.
@immutable
class SessionNoteRemap {
  /// Creates a [SessionNoteRemap].
  const new({
    required this.trigger,
    required this.number,
    required this.notes,
    this.channel,
  });

  /// Reads `trigger` (`note` or `controller`), `number`, `notes` and, when
  /// set, `channel`.
  factory fromJson(Object? json) {
    final m = _object(
      json,
      const {'trigger', 'number', 'notes'},
      optional: const {'channel'},
    );
    final trigger = _string(m['trigger']);
    if (!triggers.contains(trigger)) {
      throw const FormatException('invalid session remap trigger');
    }
    return SessionNoteRemap(
      trigger: trigger,
      number: _int(m['number']),
      channel: m.containsKey('channel') ? _int(m['channel']) : null,
      notes: _ints(m['notes']),
    );
  }

  /// The trigger names a remap may carry.
  static const Set<String> triggers = {'note', 'controller'};

  /// What the remap matches, by name: `note` or `controller`.
  final String trigger;

  /// The note or controller number.
  final int number;

  /// The MIDI channel `1..16`, or null for any.
  final int? channel;

  /// The notes played.
  final List<int> notes;

  /// Serializes the remap; [channel] only when set.
  Map<String, dynamic> toJson() => {
    'trigger': trigger,
    'number': number,
    if (channel != null) 'channel': channel,
    'notes': notes,
  };

  @override
  bool operator ==(Object other) =>
      other is SessionNoteRemap &&
      other.trigger == trigger &&
      other.number == number &&
      other.channel == channel &&
      _listEquals(notes, other.notes);

  @override
  int get hashCode =>
      Object.hash(trigger, number, channel, Object.hashAll(notes));
}

/// Computer-key playing: whether it is on and the rows.
@immutable
class SessionComputerKeys {
  /// Creates a [SessionComputerKeys].
  const new({required this.enabled, required this.mappings});

  /// Reads exactly `enabled` and `mappings`.
  factory fromJson(Object? json) {
    final m = _object(json, const {'enabled', 'mappings'});
    return SessionComputerKeys(
      enabled: _bool(m['enabled']),
      mappings: List.unmodifiable(
        _list(m['mappings']).map(SessionKeyMapping.fromJson),
      ),
    );
  }

  /// Whether the keys play the instrument.
  final bool enabled;

  /// The rows.
  final List<SessionKeyMapping> mappings;

  /// Serializes the keys.
  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'mappings': [for (final m in mappings) m.toJson()],
  };

  @override
  bool operator ==(Object other) =>
      other is SessionComputerKeys &&
      other.enabled == enabled &&
      _listEquals(mappings, other.mappings);

  @override
  int get hashCode => Object.hash(enabled, Object.hashAll(mappings));
}

/// One computer-key row: a key and the notes it plays.
@immutable
class SessionKeyMapping {
  /// Creates a [SessionKeyMapping].
  const new({required this.key, required this.notes});

  /// Reads exactly `key` and `notes`.
  factory fromJson(Object? json) {
    final m = _object(json, const {'key', 'notes'});
    return SessionKeyMapping(key: _string(m['key']), notes: _ints(m['notes']));
  }

  /// The key's label as the keyboard reports it.
  final String key;

  /// The notes the key plays.
  final List<int> notes;

  /// Serializes the row.
  Map<String, dynamic> toJson() => {'key': key, 'notes': notes};

  @override
  bool operator ==(Object other) =>
      other is SessionKeyMapping &&
      other.key == key &&
      _listEquals(notes, other.notes);

  @override
  int get hashCode => Object.hash(key, Object.hashAll(notes));
}

/// A removed instrument whose slot still names recorded material: its name
/// labels the source, and no later instrument takes the slot while it stands.
@immutable
class SessionTombstone {
  /// Creates a [SessionTombstone].
  const new({required this.slot, required this.name});

  /// Reads exactly `slot` and `name`.
  factory fromJson(Object? json) {
    final m = _object(json, const {'slot', 'name'});
    return SessionTombstone(slot: _int(m['slot']), name: _string(m['name']));
  }

  /// The slot it holds.
  final int slot;

  /// The removed instrument's name.
  final String name;

  /// Serializes the label.
  Map<String, dynamic> toJson() => {'slot': slot, 'name': name};

  @override
  bool operator ==(Object other) =>
      other is SessionTombstone && other.slot == slot && other.name == name;

  @override
  int get hashCode => Object.hash(slot, name);
}

/// [json] as an object holding every key of [required], any of [optional],
/// and nothing else.
Map<String, dynamic> _object(
  Object? json,
  Set<String> required, {
  Set<String> optional = const {},
}) {
  if (json is! Map<String, dynamic> ||
      !required.every(json.containsKey) ||
      !json.keys.every((k) => required.contains(k) || optional.contains(k))) {
    throw const FormatException('invalid session instruments');
  }
  return json;
}

List<dynamic> _list(Object? raw) =>
    raw is List ? raw : throw const FormatException('expected a list');

String _string(Object? raw) =>
    raw is String ? raw : throw const FormatException('expected a string');

int _int(Object? raw) =>
    raw is int ? raw : throw const FormatException('expected an integer');

bool _bool(Object? raw) =>
    raw is bool ? raw : throw const FormatException('expected a boolean');

Map<String, double> _values(Object? raw) => raw is Map<String, dynamic>
    ? Map.unmodifiable({
        for (final MapEntry(:key, :value) in raw.entries)
          key: value is num && value.isFinite
              ? value.toDouble()
              : throw const FormatException('invalid session device value'),
      })
    : throw const FormatException('invalid session device values');

int _valuesHash(Map<String, double> values) => Object.hashAllUnordered(
  values.entries.map((e) => Object.hash(e.key, e.value)),
);

/// The effects [raw] lists, none when it is left out.
List<SessionSoundEffect> _soundEffects(Object? raw) => List.unmodifiable(
  _list(raw ?? const <Object>[]).map(SessionSoundEffect._fromJson),
);

/// The gains [raw] lists, none when it is left out.
List<double> _gains(Object? raw) => List.unmodifiable(
  _list(raw ?? const <Object>[]).map(
    (gain) => gain is num && gain.isFinite
        ? gain.toDouble()
        : throw const FormatException('invalid session rack send'),
  ),
);

List<int> _ints(Object? raw) => List<int>.unmodifiable(_list(raw).map(_int));

bool _listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _mapEquals<K, V>(Map<K, V> a, Map<K, V> b) =>
    a.length == b.length &&
    a.entries.every((e) => b.containsKey(e.key) && b[e.key] == e.value);
