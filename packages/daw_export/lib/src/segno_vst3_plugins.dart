import 'dart:typed_data';

/// One of Segno's VST3 plugins (`packages/segno_engine/vst3`): the plugin
/// Live loads for a built-in effect kind.
class SegnoPlugin {
  /// Creates a [SegnoPlugin].
  const new({
    required this.name,
    required this.processorId,
    required this.parameters,
  });

  /// The plugin's name in Live.
  final String name;

  /// The processor's class id as four big-endian 32-bit words, the plugin's
  /// identity.
  final List<int> processorId;

  /// The kind's settings as the plugin names them, in the engine's order:
  /// setting p is the plugin's parameter p (`params.h`).
  final List<SegnoParameter> parameters;

  /// The class id as Live's `Uid/Fields.0..3`: each word as a signed 32-bit
  /// integer.
  List<int> get liveUidFields => [
    for (final word in processorId) word.toSigned(32),
  ];
}

/// One of a Segno plugin's parameters as a host lists it.
class SegnoParameter {
  /// Creates a [SegnoParameter].
  const new(
    this.name, {
    this.steps = 0,
    this.defaultValue = 0,
    this.list = false,
  });

  /// Its name (the engine's key, as `controller.cpp` titles it).
  final String name;

  /// Its VST3 step count: the positions it snaps to less one, or 0 for a
  /// continuous one.
  final int steps;

  /// Its value, `0..1`, before anything sets it (`le_fx_defaults`): what
  /// the plugin runs a setting a state leaves out at.
  final double defaultValue;

  /// Whether it is a list of named choices (`kIsList`). Live keeps a list's
  /// value, and its envelope's, in steps; every other parameter's, a
  /// stepped one's included, as the plugin's normalized value
  /// (`test/corpus/plugin_automation.als`).
  final bool list;
}

/// The parameters after a kind's settings that every Segno plugin has, by
/// id (`params.h`): its channel handling, then its engine enable bit
/// ([kSegnoEnabledParameter]).
const Map<int, SegnoParameter> segnoChannelParameters = {
  1000: SegnoParameter('Input', steps: 3, list: true),
  1001: SegnoParameter('Output', steps: 1, list: true),
  1002: SegnoParameter('Balance / Pan', defaultValue: 0.5),
  1003: SegnoParameter('Output level', defaultValue: 0.25),
  1100: SegnoParameter('Enabled', steps: 1, defaultValue: 1, list: true),
};

/// The id of every Segno plugin's Enabled parameter: the engine's enable
/// bit for the entry, switched as the engine switches it (a delay or a
/// reverb drains its tail, the rest crossfade over the engine's ramp). The
/// parameter a take's switching is automation of (#1806 D4).
const int kSegnoEnabledParameter = 1100;

