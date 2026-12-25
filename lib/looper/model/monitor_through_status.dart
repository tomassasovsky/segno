import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/sound_rig.dart';

/// What a track's Monitor through track does now, or why it does nothing
/// (SEG-125).
enum MonitorThroughState {
  /// It is Off.
  off,

  /// The live input goes through the track, which records or waits to.
  active,

  /// The live input goes through the track only because it is armed: selected
  /// in Record mode. One that records or waits to keeps it in any mode.
  activeArmed,

  /// The live input goes through the track, whose loop Stop silenced.
  activeStopped,

  /// It waits for the track to record.
  untilRecording,

  /// It waits for the track to be selected in Record mode.
  untilSelected,

  /// The live input goes through another track.
  otherTrack,

  /// Another track records, without its effects on the live input.
  otherRecords,

  /// It is ignored: the effects budget has no room for it.
  noRoom,

  /// The track has no effects.
  noEffects,

  /// The track's effects are all off.
  effectsOff,

  /// The track records no input.
  noInput,

  /// The player muted the track.
  muted,

  /// Another track is soloed.
  soloedAway,

  /// The track is faded out.
  fadedOut,

  /// The track plays through no output.
  noOutput,

  /// Hear it live is Never for what the track records.
  neverHeard,

  /// The live input is muted.
  inputMuted,

  /// Hear it live is While recording, and nothing records.
  needsAlways,
}

/// The [MonitorThroughState] of one track, with what its words name.
///
/// The order in which tracks take the live input, and what keeps one from it,
/// follow the engine's (`engine_live.c`).
class MonitorThroughStatus extends Equatable {
  /// Creates a [MonitorThroughStatus].
  const new(
    this.state, {
    this.track,
    this.inputs = const [],
    this.never = const [],
    this.delayMs = 0,
  });

  /// The status of track [channel] in [rig], whose live inputs are heard as
  /// [monitorOf] says.
  factory of(
    LooperState rig,
    int channel, {
    required InputMonitor Function(int input) monitorOf,
  }) {
    final track = _trackAt(rig, channel);
    if (track == null || track.monitorThrough == MonitorThrough.off) {
      return const MonitorThroughStatus(MonitorThroughState.off);
    }
    final blocked = _blocked(rig, track);
    if (blocked != null) return MonitorThroughStatus(blocked);

    // One lane has to be heard and take an open input: neither counts alone.
    final lanes = _heardLanes(rig, track).toList();
    final present = [
      for (final input in {for (final lane in lanes) lane.inputChannel})
        if (_present(rig, input)) input,
    ];
    if (present.isEmpty) {
      return const MonitorThroughStatus(MonitorThroughState.noInput);
    }
    final closed = [
      for (final input in present)
        if (monitorOf(input).mode == MonitorMode.off) input,
    ];
    if (closed.length == present.length) {
      return MonitorThroughStatus(
        MonitorThroughState.neverHeard,
        inputs: closed,
      );
    }
    final open = [
      for (final input in present)
        if (!closed.contains(input) && !monitorOf(input).muted) input,
    ];
    if (open.isEmpty) {
      return MonitorThroughStatus(
        MonitorThroughState.inputMuted,
        inputs: [
          for (final input in present)
            if (!closed.contains(input)) input,
        ],
      );
    }

    // A stereo pair shows one Hear it live, its left input's.
    final never = [
      for (final input in closed)
        if (monitorOf(soundInputShown(rig, input)).mode == MonitorMode.off)
          input,
    ];
    final ready = open.any(
      (input) =>
          monitorOf(input).mode == MonitorMode.on || rig.autoMonitorArms(input),
    );
    final recording = rig.tracks.where((t) => t.isCapturing).firstOrNull;
    final live = _liveTrack(rig, recording);
    if (live?.channel != channel) {
      if (live != null &&
          MonitorThroughStatus.of(
            rig,
            live.channel,
            monitorOf: monitorOf,
          ).isActive) {
        return MonitorThroughStatus(
          MonitorThroughState.otherTrack,
          track: live.channel,
          never: never,
        );
      }
      if (recording != null) {
        return MonitorThroughStatus(
          MonitorThroughState.otherRecords,
          track: recording.channel,
          never: never,
        );
      }
      return MonitorThroughStatus(
        track.monitorThrough == MonitorThrough.recording
            ? MonitorThroughState.untilRecording
            : ready
            ? MonitorThroughState.untilSelected
            : MonitorThroughState.needsAlways,
        never: never,
      );
    }
    if (!ready) {
      return MonitorThroughStatus(
        MonitorThroughState.needsAlways,
        never: never,
      );
    }
    return MonitorThroughStatus(
      lanes.any((lane) => lane.mutedByStop && open.contains(lane.inputChannel))
          ? MonitorThroughState.activeStopped
          : track.isCapturing || _waitsToRecord(track)
          ? MonitorThroughState.active
          : MonitorThroughState.activeArmed,
      never: never,
      delayMs: rig.status.fxAddedLatencyMs.round(),
    );
  }

