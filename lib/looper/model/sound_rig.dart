import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';

/// One live source as Sound lists it: a jack (the lower of a stereo pair) or
/// an instrument's slot, and whether the jack is one of a paired two.
typedef SoundSource = ({int input, bool paired});

/// The sources, tracks and outputs Sound lists.
class SoundRig extends Equatable {
  const new _({
    required this.inputs,
    required this.instruments,
    required this.sources,
    required this.pairs,
    required this.halved,
    required this.channels,
    required this.buses,
    required this.outputChannels,
  });

  /// What [state] has. With no interface open there are only the tracks.
  factory of(LooperState state) {
    final present = state.status.isConnected && state.status.devicePresent;
    final pairs = state.inputSetup.pairs;
    return SoundRig._(
      inputs: [
        if (present)
          for (var input = 0; input < state.status.inputChannels; input++)
            // The right of a stereo pair is its left's card.
            if (!(input.isOdd && pairs.containsKey(input - 1)))
              (input: input, paired: input.isEven && pairs.containsKey(input)),
      ],
      instruments: [
        if (present)
          for (final source in state.liveSources)
            if (source.kind == LiveSourceKind.instrument)
              (input: source.source, paired: false),
      ],
      sources: state.liveSources,
      pairs: {...pairs.keys},
      halved: {
        if (present)
          for (final left in pairs.keys)
            if (left + 1 >= state.status.inputChannels) left,
      },
      channels: [for (final track in state.tracks) track.channel],
      buses: present ? state.outputBusCount : 0,
      outputChannels: present ? state.status.outputChannels : 0,
    );
  }

  /// The interface's inputs.
  final List<SoundSource> inputs;

  /// The instruments, by their source numbers.
  final List<SoundSource> instruments;

  /// Every live source's name and kind, for `AppLocalizations.inputName`.
  final List<LiveSource> sources;

  /// The left jacks of the stereo pairs.
  final Set<int> pairs;

  /// The left jacks of the pairs whose right one the interface lacks.
  final Set<int> halved;

  /// What [route] records that this rig does not have, in order and with a
  /// stereo pair once: a jack past the interface's own, or a removed
  /// instrument. The track keeps it, and it works again when it is back.
  /// With no interface open nothing is missing from it.
  List<int> missingFrom(TrackRoute route) => [
    for (final input in {for (final each in route.inputs) _shown(each)})
      if (lacks(input)) input,
  ];

  /// Whether an interface is open and does not have [input], a stereo pair by
  /// its left.
  bool lacks(int input) => (buses > 0 || inputs.isNotEmpty) && !has(input);

  /// Whether [input] is one of its inputs or instruments, a stereo pair by
  /// its left and only with both of its jacks.
  bool has(int input) =>
      !halved.contains(input) &&
      [...inputs, ...instruments].any((source) => source.input == input);

  int _shown(int input) =>
      input.isOdd && pairs.contains(input - 1) ? input - 1 : input;

  /// The tracks.
  final List<int> channels;

  /// How many outputs the interface has.
  final int buses;

  /// How many output jacks it has.
  final int outputChannels;

  @override
  List<Object?> get props => [
    inputs,
    instruments,
    sources,
    pairs,
    halved,
    channels,
    buses,
    outputChannels,
  ];
}

/// How a track is routed: what it records and which outputs it reaches.
class TrackRoute extends Equatable {
  const new _({required this.inputs, required this.mask, required this.locked});

  /// [channel]'s route in [state].
  factory of(LooperState state, int channel) {
    final track = state.tracks.where((t) => t.channel == channel).firstOrNull;
    final lanes = track?.lanes ?? const <Lane>[];
    final count = state.laneCounts[channel] ?? 1;
    return TrackRoute._(
      inputs: {
        for (final lane in lanes)
          if (lane.inputChannel >= 0) lane.inputChannel,
      }.toList()..sort(),
      mask: [
        for (var lane = 0; lane < kMaxLanes; lane++)
          if (lane < count || state.laneOutputs.containsKey((channel, lane)))
            state.laneOutputs[(channel, lane)] ??
                (lane < lanes.length
                    ? lanes[lane].outputMask
                    : const Lane().outputMask),
      ].fold<int>(0, (mask, lane) => mask | lane),
      locked:
          state.recordingInputLocks.contains(channel) ||
          (track != null && (track.pending || track.isCapturing)),
    );
  }

  /// The sources it records.
  final List<int> inputs;

  /// The output jacks it reaches.
  final int mask;

  /// Whether its sources cannot change now: this track is armed, capturing
  /// or holds its inputs. Another track's recording does not lock it.
  final bool locked;

  /// Whether it records as many sources as a track can.
  bool get full => inputs.length >= kMaxLanes;

  /// Whether [input] can be switched on or off for this track now.
  bool canSwitch(int input) => !locked && (!full || inputs.contains(input));

  @override
  List<Object?> get props => [inputs, mask, locked];
}

/// The outputs a source sent by [mask] can choose: the device's [buses],
/// then any beyond them it already reaches, so a route saved on a wider rig
/// can still be switched off.
List<int> soundBuses(int mask, {required int buses}) => [
  for (var bus = 0; bus < buses; bus++) bus,
  if (buses > 0)
    for (var bus = buses; bus < kMaxOutputBuses; bus++)
      if (outputMaskDrivesBus(mask, bus)) bus,
];

/// [mask] with output [bus] switched: its jacks this device has set, or both
/// of its bits cleared, so a route saved on a wider rig can be switched off
/// here.
int toggledBusMask(int mask, int bus, {required int channels}) =>
    outputMaskDrivesBus(mask, bus)
    ? mask & ~outputBusBits(bus)
    : mask | outputBusMask(bus, channels: channels);

/// The input whose card [input] is under in [state]: the left of a stereo
/// pair for its right.
int soundInputShown(LooperState state, int input) =>
    input.isOdd && state.inputSetup.pairs.containsKey(input - 1)
    ? input - 1
    : input;