/// Segno's plugins by `le_fx_type` code: every built-in kind but none and a
/// hosted plugin. The ids are `segno_fx_kinds.h`'s, which the tests check.
const Map<int, SegnoPlugin> segnoPlugins = {
  1: SegnoPlugin(
    name: 'Segno Drive',
    processorId: [0x3B6057BF, 0xB0624797, 0xABA2EBB8, 0x599AAE91],
    parameters: [
      SegnoParameter('Drive', defaultValue: 0.5),
      SegnoParameter('Level', defaultValue: 0.8),
    ],
  ),
  2: SegnoPlugin(
    name: 'Segno Filter',
    processorId: [0x20A68767, 0x71C5463A, 0x92BC2E0C, 0x3A02E613],
    parameters: [
      SegnoParameter('Cutoff', defaultValue: 0.5),
      SegnoParameter('Resonance', defaultValue: 0.2),
    ],
  ),
  3: SegnoPlugin(
    name: 'Segno Delay',
    processorId: [0x6E698A08, 0x1C5445D5, 0xB5C0F9A1, 0xF2543803],
    parameters: [
      SegnoParameter('Time', defaultValue: 0.35),
      SegnoParameter('Feedback', defaultValue: 0.35),
      SegnoParameter('Mix', defaultValue: 0.35),
    ],
  ),
  4: SegnoPlugin(
    name: 'Segno Tremolo',
    processorId: [0xD8E602FC, 0x6B25466E, 0xAEB1BB29, 0x337E80CD],
    parameters: [
      SegnoParameter('Rate', defaultValue: 0.3),
      SegnoParameter('Depth', defaultValue: 0.7),
    ],
  ),
  5: SegnoPlugin(
    name: 'Segno Octaver',
    processorId: [0x7486BCEA, 0x59714B95, 0xBFE3C1F1, 0xF344FCFD],
    parameters: [
      SegnoParameter('Shift', steps: 48, defaultValue: 0.25),
      SegnoParameter('Tone', defaultValue: 0.5),
      SegnoParameter('Mix', defaultValue: 0.5),
      SegnoParameter('Mode', steps: 1),
      SegnoParameter('Formants', steps: 1),
    ],
  ),
  6: SegnoPlugin(
    name: 'Segno Echo',
    processorId: [0xDC732855, 0x0021497D, 0x8053CD50, 0x94B592D3],
    parameters: [
      SegnoParameter('Time', defaultValue: 0.45),
      SegnoParameter('Feedback', defaultValue: 0.5),
      SegnoParameter('Mix', defaultValue: 0.35),
    ],
  ),
  7: SegnoPlugin(
    name: 'Segno Reverb',
    processorId: [0x6E35F5DA, 0x6D4E406F, 0x8D41A81C, 0xBE7AB75F],
    parameters: [
      SegnoParameter('Size', defaultValue: 0.5),
      SegnoParameter('Damping', defaultValue: 0.5),
      SegnoParameter('Mix', defaultValue: 0.35),
    ],
  ),
  9: SegnoPlugin(
    name: 'Segno EQ',
    processorId: [0x5F221E04, 0x34E74839, 0xB988C082, 0xCF758CD5],
    parameters: [
      SegnoParameter('Low cut', defaultValue: 0.21),
      SegnoParameter('Low gain', defaultValue: 0.5),
      SegnoParameter('Low freq', defaultValue: 0.384476),
      SegnoParameter('Low q'),
      SegnoParameter('Lo mid gain', defaultValue: 0.5),
      SegnoParameter('Lo mid freq', defaultValue: 0.17575),
      SegnoParameter('Lo mid q', defaultValue: 0.174),
      SegnoParameter('Hi mid gain', defaultValue: 0.5),
      SegnoParameter('Hi mid freq', defaultValue: 0.66058),
      SegnoParameter('Hi mid q', defaultValue: 0.15557),
      SegnoParameter('High gain', defaultValue: 0.5),
      SegnoParameter('High freq', defaultValue: 0.5278),
      SegnoParameter('High q'),
      SegnoParameter('High cut', defaultValue: 1),
      SegnoParameter('Layout', steps: 2, defaultValue: 0.5),
      SegnoParameter('Dub mid freq', defaultValue: 0.5),
    ],
  ),
  10: SegnoPlugin(
    name: 'Segno Compressor',
    processorId: [0x093244E1, 0x13BE424A, 0xB523A1F7, 0x1115929D],
    parameters: [
      SegnoParameter('Threshold', defaultValue: 0.35),
      SegnoParameter('Ratio', defaultValue: 0.76),
      SegnoParameter('Attack', defaultValue: 0.5),
      SegnoParameter('Release', defaultValue: 0.5),
      SegnoParameter('Makeup', defaultValue: 0.06),
    ],
  ),
  11: SegnoPlugin(
    name: 'Segno Transient',
    processorId: [0xBC421B2B, 0x1B414AEB, 0xA078BCE4, 0x440B9006],
    parameters: [
      SegnoParameter('Attack', defaultValue: 0.5),
      SegnoParameter('Attack length', defaultValue: 0.5),
      SegnoParameter('Sustain', defaultValue: 0.5),
    ],
  ),
  12: SegnoPlugin(
    name: 'Segno HP / Gate',
    processorId: [0xBE5C001E, 0xAD0F40C4, 0x81A1AAB7, 0x848F11B5],
    parameters: [
      SegnoParameter('Highpass'),
      SegnoParameter('Gate threshold'),
      SegnoParameter('Gate release', defaultValue: 0.25),
      SegnoParameter('Gate detector'),
    ],
  ),
  13: SegnoPlugin(
    name: 'Segno Doubler',
    processorId: [0x18613919, 0xB57F4BE3, 0x8A06BE4B, 0xAB3581C6],
    parameters: [
      SegnoParameter('Mix', defaultValue: 1),
      SegnoParameter('Separation', defaultValue: 1),
    ],
  ),
  14: SegnoPlugin(
    name: 'Segno Chorus',
    processorId: [0x4CDD90BF, 0xAD6E42B9, 0x9BF7EBBD, 0xA91FF8B3],
    parameters: [
      SegnoParameter('Rate', defaultValue: 0.45),
      SegnoParameter('Depth', defaultValue: 0.21),
      SegnoParameter('Mix', defaultValue: 0.5),
    ],
  ),
  15: SegnoPlugin(
    name: 'Segno Wah',
    processorId: [0x27D1F229, 0x8C6944DF, 0xAEE761E0, 0x7DF17039],
    parameters: [SegnoParameter('Pedal', defaultValue: 0.619)],
  ),
  16: SegnoPlugin(
    name: 'Segno Overdrive',
    processorId: [0x05F5B34F, 0xA3094E55, 0x80299B01, 0x04C0A5CB],
    parameters: [
      SegnoParameter('Drive', defaultValue: 0.09),
      SegnoParameter('Tone', defaultValue: 0.5),
      SegnoParameter('Level'),
    ],
  ),
  17: SegnoPlugin(
    name: 'Segno Distortion',
    processorId: [0x71C7F461, 0x30A94EDF, 0xA49D96FC, 0x7E81AF28],
    parameters: [
      SegnoParameter('Drive', defaultValue: 0.2),
      SegnoParameter('Tone', defaultValue: 0.5),
    ],
  ),
  18: SegnoPlugin(
    name: 'Segno Vinyl',
    processorId: [0xF03164F2, 0x63044EAA, 0x89609B98, 0x0D51BA07],
    parameters: [
      SegnoParameter('Drive', defaultValue: 0.4),
      SegnoParameter('Frequency', defaultValue: 0.35),
      SegnoParameter('Noise', defaultValue: 0.3),
      SegnoParameter('Noise tone', defaultValue: 0.9),
    ],
  ),
  19: SegnoPlugin(
    name: 'Segno Degrade',
    processorId: [0x2C5FF786, 0x56F84B19, 0x81A68856, 0x3644BEE5],
    parameters: [
      SegnoParameter('Frequency', defaultValue: 1),
      SegnoParameter('Filter', defaultValue: 1),
      SegnoParameter('Mix', defaultValue: 1),
    ],
  ),
  20: SegnoPlugin(
    name: 'Segno LPF',
    processorId: [0x5ED01649, 0x5706426D, 0x8C5FFD74, 0x36121AF9],
    parameters: [
      SegnoParameter('Cutoff', defaultValue: 1),
      SegnoParameter('Resonance', defaultValue: 1),
      SegnoParameter('Lfo depth'),
      SegnoParameter('Lfo rate', steps: 15, defaultValue: 0.4),
      SegnoParameter('Lfo time mode', steps: 1),
      SegnoParameter('Lfo hz', defaultValue: 0.4683078),
    ],
  ),
  21: SegnoPlugin(
    name: 'Segno Spring reverb',
    processorId: [0x18E14C30, 0x251B4735, 0x8FABA270, 0xADB195C7],
    parameters: [
      SegnoParameter('Time', defaultValue: 0.30103),
      SegnoParameter('Mix', defaultValue: 0.5),
    ],
  ),
  22: SegnoPlugin(
    name: 'Segno Dub reverb',
    processorId: [0x7988FD87, 0x94D24BEA, 0xABBA557B, 0xD6F6DF4A],
    parameters: [
      SegnoParameter('Decay', defaultValue: 0.7),
      SegnoParameter('Volume', defaultValue: 0.2),
    ],
  ),
  23: SegnoPlugin(
    name: 'Segno Ambience',
    processorId: [0x77D9FCDC, 0x6CAC42FE, 0x950885BF, 0xB18D91B6],
    parameters: [
      SegnoParameter('Decay', defaultValue: 0.2),
      SegnoParameter('Volume', defaultValue: 0.4),
      SegnoParameter('Amb dub mix', defaultValue: 0.4),
    ],
  ),
  24: SegnoPlugin(
    name: 'Segno Whammy',
    processorId: [0x6F56732E, 0x46264E80, 0xA861C6DE, 0x71B23ACD],
    parameters: [
      SegnoParameter('Pedal'),
      SegnoParameter('Whammy range', steps: 1),
    ],
  ),
  25: SegnoPlugin(
    name: 'Segno Pumper',
    processorId: [0x2F1E61CC, 0x9892403F, 0x939A97CC, 0x33A9B20D],
    parameters: [
      SegnoParameter('Pumper rate', steps: 10, defaultValue: 0.3),
      SegnoParameter('Depth', defaultValue: 0.7),
      SegnoParameter('Pumper time mode', steps: 1),
      SegnoParameter('Pumper hz', defaultValue: 0.5766641),
    ],
  ),
  26: SegnoPlugin(
    name: 'Segno Slicer',
    processorId: [0x75C5A76B, 0x73B04920, 0xB23C72F3, 0x07E86AB9],
    parameters: [
      SegnoParameter('Slicer pattern', steps: 19),
      SegnoParameter('Slicer step', steps: 8, defaultValue: 0.5),
      SegnoParameter('Mix', defaultValue: 1),
      SegnoParameter('Slicer time mode', steps: 1),
      SegnoParameter('Slicer ms', defaultValue: 0.5496546),
    ],
  ),
  27: SegnoPlugin(
    name: 'Segno Mode delay',
    processorId: [0xC32C951E, 0x2B9846FA, 0xB77984C9, 0x8418854A],
    parameters: [
      SegnoParameter('Delay time', steps: 19, defaultValue: 0.421053),
      SegnoParameter('Feedback', defaultValue: 0.5),
      SegnoParameter('Mix', defaultValue: 0.2),
      SegnoParameter('Delay mode', steps: 13),
      SegnoParameter('Delay freq', defaultValue: 0.25),
      SegnoParameter('Damp', defaultValue: 0.35),
      SegnoParameter('Lr ratio'),
      SegnoParameter('Reso', defaultValue: 0.5),
      SegnoParameter('Res freq', defaultValue: 0.35),
      SegnoParameter('Delay time mode', steps: 1),
      SegnoParameter('Delay ms', defaultValue: 0.8580104),
    ],
  ),
  28: SegnoPlugin(
    name: 'Segno Dual octaver',
    processorId: [0x2D7AF1A0, 0x90624EC0, 0x84535B6C, 0x73DC0897],
    parameters: [
      SegnoParameter('Oct high mode', steps: 1),
      SegnoParameter('Octave 1 vol', defaultValue: 1),
      SegnoParameter('Mix', defaultValue: 1),
      SegnoParameter('Octave 2 vol'),
    ],
  ),
  29: SegnoPlugin(
    name: 'Segno Amp',
    processorId: [0x5A5E5968, 0xF68F438D, 0xB6CED6FC, 0x89754BC0],
    parameters: [
      SegnoParameter('Drive', defaultValue: 0.5),
      SegnoParameter('Bass', defaultValue: 0.5),
      SegnoParameter('Treble', defaultValue: 0.5),
      SegnoParameter('Modern', defaultValue: 0.5),
      SegnoParameter('Cabinet', steps: 11, defaultValue: 0.636364),
      SegnoParameter('Voicing', steps: 1),
    ],
  ),
  30: SegnoPlugin(
    name: 'Segno Modulation',
    processorId: [0x4DDE94C0, 0xAC4141EE, 0x95F044CC, 0xB6068D34],
    parameters: [
      SegnoParameter('Rate', defaultValue: 0.5),
      SegnoParameter('Depth', defaultValue: 0.5),
      SegnoParameter('Mix', defaultValue: 0.5),
      SegnoParameter('Mod mode', steps: 3),
    ],
  ),
  31: SegnoPlugin(
    name: 'Segno Room reverb',
    processorId: [0x2F3F3017, 0x29694686, 0x854E4D77, 0x1CA55889],
    parameters: [
      SegnoParameter('Length', defaultValue: 0.4),
      SegnoParameter('Mix', defaultValue: 0.15),
      SegnoParameter('Room', steps: 18),
      SegnoParameter('Bright', defaultValue: 0.8),
      SegnoParameter('Lo hi', defaultValue: 0.5),
      SegnoParameter('Tail er', defaultValue: 0.3),
      SegnoParameter('Density', defaultValue: 1),
    ],
  ),
  32: SegnoPlugin(
    name: 'Segno Smart Tune',
    processorId: [0x8F8D32E7, 0xD14E4512, 0x82769C58, 0xCAD79196],
    parameters: [
      SegnoParameter('Speed', defaultValue: 0.50171665),
      SegnoParameter('Scale root', steps: 11),
      SegnoParameter('Scale type', steps: 13),
      SegnoParameter('Reference', defaultValue: 0.5),
      SegnoParameter('Tracking', steps: 4, defaultValue: 0.25),
      SegnoParameter('Audio type', steps: 4, defaultValue: 0.5),
    ],
  ),
  33: SegnoPlugin(
    name: 'Segno Studio pitch shift',
    processorId: [0xF1FC3766, 0x18454970, 0x8A6F8782, 0x1361A340],
    parameters: [
      SegnoParameter('Shift', steps: 24, defaultValue: 0.5),
      SegnoParameter('Mix', defaultValue: 1),
    ],
  ),
  34: SegnoPlugin(
    name: 'Segno Vocal pitch shift',
    processorId: [0xEB06C546, 0x87B34924, 0xAB2F32A7, 0x2B093EC8],
    parameters: [
      SegnoParameter('Shift', steps: 24, defaultValue: 0.5),
      SegnoParameter('Mix', defaultValue: 1),
    ],
  ),
  35: SegnoPlugin(
    name: 'Segno Harmonizer',
    processorId: [0x4F3B2C31, 0x124344D4, 0xAA733913, 0xE4577D50],
    parameters: [
      SegnoParameter('Harm mode', steps: 1, defaultValue: 1),
      SegnoParameter('Harm key', steps: 11),
      SegnoParameter('Harm scale', steps: 8),
      SegnoParameter('Harm stereo', steps: 1, defaultValue: 1),
      SegnoParameter('Lead level', defaultValue: 0.7943282),
      SegnoParameter('Harm level', defaultValue: 0.7943282),
      SegnoParameter('Low gain', defaultValue: 0.5),
      SegnoParameter('Low freq', defaultValue: 0.5),
      SegnoParameter('Mid gain', defaultValue: 0.5),
      SegnoParameter('Mid freq', defaultValue: 0.5),
      SegnoParameter('High gain', defaultValue: 0.5),
      SegnoParameter('High freq', defaultValue: 0.5),
      SegnoParameter('Voice 1', steps: 1, defaultValue: 1),
      SegnoParameter('Voice 1 interval', steps: 13, defaultValue: 0.2307692),
      SegnoParameter(
        'Voice 1 chord interval',
        steps: 6,
        defaultValue: 0.1666667,
      ),
      SegnoParameter('Voice 1 level', defaultValue: 0.9090909),
      SegnoParameter('Voice 1 gender', defaultValue: 0.5),
      SegnoParameter('Voice 1 pan', defaultValue: 0.5),
      SegnoParameter('Voice 1 delay', steps: 22),
      SegnoParameter('Voice 2', steps: 1, defaultValue: 1),
      SegnoParameter('Voice 2 interval', steps: 13, defaultValue: 0.3846154),
      SegnoParameter(
        'Voice 2 chord interval',
        steps: 6,
        defaultValue: 0.3333333,
      ),
      SegnoParameter('Voice 2 level', defaultValue: 0.9090909),
      SegnoParameter('Voice 2 gender', defaultValue: 0.5),
      SegnoParameter('Voice 2 pan', defaultValue: 0.5),
      SegnoParameter('Voice 2 delay', steps: 22),
      SegnoParameter('Harm source', steps: 4),
      SegnoParameter('Voice 1 delay mode', steps: 1),
      SegnoParameter('Voice 1 delay ms'),
      SegnoParameter('Voice 2 delay mode', steps: 1),
      SegnoParameter('Voice 2 delay ms'),
    ],
  ),
  36: SegnoPlugin(
    name: 'Segno Volume',
    processorId: [0xBBB5BCC1, 0xAF514F3A, 0xB26E5C49, 0xD7B96BE4],
    parameters: [SegnoParameter('Volume', defaultValue: 0.5)],
  ),
};

