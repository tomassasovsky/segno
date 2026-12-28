import 'package:equatable/equatable.dart';
import 'package:looper_repository/src/models/input_setup.dart';
import 'package:looper_repository/src/models/looper_values.dart';
import 'package:looper_repository/src/models/output_setup.dart';
import 'package:looper_repository/src/models/session_rig.dart';

/// Detached live controls. Recorded source images are deliberately separate.
class MixSettingsSnapshot extends Equatable {
  /// Copies the maps so an awaited transaction cannot observe caller edits.
  new({
    Map<int, double> trackLevels = const {},
    Map<int, double> trackPans = const {},
    Map<(int, int), double> laneLevels = const {},
    Map<int, double> monitorLevels = const {},
    InputSetup inputSetup = const InputSetup.empty(),
    OutputSetup outputSetup = const OutputSetup(),
    Map<int, bool> trackSolos = const {},
    Map<(int, int), int> laneInputs = const {},
    Map<(int, int), int> laneOutputs = const {},
    Map<int, int> laneCounts = const {},
  }) : trackLevels = Map.unmodifiable(trackLevels),
       trackPans = Map.unmodifiable(trackPans),
       laneLevels = Map.unmodifiable(laneLevels),
       monitorLevels = Map.unmodifiable(monitorLevels),
       inputSetup = inputSetup.copyWith(),
       outputSetup = outputSetup.detached(),
       trackSolos = Map.unmodifiable(trackSolos),
       laneInputs = Map.unmodifiable(laneInputs),
       laneOutputs = Map.unmodifiable(laneOutputs),
       laneCounts = Map.unmodifiable(laneCounts);

  /// The live controls a session will restore, excluding recorded images and
  /// temporary Solo. Used before session replacement touches the active rig.
  /// Throws if an explicit active count excludes a saved lane.
  ///
  /// The trims and pairs are [consoleInputs]'s (SEG-204); only the pans are
  /// the session's. The session may have been saved with other pairs, so its
  /// empty tracks ([withWholePairs]) and its monitors
  /// ([SessionRig.monitorsFor]) are fitted to these.
  factory fromRig(SessionRig rig, {required InputSetup consoleInputs}) {
    for (final track in rig.tracks) {
      final count = rig.laneCounts[track.channel];
      if (count != null && track.lanes.any((lane) => lane.lane >= count)) {
        throw StateError('session lane count excludes a recorded lane');
      }
    }
    return MixSettingsSnapshot(
      trackLevels: rig.trackLevels,
      trackPans: rig.trackPans,
      inputSetup: consoleInputs.copyWith(pan: rig.inputPans),
      outputSetup: rig.outputSetup,
      laneInputs: {
        for (final track in rig.tracks)
          for (final lane in track.lanes)
            (track.channel, lane.lane): lane.inputChannel,
        ...rig.laneInputs,
      },
      laneOutputs: {
        for (final track in rig.tracks)
          for (final lane in track.lanes)
            (track.channel, lane.lane): lane.outputMask,
        ...rig.laneOutputs,
      },
      laneCounts: {
        for (final track in rig.tracks)
          if (track.lanes.isNotEmpty)
            track.channel: track.lanes
                .map((l) => l.lane + 1)
                .reduce((a, b) => a > b ? a : b),
        ...rig.laneCounts,
      },
      laneLevels: {
        for (final track in rig.tracks)
          for (final lane in track.lanes)
            (track.channel, lane.lane): lane.volume,
      },
      monitorLevels: {
        for (final monitor in rig.monitorsFor(consoleInputs))
          monitor.input: monitor.volume,
      },
    ).withWholePairs([
      for (var channel = 0; channel < 8; channel++)
        if (!rig.tracks.any((t) => t.channel == channel && t.lanes.isNotEmpty))
          channel,
    ]);
  }

  /// This mix with [channel] recording [input] too, in its first free lane or
  /// a new one. A new lane for one side of a pair plays to the outputs of the
  /// lane that records the other side. Null when every lane is taken.
  MixSettingsSnapshot? withRecordingInput(int channel, int input) {
    final count = laneCounts[channel] ?? 1;
    int inputOf(int lane) => laneInputs[(channel, lane)] ?? lane;
    var free = count;
    for (var lane = count - 1; lane >= 0; lane--) {
      if (inputOf(lane) == input) return this;
      if (inputOf(lane) < 0) free = lane;
    }
    if (free >= kMaxLanes) return null;
    final left = inputSetup.pairOf(input);
    final outputs = free < count || left == null
        ? null
        : [
            for (var lane = 0; lane < count; lane++)
              if (inputOf(lane) == (input == left ? left + 1 : left))
                laneOutputs[(channel, lane)],
          ].firstOrNull;
    return copyWith(
      laneInputs: {...laneInputs, (channel, free): input},
      laneOutputs: outputs == null
          ? null
          : {...laneOutputs, (channel, free): outputs},
      laneLevels: free < count ? null : {(channel, free): 1, ...laneLevels},
      laneCounts: free < count ? null : {...laneCounts, channel: free + 1},
    );
  }

  /// The input of the pair [left] that [channel] records without the other
  /// one. Null when it records both or neither.
  int? loneSideOf(int channel, int left) {
    final inputs = {
      for (var lane = 0; lane < (laneCounts[channel] ?? 1); lane++)
        laneInputs[(channel, lane)] ?? lane,
    };
    return switch ((inputs.contains(left), inputs.contains(left + 1))) {
      (true, false) => left,
      (false, true) => left + 1,
      _ => null,
    };
  }