  /// The least delay worth a word, in milliseconds: from about here a player
  /// feels it.
  static const int noticedDelayMs = 10;

  /// What it does.
  final MonitorThroughState state;

  /// The other track it names, or null.
  final int? track;

  /// The inputs it names.
  final List<int> inputs;

  /// The inputs of the track that stay silent, when others do not.
  final List<int> never;

  /// The most delay the effects add to live playing now, in milliseconds;
  /// 0 unless [isActive].
  final int delayMs;

  /// Whether the live input goes through the track now.
  bool get isActive =>
      state == MonitorThroughState.active ||
      state == MonitorThroughState.activeArmed ||
      state == MonitorThroughState.activeStopped;

  /// Whether it is on and does nothing until the player changes something
  /// else. One that waits its turn, or for the take that opens its input,
  /// does what it was asked.
  bool get doesNothing => switch (state) {
    MonitorThroughState.off ||
    MonitorThroughState.active ||
    MonitorThroughState.activeArmed ||
    MonitorThroughState.activeStopped ||
    MonitorThroughState.untilRecording ||
    MonitorThroughState.untilSelected ||
    MonitorThroughState.otherTrack ||
    MonitorThroughState.otherRecords ||
    MonitorThroughState.needsAlways => false,
    MonitorThroughState.noRoom ||
    MonitorThroughState.noEffects ||
    MonitorThroughState.effectsOff ||
    MonitorThroughState.noInput ||
    MonitorThroughState.muted ||
    MonitorThroughState.soloedAway ||
    MonitorThroughState.fadedOut ||
    MonitorThroughState.noOutput ||
    MonitorThroughState.neverHeard ||
    MonitorThroughState.inputMuted => true,
  };

  static Track? _trackAt(LooperState rig, int channel) =>
      rig.tracks.where((track) => track.channel == channel).firstOrNull;

  /// The lanes of [track] whose sound reaches an output, or would but for
  /// Stop.
  static Iterable<Lane> _heardLanes(LooperState rig, Track track) =>
      _unmuted(track)
          .where((lane) => lane.outputMask & rig.outputEnabledMask != 0);

  static Iterable<Lane> _unmuted(Track track) => track.lanes.where(
    (lane) => lane.inputChannel >= 0 && (!lane.muted || lane.mutedByStop),
  );

  static bool _present(LooperState rig, int input) =>
      input >= kInstrumentSourceBase || input < rig.status.inputChannels;

  /// What keeps [track] from taking a live input whoever is selected.
  static MonitorThroughState? _blocked(LooperState rig, Track track) {
    if (track.monitorThroughHeld) return MonitorThroughState.noRoom;
    if (track.effects.isEmpty) return MonitorThroughState.noEffects;
    if (!track.chainEnabled ||
        rig.fxHeld.contains(
          FxAddress(stage: FxStage.track, index: track.channel),
        ) ||
        !track.effects.any((fx) => fx.effectiveEnabled)) {
      return MonitorThroughState.effectsOff;
    }
    if (!track.solo && rig.tracks.any((other) => other.solo)) {
      return MonitorThroughState.soloedAway;
    }
    if (track.fade.amount <= 0) return MonitorThroughState.fadedOut;
    if (track.lanes.every((lane) => lane.inputChannel < 0)) {
      return MonitorThroughState.noInput;
    }
    if (_unmuted(track).isEmpty) return MonitorThroughState.muted;
    if (_heardLanes(rig, track).isEmpty) return MonitorThroughState.noOutput;
    return null;
  }

  /// The track the live input belongs to: the one that records, else the
  /// selected one, else the first that waits to record. Null when that track
  /// does not take it.
  static Track? _liveTrack(LooperState rig, Track? recording) {
    bool on(Track track) =>
        track.monitorThrough != MonitorThrough.off && !track.monitorThroughHeld;
    bool armed(Track track) =>
        on(track) && track.monitorThrough == MonitorThrough.armed;
    if (recording != null) return on(recording) ? recording : null;
    final selected = rig.armedTrack;
    if (selected != null) {
      final track = _trackAt(rig, selected);
      if (track != null && armed(track)) return track;
    }
    return rig.tracks
        .where((track) => armed(track) && _waitsToRecord(track))
        .firstOrNull;
  }

  static bool _waitsToRecord(Track track) =>
      track.pending ||
      track.pendingLaunch == PendingLaunchAction.record ||
      track.pendingLaunch == PendingLaunchAction.overdub;

  @override
  List<Object?> get props => [state, track, inputs, never, delayMs];
}