/// A Segno plugin's saved state: the bytes its `getState` writes and
/// `setState` reads (`segno_fx_state.h`, version 2), which Live keeps as the
/// device's `ProcessorState`.
class SegnoPluginState {
  /// Creates a [SegnoPluginState].
  const new({
    required this.type,
    required this.params,
    this.slot = 0,
    this.hopSeed = 0,
    this.owner = 0,
    this.clockOffset = 0,
    this.beatOffset = 0,
    this.input = 0,
    this.output = 0,
    this.placement = 0,
    this.level = 1,
    this.enabled = true,
  });

  /// The `le_fx_type` the plugin runs.
  final int type;

  /// The kind's settings, each `0..1`, in the engine's order.
  final List<double> params;

  /// The entry's index in its chain on the console.
  final int slot;

  /// The chain owner's octaver hop quarter.
  final int hopSeed;

  /// The chain owner's number, which seeds its effects' random draws.
  final int owner;

  /// The engine frame Live's sample 0 stands for.
  final int clockOffset;

  /// The beat, in quarter notes, at Live's sample 0.
  final double beatOffset;

  /// `le_fx_chan_in`: 0 stereo, 1 left, 2 right, 3 mono sum.
  final int input;

  /// `le_fx_chan_out`: 0 stereo, 1 mono.
  final int output;

