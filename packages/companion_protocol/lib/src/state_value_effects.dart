part of 'state_value.dart';

/// The pedals of one track or one input, in order.
final class BoardInfo extends StateValue {
  /// Creates a [BoardInfo].
  const new({required this.sound, required this.runs});

  /// Reads a [BoardInfo].
  factory fromJson(Map<String, Object?> json) => BoardInfo(
    sound: json.readObject('sound', BoardSound.fromJson),
    runs: json.readObjects('runs', BoardRun.fromJson),
  );

  /// The sound the pedals came from.
  final BoardSound sound;

  /// The cables. A track that recorded several inputs has one for each, and a
  /// last one that all of them share.
  final List<BoardRun> runs;

  @override
  Map<String, Object?> toJson() => {
    'sound': sound.toJson(),
    'runs': _jsonOf(runs),
  };

  @override
  List<Object?> get props => [sound, runs];
}

/// The ready-made or saved sound a board came from.
class BoardSound extends WireValue {
  /// Creates a [BoardSound].
  const new({required this.changed, this.id, this.name});

  /// Reads a [BoardSound].
  factory fromJson(Map<String, Object?> json) => BoardSound(
    id: json.readOrNull('id'),
    name: json.readOrNull('name'),
    changed: json.read('changed'),
  );

  /// Its id in the shelf, or null when it is not there.
  final String? id;

  /// Its name, or null when the pedals are the player's own.
  final String? name;

  /// Whether the pedals are not as the sound has them.
  final bool changed;

  @override
  Map<String, Object?> toJson() => {
    'id': ?id,
    'name': ?name,
    'changed': changed,
  };

  @override
  List<Object?> get props => [id, name, changed];
}

/// One cable and the pedals on it.
class BoardRun extends WireValue {
  /// Creates a [BoardRun].
  const new({required this.chains, required this.pedals, this.input});

  /// Reads a [BoardRun].
  factory fromJson(Map<String, Object?> json) => BoardRun(
    input: json.readOrNull('input'),
    chains: json.readList('chains'),
    pedals: json.readObjects('pedals', PedalInfo.fromJson),
  );

  /// The input it comes from, or null when all of them share it.
  final int? input;

  /// The chains it runs through, in order, each a `BoardPlace.text`.
  final List<String> chains;

  /// Its pedals, in order.
  final List<PedalInfo> pedals;

  @override
  Map<String, Object?> toJson() => {
    'input': ?input,
    'chains': chains,
    'pedals': _jsonOf(pedals),
  };

  @override
  List<Object?> get props => [input, chains, pedals];
}

/// One pedal. Where its knobs stand is in the [KnobsInfo] of the same spot.
class PedalInfo extends WireValue {
  /// Creates a [PedalInfo].
  const new({
    required this.slot,
    required this.chain,
    required this.look,
    required this.name,
    required this.plugin,
    required this.controls,
  });

  /// Reads a [PedalInfo].
  factory fromJson(Map<String, Object?> json) => PedalInfo(
    slot: json.read('slot'),
    chain: json.read('chain'),
    look: json.read('look'),
    name: json.read('name'),
    plugin: json.read('plugin'),
    controls: json.readObjects('controls', PedalControl.fromJson),
  );

  /// Its id in [chain]. Its place there changes, this does not.
  final String slot;

  /// The chain it is in, a `BoardPlace.text`.
  final String chain;

  /// The name of its drawing.
  final String look;

  /// Its name.
  final String name;

  /// Whether it is a hosted plugin, which has a switch and no knobs here.
  final bool plugin;

  /// Its controls, in order.
  final List<PedalControl> controls;

  @override
  Map<String, Object?> toJson() => {
    'slot': slot,
    'chain': chain,
    'look': look,
    'name': name,
    'plugin': plugin,
    'controls': _jsonOf(controls),
  };

  @override
  List<Object?> get props => [slot, chain, look, name, plugin, controls];
}

/// One control of a pedal.
class PedalControl extends WireValue {
  /// Creates a [PedalControl].
  const new({
    required this.index,
    required this.label,
    required this.rest,
    required this.face,
    this.choices,
  });

  /// Reads a [PedalControl].
  factory fromJson(Map<String, Object?> json) => PedalControl(
    index: json.read('i'),
    label: json.read('label'),
    rest: json.readDouble('rest'),
    face: json.read('face'),
    choices: json['choices'] == null ? null : json.readList('choices'),
  );

  /// Which control of its pedal it is.
  final int index;

  /// Its name.
  final String label;

  /// The setting it comes with, 0 to 1.
  final double rest;

  /// Whether it is drawn on the pedal.
  final bool face;

  /// The text of each position, or null when it turns freely.
  final List<String>? choices;

  @override
  Map<String, Object?> toJson() => {
    'i': index,
    'label': label,
    'rest': rest,
    'face': face,
    'choices': ?choices,
  };

  @override
  List<Object?> get props => [index, label, rest, face, choices];
}

/// How the pedals of one board are set.
final class KnobsInfo extends StateValue {
  /// Creates a [KnobsInfo].
  const new(this.pedals);

  /// Reads a [KnobsInfo].
  factory fromJson(Map<String, Object?> json) => KnobsInfo({
    for (final slot in json.keys)
      slot: json.readObject(slot, PedalSettings.fromJson),
  });

  /// The settings of each pedal, by its slot.
  final Map<String, PedalSettings> pedals;