  /// This mix with each of [channels] that records one side of a pair
  /// recording both, as linking the pair does. A track with no lane left for
  /// the other side stops recording the one it has.
  ///
  /// For empty tracks only. A take keeps the inputs it was recorded from: an
  /// overdub on two sides would leave the first layer in the middle and put
  /// the new ones left and right.
  MixSettingsSnapshot withWholePairs(Iterable<int> channels) {
    var next = this;
    for (final left in inputSetup.pairs.keys) {
      for (final channel in channels) {
        final side = next.loneSideOf(channel, left);
        if (side == null) continue;
        next =
            next.withRecordingInput(channel, side == left ? left + 1 : left) ??
            next.copyWith(
              laneInputs: {
                ...next.laneInputs,
                for (var lane = 0; lane < next.laneCounts[channel]!; lane++)
                  if ((next.laneInputs[(channel, lane)] ?? lane) == side)
                    (channel, lane): -1,
              },
            );
      }
    }
    return next;
  }

  /// This mix with the right input of each pair in [lefts] at the live level of
  /// the left one, as `monitorsInPairs` has it.
  MixSettingsSnapshot withPairLevels(Iterable<int> lefts) => copyWith(
    monitorLevels: {
      ...monitorLevels,
      for (final left in lefts)
        if (monitorLevels.containsKey(left) ||
            monitorLevels.containsKey(left + 1))
          left + 1: monitorLevels[left] ?? 1,
    },
  );

  /// Independent whole-track gains, including tracks without audio.
  final Map<int, double> trackLevels;

  /// Track offsets, including tracks without audio.
  final Map<int, double> trackPans;

  /// Independent playback levels, before recorded source attenuation.
  final Map<(int, int), double> laneLevels;

  /// Independent live monitor levels.
  final Map<int, double> monitorLevels;

  /// Capture trim and future source positioning.
  final InputSetup inputSetup;

  /// Confirmed destination controls.
  final OutputSetup outputSetup;

  /// Temporary audibility flags; persistence must omit these.
  final Map<int, bool> trackSolos;

  /// Future input assignment per stable lane slot.
  final Map<(int, int), int> laneInputs;

  /// Playback routes including inactive lane slots.
  final Map<(int, int), int> laneOutputs;

  /// Active lane counts, independent from whether audio is present.
  final Map<int, int> laneCounts;

  /// Structural validity, independent of the outgoing rig's arm state. Lane
  /// inputs and monitor levels take any source below [kMaxSources]: whether
  /// a new route may name one is `LooperRepository.isSource`'s answer.
  bool get isValid =>
      inputSetup.isValid &&
      outputSetup.isValid &&
      laneInputs.entries.every(
        (e) => _lane(e.key) && e.value >= -1 && e.value < kMaxSources,
      ) &&
      laneOutputs.entries.every(
        (e) => _lane(e.key) && e.value >= 0 && e.value <= 0xffffffff,
      ) &&
      laneCounts.entries.every(
        (e) => e.key >= 0 && e.key < 8 && e.value >= 1 && e.value <= kMaxLanes,
      ) &&
      trackLevels.entries.every(
        (e) => e.key >= 0 && e.key < 8 && _level(e.value),
      ) &&
      trackPans.entries.every(
        (e) => e.key >= 0 && e.key < 8 && _pan(e.value),
      ) &&
      trackSolos.keys.every((key) => key >= 0 && key < 8) &&
      laneLevels.entries.every(
        (e) =>
            e.key.$1 >= 0 &&
            e.key.$1 < 8 &&
            e.key.$2 >= 0 &&
            e.key.$2 < kMaxLanes &&
            _level(e.value),
      ) &&
      monitorLevels.entries.every(
        (e) =>
            e.key >= 0 &&
            e.key < kMaxSources &&
            _level(e.value) &&
            e.value <= 1,
      );

  static bool _lane((int, int) key) =>
      key.$1 >= 0 && key.$1 < 8 && key.$2 >= 0 && key.$2 < kMaxLanes;

  static bool _level(double value) =>
      value.isFinite && value >= 0 && value <= 2;

  static bool _pan(double value) => value.isFinite && value >= -1 && value <= 1;

  /// Replaces only the supplied controls.
  MixSettingsSnapshot copyWith({
    Map<int, double>? trackLevels,
    Map<int, double>? trackPans,
    Map<(int, int), double>? laneLevels,
    Map<int, double>? monitorLevels,
    InputSetup? inputSetup,
    OutputSetup? outputSetup,
    Map<int, bool>? trackSolos,
    Map<(int, int), int>? laneInputs,
    Map<(int, int), int>? laneOutputs,
    Map<int, int>? laneCounts,
  }) => MixSettingsSnapshot(
    trackLevels: trackLevels ?? this.trackLevels,
    trackPans: trackPans ?? this.trackPans,
    laneLevels: laneLevels ?? this.laneLevels,
    monitorLevels: monitorLevels ?? this.monitorLevels,
    inputSetup: inputSetup ?? this.inputSetup,
    outputSetup: outputSetup ?? this.outputSetup,
    trackSolos: trackSolos ?? this.trackSolos,
    laneInputs: laneInputs ?? this.laneInputs,
    laneOutputs: laneOutputs ?? this.laneOutputs,
    laneCounts: laneCounts ?? this.laneCounts,
  );

  @override
  List<Object?> get props => [
    trackLevels,
    trackPans,
    laneLevels,
    monitorLevels,
    inputSetup,
    outputSetup,
    trackSolos,
    laneInputs,
    laneOutputs,
    laneCounts,
  ];
}