  /// Balance or pan, `-1..1`.
  final double placement;

  /// The entry's gain.
  final double level;

  /// The engine's enable bit for the entry.
  final bool enabled;

  /// The state's bytes.
  Uint8List encode() {
    final data = ByteData(60 + 4 * params.length);
    const magic = [0x53, 0x47, 0x46, 0x58]; // "SGFX"
    for (var i = 0; i < 4; i++) {
      data.setUint8(i, magic[i]);
    }
    data
      ..setUint32(4, 2, Endian.little)
      ..setInt32(8, type, Endian.little)
      ..setInt32(12, slot, Endian.little)
      ..setInt32(16, hopSeed, Endian.little)
      ..setUint32(20, clockOffset, Endian.little)
      ..setFloat64(24, beatOffset, Endian.little)
      ..setInt32(32, input, Endian.little)
      ..setInt32(36, output, Endian.little)
      ..setFloat32(40, placement, Endian.little)
      ..setFloat32(44, level, Endian.little)
      ..setInt32(48, enabled ? 1 : 0, Endian.little)
      ..setInt32(52, owner, Endian.little)
      ..setInt32(56, params.length, Endian.little);
    for (var i = 0; i < params.length; i++) {
      data.setFloat32(60 + 4 * i, params[i], Endian.little);
    }
    return data.buffer.asUint8List();
  }
}