  @override
  Map<String, Object?> toJson() => {
    for (final MapEntry(key: slot, :value) in pedals.entries)
      slot: value.toJson(),
  };

  @override
  List<Object?> get props => [pedals];
}

/// How one pedal is set.
class PedalSettings extends WireValue {
  /// Creates a [PedalSettings].
  const new({required this.on, required this.values, this.onBeat});

  /// Reads a [PedalSettings].
  factory fromJson(Map<String, Object?> json) => PedalSettings(
    on: json.read('on'),
    values: {
      for (final MapEntry(key: index, :value)
          in json.readNumbered<List<Object?>>('values').entries)
        index: KnobValue.fromJson(value),
    },
    onBeat: json.readOrNull('onBeat'),
  );

  /// Whether it is heard: its own switch, its rack's and its chain's.
  final bool on;

  /// Where each control stands, by `PedalControl.index`.
  final Map<int, KnobValue> values;

  /// Whether its times follow the beat, or null when it has none that can.
  final bool? onBeat;

  @override
  Map<String, Object?> toJson() => {
    'on': on,
    'values': numberedJson({
      for (final MapEntry(key: index, :value) in values.entries)
        index: value.toJson(),
    }),
    'onBeat': ?onBeat,
  };

  @override
  List<Object?> get props => [on, values, onBeat];
}

/// Where a control stands, and what that is called.
class KnobValue extends Equatable {
  /// Creates a [KnobValue].
  const new(this.setting, this.text);

  /// Reads a [KnobValue].
  factory fromJson(List<Object?> json) {
    final (setting, text) = readNumberAndText(json, 'values');
    return KnobValue(setting, text);
  }

  /// From 0 to 1.
  final double setting;

  /// The same as the console writes it, in the player's language.
  final String text;

  /// Its JSON, a pair: boards carry many of them, many times a second.
  List<Object?> toJson() => [setting, text];

  @override
  List<Object?> get props => [setting, text];
}

/// The pedals and the sounds a board can get.
final class ShelfInfo extends StateValue {
  /// Creates a [ShelfInfo].
  const new({
    required this.groups,
    required this.families,
    required this.saved,
  });

  /// Reads a [ShelfInfo].
  factory fromJson(Map<String, Object?> json) => ShelfInfo(
    groups: json.readObjects('groups', PedalGroup.fromJson),
    families: json.readObjects('families', SoundFamily.fromJson),
    saved: json.readObjects('saved', SoundInfo.fromJson),
  );

  /// The pedals, by what they do.
  final List<PedalGroup> groups;

  /// The ready-made sounds.
  final List<SoundFamily> families;

  /// The sounds the player saved on the console.
  final List<SoundInfo> saved;

  @override
  Map<String, Object?> toJson() => {
    'groups': _jsonOf(groups),
    'families': _jsonOf(families),
    'saved': _jsonOf(saved),
  };

  @override
  List<Object?> get props => [groups, families, saved];
}

/// The pedals of one kind.
class PedalGroup extends WireValue {
  /// Creates a [PedalGroup].
  const new({required this.name, required this.pedals});

  /// Reads a [PedalGroup].
  factory fromJson(Map<String, Object?> json) => PedalGroup(
    name: json.read('name'),
    pedals: json.readObjects('looks', PedalChoice.fromJson),
  );

  /// Its name.
  final String name;

  /// Its pedals.
  final List<PedalChoice> pedals;

  @override
  Map<String, Object?> toJson() => {'name': name, 'looks': _jsonOf(pedals)};

  @override
  List<Object?> get props => [name, pedals];
}

/// A pedal that can be added.
class PedalChoice extends WireValue {
  /// Creates a [PedalChoice].
  const new({required this.look, required this.name});

  /// Reads a [PedalChoice].
  factory fromJson(Map<String, Object?> json) =>
      PedalChoice(look: json.read('look'), name: json.read('name'));

  /// The name of its drawing, which is what `AddPedal` takes.
  final String look;

  /// Its name.
  final String name;

  @override
  Map<String, Object?> toJson() => {'look': look, 'name': name};

  @override
  List<Object?> get props => [look, name];
}

/// The ready-made sounds of one family.
class SoundFamily extends WireValue {
  /// Creates a [SoundFamily].
  const new({required this.name, required this.sounds});

  /// Reads a [SoundFamily].
  factory fromJson(Map<String, Object?> json) => SoundFamily(
    name: json.read('name'),
    sounds: json.readObjects('sounds', SoundInfo.fromJson),
  );

  /// Its name.
  final String name;

  /// Its sounds.
  final List<SoundInfo> sounds;

  @override
  Map<String, Object?> toJson() => {'name': name, 'sounds': _jsonOf(sounds)};

  @override
  List<Object?> get props => [name, sounds];
}

/// A ready-made or saved sound.
class SoundInfo extends WireValue {
  /// Creates a [SoundInfo].
  const new({required this.id, required this.name, required this.looks});

  /// Reads a [SoundInfo].
  factory fromJson(Map<String, Object?> json) => SoundInfo(
    id: json.read('id'),
    name: json.read('name'),
    looks: json.readObjects('looks', LookInfo.fromJson),
  );

  /// Its id, which is what `LoadSound` takes. Two sounds can share a name.
  final String id;

  /// Its name.
  final String name;

  /// Its pedals.
  final List<LookInfo> looks;

  @override
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'looks': _jsonOf(looks),
  };

  @override
  List<Object?> get props => [id, name, looks];
}
