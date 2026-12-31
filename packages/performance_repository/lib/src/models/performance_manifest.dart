import 'package:audio_values/audio_values.dart';
import 'package:meta/meta.dart';
import 'package:performance_repository/src/engine_contract.dart';
import 'package:performance_repository/src/models/performance_chains.dart';
import 'package:performance_repository/src/models/performance_names.dart';
import 'package:performance_repository/src/models/recording_format.dart';

bool _requiredCapturePolicy(Object? value) {
  if (value is! bool) throw const FormatException('invalid capture policy');
  return value;
}

int _captureBus(Object? value, {bool omitted = false}) {
  if (omitted) return 0;
  if (value is! int || value < 0 || value >= 16) {
    throw const FormatException('invalid capture bus');
  }
  return value;
}

int _captureMask(Object? value, int bus) {
  if (value is! int || value <= 0 || value > 0xFFFFFFFF) {
    throw const FormatException('invalid capture mask');
  }
  final pair = 0x3 << (bus * 2);
  if ((value & ~pair) != 0) {
    throw const FormatException('capture mask outside destination');
  }
  return value;
}

int _outputEnabledMask(Object? value, {bool omitted = false}) {
  if (omitted) return 0xFFFFFFFF;
  if (value is! int || value < 0 || value > 0xFFFFFFFF) {
    throw const FormatException('invalid output enabled mask');
  }
  return value;
}

double _outputLevel(Object? value, {bool omitted = false}) {
  if (omitted) return 1;
  if (value is! num || !value.isFinite || value < 0 || value > 1) {
    throw const FormatException('invalid output level');
  }
  return value.toDouble();
}

bool _outputMuted(Object? value, {bool omitted = false}) {
  if (omitted) return false;
  if (value is! bool) throw const FormatException('invalid output mute');
  return value;
}

/// One lane's PCM + (arm-only) effect chain at the moment of a performance
/// snapshot.
///
/// [deferred] mirrors the umbrella plan's D-SNAP: a lane mid-overdub at arm
/// has no stable PCM to export yet (the audio thread is still writing it) —
/// [pcmFile] is `null` and [deferred] is `true`. Its content instead reaches
/// disk via the retired-layer persistence path (part 5) when the overdub
/// pass finally retires; the disarm-time snapshot pass covers the common case
/// (a track recorded fresh and finished during the performance).
@immutable
class PerformanceLaneSnapshot {
  /// Creates a [PerformanceLaneSnapshot].
  const new({
    required this.lane,
    required this.lengthFrames,
    required this.deferred,
    this.pcmFile,
    this.heardFile,
    this.playsClean = false,
    this.effects = const [],
    this.chainEnabled = true,
    this.takeId = 0,
    this.volume = 1,
    this.pan = 0,
    this.muted = false,
    this.outputMask = 3,
  });

  /// Rebuilds a [PerformanceLaneSnapshot] from a decoded JSON map. An absent
  /// `chainEnabled` reads as engaged — see [chainEnabled]. An absent `takeId`
  /// reads as `0` (unknown / not a settled lane-0 entry) — see [takeId].
  factory fromJson(Map<String, dynamic> json) => PerformanceLaneSnapshot(
    lane: (json['lane'] as num).toInt(),
    lengthFrames: (json['lenFrames'] as num).toInt(),
    deferred: json['deferred'] as bool,
    pcmFile: json['pcmRef'] as String?,
    heardFile: json['heardPcmRef'] as String?,
    playsClean: json['source'] == 'clean',
    chainEnabled: json['chainEnabled'] as bool? ?? true,
    takeId: (json['takeId'] as num?)?.toInt() ?? 0,
    volume: (json['volume'] as num?)?.toDouble() ?? 1,
    pan: (json['pan'] as num?)?.toDouble() ?? 0,
    muted: json['muted'] as bool? ?? false,
    outputMask: (json['outputMask'] as num?)?.toInt() ?? 3,
    effects: effectsFromJson(json['effects']),
  );

  /// Lane index within the track.
  final int lane;

  /// Captured length in frames (`0` for a deferred lane).
  final int lengthFrames;

  /// Whether this lane was mid-overdub at snapshot time (no stable PCM yet).
  final bool deferred;

  /// The lane's exported WAV filename relative to the bundle directory (e.g.
  /// `loops/track0-lane0.wav`), or `null` when [deferred] or empty.
  final String? pcmFile;

  /// The lane's heard image (#1713) as a stereo WAV beside [pcmFile]
  /// (e.g. `loops/track0-lane0-heard.wav`), or `null` when the take has
  /// none. The offline renderer's wet stem plays it where the lane played
  /// its image; the dry stem keeps [pcmFile].
  final String? heardFile;

  /// Whether the lane played its clean take through its chain at this
  /// snapshot although it has a [heardFile] (#1713): its effects were edited
  /// after it was recorded. Written as `"source": "clean"` only when true.
  final bool playsClean;

  /// The lane's effect chain, in order (each entry carrying its own `enabled`
  /// bit). Only ever populated on an arm-time snapshot ("chain at t=0" — the
  /// ER diagram's `FX_ENTRY`); a disarm-time snapshot leaves this empty since
  /// chain changes are already logged (D-LOG), not re-snapshotted.
  final List<EffectSnapshot> effects;

  /// Whether the lane's chain was engaged as a whole at arm time (R15/R3).
  /// Written only when disabled, so an enabled chain leaves the manifest
  /// byte-identical to what a pre-FX-v3 build wrote; a reader tells "absent
  /// because enabled" from "absent because legacy" via
  /// [PerformanceArmSnapshot.fxStagesVersion].
  ///
  /// **Arm-time only**, exactly like [effects] — a disarm-time snapshot never
  /// reports it and so always leaves it at `true`. A reader reconciling the two
  /// passes must take this flag (and [effects]) from the ARM entry even when it
  /// prefers the disarm entry's PCM; reading it off a disarm entry would report
  /// every bypassed chain as engaged.
  final bool chainEnabled;

  /// The monotonic id of the take this lane-0 image is the result of (#819),
  /// carried from the engine snapshot's `settledTakeId` across the FFI boundary
  /// so the offline renderer (`perf_render.c`) can anchor the DISARM image at
  /// the `RECORD_END` whose logged take id matches — an identity, not the old
  /// "first RECORD_END on this channel" ordinal proxy that mis-anchored on a
  /// clear-then-re-record or an abort-before-content (#264).
  ///
  /// **Disarm-time lane 0 only**, and presence-keyed: written only when `> 0`,
  /// so an arm-time snapshot, a non-zero lane, or a settled take that predates
  /// the id machinery leaves the manifest byte-identical to what a build
  /// without take ids wrote. `0` means "no identity recorded", and the renderer
  /// then places no disarm segment for the channel (the arm image covers it).
  final int takeId;

  /// Effective arm/disarm lane level used by offline route replay.
  final double volume;

  /// Effective arm/disarm lane pan used by offline route replay.
  final double pan;

  /// Whether the lane was muted at this snapshot boundary.
  final bool muted;

  /// Output channel mask for this lane at the snapshot boundary.
  final int outputMask;

  /// Serializes this lane snapshot to a JSON map.
  Map<String, dynamic> toJson() => {
    'lane': lane,
    'lenFrames': lengthFrames,
    'deferred': deferred,
    if (pcmFile != null) 'pcmRef': pcmFile,
    'heardPcmRef': ?heardFile,
    if (playsClean) 'source': 'clean',
    if (!chainEnabled) 'chainEnabled': false,
    if (takeId > 0) 'takeId': takeId,
    'volume': volume,
    'pan': pan,
    'muted': muted,
    'outputMask': outputMask,
    if (effects.isNotEmpty) 'effects': [for (final e in effects) e.toJson()],
  };
}

/// One track's state + lanes at the moment of a performance snapshot.
@immutable
class PerformanceTrackSnapshot {
  /// Creates a [PerformanceTrackSnapshot].
  const new({
    required this.channel,
    required this.state,
    required this.volume,
    required this.muted,
    required this.multiple,
    this.solo = false,
    this.anchorLap = 0,
    this.lanes = const [],
    this.name,
  });

  /// Rebuilds a [PerformanceTrackSnapshot] from a decoded JSON map.
  factory fromJson(Map<String, dynamic> json) => PerformanceTrackSnapshot(
    channel: (json['channel'] as num).toInt(),
    state: TrackState.values.byName(json['state'] as String),
    volume: (json['volume'] as num).toDouble(),
    muted: json['muted'] as bool,
    multiple: (json['multiple'] as num).toInt(),
    // Absent in manifests written before per-track solo existed.
    solo: json['solo'] as bool? ?? false,
    // Absent when 0, and in manifests written before #854.
    anchorLap: (json['anchorLap'] as num?)?.toInt() ?? 0,
    lanes: [
      for (final l in (json['lanes'] as List<dynamic>? ?? const []))
        PerformanceLaneSnapshot.fromJson(l as Map<String, dynamic>),
    ],
    // Absent when the player gave none, and before #1799.
    name: json['name'] as String?,
  );

  /// Track channel index.
  final int channel;

  /// State-machine phase at snapshot time.
  final TrackState state;

  /// Playback gain in `0..LE_MAX_GAIN` (2.0, +6.02 dB headroom above unity).
  final double volume;

  /// Whether the track is muted.
  final bool muted;

  /// Whether the track is soloed: while any track is, only soloed tracks are
  /// audible. Independent of [muted].
  final bool solo;

  /// Track length in whole base loops.
  final int multiple;

  /// The lap the take was played on (#854, `TrackSnapshot.anchorLap`): the
  /// offline renderer places an arm-time image of several base loops at the
  /// segment the take sounded at arm. Written only when nonzero, so a
  /// manifest without it is what a build before #854 wrote.
  final int anchorLap;

  /// Per-lane snapshots, in lane order.
  final List<PerformanceLaneSnapshot> lanes;

  /// The name the player gave the track ([PerformanceNames.tracks]), or
  /// `null` when it has none. Recorded on the arm pass only (#1799).
  final String? name;

  /// Serializes this track snapshot to a JSON map.
  Map<String, dynamic> toJson() => {
    'channel': channel,
    if (name != null) 'name': name,
    'state': state.name,
    'volume': volume,
    'muted': muted,
    'solo': solo,
    'multiple': multiple,
    if (anchorLap > 0) 'anchorLap': anchorLap,
    'lanes': [for (final l in lanes) l.toJson()],
  };
}

/// The arm-time snapshot (ARM_SNAPSHOT / TRACK_STATE / LANE_SNAPSHOT /
/// FX_ENTRY in the umbrella plan's data model): clock position, transport +
/// mix state, and every settled lane's PCM + effect chain, plus the monitor
/// and bus-stage state the engine snapshot alone cannot supply (see
/// [PerformanceChains]).
///
/// All four FX stages of the v3 model are recorded — Input ([monitors]), Loop
/// (per-lane, inside [tracks]), Track ([trackChains]) and captured output
/// ([outputEffects] + [outputChainEnabled]) — each with its chain-enabled flag
/// and each entry with its own `enabled` bit, so a replay seeds arm-time bypass
/// state rather than assuming everything was audible (R3). [fxStagesVersion] is
/// the presence-keyed marker that tells a legacy snapshot (written before those
/// fields existed) from a current one whose defaults happen to be omitted
/// (R20).
@immutable
class PerformanceArmSnapshot {
  /// Creates a [PerformanceArmSnapshot].
  const new({
    required this.masterGain,
    required this.limiterEnabled,
    required this.limiterCeiling,
    required this.latencyOffsetFrames,
    this.tempoBpm = 0,
    this.tracks = const [],
    this.monitors = const [],
    this.trackChains = const [],
    this.outputChains = const [],
    this.outputEffects = const [],
    this.outputChainEnabled = true,
    this.fxStagesVersion = currentFxStagesVersion,
    this.followOutput = false,
    this.captureBus = 0,
    this.captureMask = 3,
    this.outputEnabledMask = 0xFFFFFFFF,
    this.outputLevel = 1,
    this.outputMuted = false,
    this.inputNames = const {},
  });

  /// Presence-keyed, matching the session manifest's own migration style (no
  /// version `switch`): an absent `fxStagesVersion` marks a LEGACY snapshot —
  /// bus stages empty, every chain enabled — and the two bus fields are simply
  /// absent there. The old `clockFrame`/`masterLenFrames` master-phase anchor
  /// is not read: the renderer takes the arm phase from events.log's
  /// `LE_PLOG_PERF_ARMED` fact now (#262), so any such keys in an older bundle
  /// are ignored.
  ///
  /// A snapshot written before capture destinations
  /// ([writtenBeforeDestinations]) has no capture policy or mask. Those
  /// builds tapped the first two enabled outputs after the master gain and
  /// limiter, with no destination level or mute in between, so it reads as
  /// [followOutput] `false` on bus 0 with [captureMask] `3`. That holds only
  /// when [channelLayout], the sidecar's `channel_layout`, says the master
  /// was captured in stereo; otherwise this throws [FormatException].
  factory fromJson(Map<String, dynamic> json, {Object? channelLayout}) {
    final beforeDestinations = writtenBeforeDestinations(json);
    if (beforeDestinations &&
        (channelLayout is! Map<String, dynamic> ||
            channelLayout['master_channels'] != 2)) {
      throw const FormatException(
        'an arm snapshot from before capture destinations needs a stereo '
        'master',
      );
    }
    final bus = _captureBus(
      json['captureBus'],
      omitted: !json.containsKey('captureBus'),
    );
    final mask = beforeDestinations
        ? 3
        : _captureMask(json['captureMask'], bus);
    return PerformanceArmSnapshot(
      masterGain: (json['masterGain'] as num).toDouble(),
      limiterEnabled: json['limiterOn'] as bool,
      limiterCeiling: (json['limiterCeiling'] as num).toDouble(),
      latencyOffsetFrames: (json['latencyOffsetFrames'] as num).toInt(),
      tempoBpm: (json['tempoBpm'] as num?)?.toDouble() ?? 0,
      // A capture policy is mandatory, except in the September shape
      // above; a missing or malformed value is an invalid manifest rather
      // than a request to infer output behavior.
      followOutput:
          !beforeDestinations && _requiredCapturePolicy(json['followOutput']),
      captureBus: bus,
      captureMask: mask,
      outputEnabledMask: _outputEnabledMask(
        json['outputEnabledMask'],
        omitted: !json.containsKey('outputEnabledMask'),
      ),
      inputNames: {
        for (final e in (json['inputs'] as List<dynamic>? ?? const []))
          ((e as Map<String, dynamic>)['input'] as num).toInt():
              e['name'] as String,
      },
      outputLevel: _outputLevel(
        json['outputLevel'],
        omitted: !json.containsKey('outputLevel'),
      ),
      outputMuted: _outputMuted(
        json['outputMuted'],
        omitted: !json.containsKey('outputMuted'),
      ),
      fxStagesVersion:
          (json['fxStagesVersion'] as num?)?.toInt() ?? legacyFxStagesVersion,
      tracks: [
        for (final t in (json['tracks'] as List<dynamic>? ?? const []))
          PerformanceTrackSnapshot.fromJson(t as Map<String, dynamic>),
      ],
      monitors: [
        for (final m in (json['monitors'] as List<dynamic>? ?? const []))
          m as Map<String, dynamic>,
      ],
      trackChains: [
        for (final c in (json['trackChains'] as List<dynamic>? ?? const []))
          PerformanceTrackChain.fromJson(c as Map<String, dynamic>),
      ],
      outputChains: [
        for (final c in (json['outputChains'] as List<dynamic>? ?? const []))
          PerformanceOutputChain.fromJson(c as Map<String, dynamic>),
      ],
      outputEffects: effectsFromJson(json['outputEffects']),
      outputChainEnabled: json['outputChainEnabled'] as bool? ?? true,
    );
  }

  /// Every key a snapshot written before capture destinations (f9d8de318,
  /// 2026-10-01) can carry, without a master chain: those builds wrote
  /// `masterEffects` and `masterChainEnabled` only for a master chain, which
  /// this format does not read.
  static const _beforeDestinationsKeys = {
    'masterGain',
    'limiterOn',
    'limiterCeiling',
    'latencyOffsetFrames',
    'tempoBpm',
    'fxStagesVersion',
    'tracks',
    'monitors',
    'trackChains',
  };

  /// Whether [json] is an arm snapshot as the builds before capture
  /// destinations wrote it (#1853): FX stages version 1 and no key those
  /// builds did not write, so no capture policy or mask. Snapshots with a
  /// master chain, or from before the FX stages marker, are not.
  static bool writtenBeforeDestinations(Map<String, dynamic> json) =>
      json['fxStagesVersion'] == 1 &&
      json.keys.every(_beforeDestinationsKeys.contains);

  /// This snapshot with the captured destination's callback-frozen facts.
  /// The caller records them after arming rather than trusting pre-arm state.
  PerformanceArmSnapshot withCapture({
    required bool followOutput,
    required int captureBus,
    required int captureMask,
    required int outputEnabledMask,
    required double outputLevel,
    required bool outputMuted,
    required List<EffectSnapshot> outputEffects,
    required bool outputChainEnabled,
  }) => PerformanceArmSnapshot(
    masterGain: masterGain,
    limiterEnabled: limiterEnabled,
    limiterCeiling: limiterCeiling,
    latencyOffsetFrames: latencyOffsetFrames,
    tempoBpm: tempoBpm,
    tracks: tracks,
    inputNames: inputNames,
    monitors: monitors,
    trackChains: trackChains,
    outputChains: outputChains,
    outputEffects: outputEffects,
    outputChainEnabled: outputChainEnabled,
    fxStagesVersion: fxStagesVersion,
    followOutput: followOutput,
    captureBus: captureBus,
    captureMask: captureMask,
    outputEnabledMask: outputEnabledMask,
    outputLevel: outputLevel,
    outputMuted: outputMuted,
  );

  /// The FX-stage schema revision this code writes (R20): the four-stage model
  /// with per-chain + per-slot enabled flags.
  static const int currentFxStagesVersion = 1;

  /// The revision a snapshot with NO `fxStagesVersion` marker reads as: a
  /// pre-FX-v3 capture that knew only the Input and Loop stages and had no
  /// concept of a disabled chain or slot.
  static const int legacyFxStagesVersion = 0;

  /// Hardware master output gain at arm time (excluded from capture).
  final double masterGain;

  /// Whether the master peak limiter was enabled at arm time.
  final bool limiterEnabled;

  /// The master peak limiter's ceiling at arm time.
  final double limiterCeiling;

  /// The active device profile's latency offset in frames at arm time.
  final int latencyOffsetFrames;

  /// The take's capture policy (slice 3b), frozen at arm: `false` (the
  /// default) captures [captureBus] after its chain and before its level and
  /// mute; `true` (Follow output volume) applies that destination's level
  /// and mute, including their changes during the take. Both policies exclude
  /// Mono, Balance, hardware master gain and limiter. The policy key is
  /// required for this format, except in a snapshot written before capture
  /// destinations, which reads as `false` ([PerformanceArmSnapshot.fromJson]).
  final bool followOutput;

  /// The output destination the take captured — the first one with an
  /// enabled channel at arm, which need not be destination 0. The render
  /// replays this destination's level and mute, so a rig on the second pair
  /// is rendered with the level the performer actually rode.
  final int captureBus;

  /// Enabled channels on the selected destination, frozen at arm.
  final int captureMask;

  /// Hardware output gate frozen at the callback arm boundary.
  final int outputEnabledMask;

  /// [captureBus]'s level at arm time, the starting point of the render's
  /// replay under [followOutput].
  final double outputLevel;

  /// Whether [captureBus] was muted at arm time.
  final bool outputMuted;

  /// Denominator-note beats per minute the engine read at the arm instant;
  /// `0` = unset, stored verbatim exactly like `Session.tempoBpm` (the same
  /// engine value A7 threads into the session manifest's v4 `tempoBpm`), and
  /// what a pre-#281 snapshot reads back as. The **crash-salvage fallback**,
  /// not the authoritative export tempo: D6's tempo lock only engages once
  /// grid content exists, so a tempo dialed in (or derived by the first
  /// loop) after an arm-over-empty-grid is only knowable at disarm —
  /// [PerformanceDisarmSnapshot.tempoBpm] carries that read, and a capture
  /// that crashed before its disarm pass falls back to this one.
  final double tempoBpm;

  /// Every track's state at arm time.
  final List<PerformanceTrackSnapshot> tracks;

  /// Hardware input to the name the player gave it
  /// ([PerformanceNames.inputs]), written as `inputs`: `[{input, name}]`.
  /// Empty when no input is named, and before #1799.
  final Map<int, String> inputNames;

  /// Every monitor input's configuration at arm time (the Input stage), as
  /// pre-encoded JSON maps (`{input, enabled, outputMask, volume, muted,
  /// chainEnabled?, effects}`).
  final List<Map<String, dynamic>> monitors;

  /// Every track's Track-stage (stereo bus) chain at arm time. Empty for a
  /// legacy snapshot ([legacyFxStagesVersion]) — and for a rig that simply has
  /// no bus FX.
  final List<PerformanceTrackChain> trackChains;

  /// Configured destination chains observed before arm. The captured chain
  /// below is authoritative for replay, including edits while arm was pending.
  final List<PerformanceOutputChain> outputChains;

  /// The captured destination's output chain, frozen at arm, in order.
  final List<EffectSnapshot> outputEffects;

  /// Whether that chain was engaged at arm time.
  final bool outputChainEnabled;

  /// Which FX-stage schema this snapshot was written under (R20):
  /// [currentFxStagesVersion] for a four-stage capture,
  /// [legacyFxStagesVersion] when the marker was absent. A reader uses it to
  /// tell an omitted default from an unknowable legacy value.
  final int fxStagesVersion;

  /// Serializes this snapshot to a JSON map. The captured channel mask is
  /// always present and valid for the selected destination; bus 0 is omitted
  /// because it is the format's defined default. Empty effect chains and
  /// engaged flags retain their compact representation.
  Map<String, dynamic> toJson() {
    _captureBus(captureBus);
    _captureMask(captureMask, captureBus);
    _outputEnabledMask(outputEnabledMask);
    _outputLevel(outputLevel);
    _outputMuted(outputMuted);
    return {
      'masterGain': masterGain,
      'limiterOn': limiterEnabled,
      'limiterCeiling': limiterCeiling,
      'latencyOffsetFrames': latencyOffsetFrames,
      'tempoBpm': tempoBpm,
      'followOutput': followOutput,
      if (captureBus != 0) 'captureBus': captureBus,
      'captureMask': captureMask,
      'outputEnabledMask': outputEnabledMask,
      if (outputLevel != 1) 'outputLevel': outputLevel,
      if (outputMuted) 'outputMuted': true,
      if (fxStagesVersion != legacyFxStagesVersion)
        'fxStagesVersion': fxStagesVersion,
      'tracks': [for (final t in tracks) t.toJson()],
      if (inputNames.isNotEmpty)
        'inputs': [
          for (final input in inputNames.keys.toList()..sort())
            {'input': input, 'name': inputNames[input]},
        ],
      'monitors': monitors,
      if (trackChains.isNotEmpty)
        'trackChains': [for (final c in trackChains) c.toJson()],
      if (outputChains.isNotEmpty)
        'outputChains': [for (final c in outputChains) c.toJson()],
      if (outputEffects.isNotEmpty)
        'outputEffects': [for (final e in outputEffects) e.toJson()],
      if (!outputChainEnabled) 'outputChainEnabled': false,
    };
  }
}

/// The disarm-time snapshot (DISARM_SNAPSHOT): a second settled-lane capture
/// pass covering a track recorded fresh during the performance and then just
/// played — recording finalization produces no retire event, so without this
/// pass its stem would have no PCM source anywhere (D-SNAP).
@immutable
class PerformanceDisarmSnapshot {
  /// Creates a [PerformanceDisarmSnapshot].
  const new({
    this.tempoBpm = 0,
    this.tracks = const [],
    this.chains = const [],
  });

  /// Rebuilds a [PerformanceDisarmSnapshot] from a decoded JSON map.
  factory fromJson(Map<String, dynamic> json) => PerformanceDisarmSnapshot(
    tempoBpm: (json['tempoBpm'] as num?)?.toDouble() ?? 0,
    tracks: [
      for (final t in (json['tracks'] as List<dynamic>? ?? const []))
        PerformanceTrackSnapshot.fromJson(t as Map<String, dynamic>),
    ],
    chains: [
      for (final chain in (json['chains'] as List<dynamic>? ?? const []))
        PerformanceEndChain.fromJson(chain as Map<String, dynamic>),
    ],
  );

  /// Denominator-note beats per minute the engine read at disarm; `0` =
  /// unset, stored verbatim (session-manifest parity), and what a pre-#281
  /// snapshot reads back as. The **authoritative** export tempo: D6's tempo
  /// lock only engages once grid content exists, so the arm-time read
  /// ([PerformanceArmSnapshot.tempoBpm]) can predate a tempo dialed in — or
  /// derived by the first loop — during the take, while by disarm the lock
  /// has engaged in every case where the take has a grid at all.
  final double tempoBpm;

  /// Every track's state at disarm time.
  final List<PerformanceTrackSnapshot> tracks;

  /// The pedals of the tracks as the take ends.
  final List<PerformanceEndChain> chains;

  /// Serializes this snapshot to a JSON map.
  Map<String, dynamic> toJson() => {
    'tempoBpm': tempoBpm,
    'tracks': [for (final t in tracks) t.toJson()],
    if (chains.isNotEmpty) 'chains': [for (final c in chains) c.toJson()],
  };
}

/// One retired overdub layer's raw PCM file (already written natively by
/// `perf_drain.c`, part 5) — parsed here read-only so callers (the offline
/// renderer, tests) get typed access instead of re-parsing JSON.
@immutable
class PerformanceLayerEntry {
  /// Creates a [PerformanceLayerEntry].
  const new({
    required this.channel,
    required this.slot,
    required this.generation,
    required this.frame,
    required this.frameCount,
    required this.laneCount,
    required this.filename,
  });

  /// Rebuilds a [PerformanceLayerEntry] from a decoded JSON map.
  factory fromJson(Map<String, dynamic> json) => PerformanceLayerEntry(
    channel: (json['channel'] as num).toInt(),
    slot: (json['slot'] as num).toInt(),
    generation: (json['generation'] as num).toInt(),
    frame: (json['frame'] as num).toInt(),
    frameCount: (json['frame_count'] as num).toInt(),
    laneCount: (json['lane_count'] as num).toInt(),
    filename: json['filename'] as String,
  );

  /// Track channel the layer belongs to.
  final int channel;

  /// The pool slot the layer occupied at retire time.
  final int slot;

  /// The track's dub generation at retire time.
  final int generation;

  /// Best-effort capture-frame snapshot at retire time (not sample-accurate;
  /// see `layer_staging_ring.h`).
  final int frame;

  /// Frame count of the layer's PCM.
  final int frameCount;

  /// Number of interleaved lanes in the layer's PCM file.
  final int laneCount;

  /// The raw PCM filename within the capture directory.
  final String filename;
}

/// The `performance.json` sidecar manifest, merging the native fields
/// `perf_drain.c` writes continuously while armed (sample rate, capture
/// frames, overrun accounting, the retired-layer manifest) with the arm +
/// disarm snapshots and slug this Dart layer adds at finalize.
///
/// The native fields are kept as a raw, passed-through map ([native]) rather
/// than individually re-modeled: this package only ever augments and
/// re-serializes them, so round-tripping the exact map avoids any risk of a
/// lossy re-encoding drifting from what `perf_drain.c` actually wrote.
@immutable
class PerformanceManifest {
  /// Creates a [PerformanceManifest].
  const new({
    required this.slug,
    required this.finalized,
    required this.native,
    this.armSnapshot,
    this.disarmSnapshot,
  });

  /// Rebuilds a [PerformanceManifest] from a decoded `performance.json` map.
  ///
  /// [native] strips this package's own fields (`slug`, `armSnapshot`,
  /// `disarmSnapshot`, `finalized`) out of [json] rather than storing it
  /// whole: a manifest that has already been finalized once carries those
  /// fields itself, and storing them in `native` would let a stale prior
  /// `armSnapshot`/`disarmSnapshot` leak back out of [toJson] on a second
  /// finalize pass that doesn't happen to supply a fresh replacement (see
  /// `PerformanceRepository._finalize`, which re-finalizes via this factory
  /// for exactly that reason).
  factory fromJson(Map<String, dynamic> json) {
    final armJson = json['armSnapshot'];
    final disarmJson = json['disarmSnapshot'];
    final native = Map<String, dynamic>.of(json)
      ..remove('slug')
      ..remove('armSnapshot')
      ..remove('disarmSnapshot')
      ..remove('finalized');
    return PerformanceManifest(
      slug: json['slug'] as String? ?? '',
      finalized: json['finalized'] as bool? ?? false,
      native: native,
      armSnapshot: armJson is Map<String, dynamic>
          ? PerformanceArmSnapshot.fromJson(
              armJson,
              channelLayout: json['channel_layout'],
            )
          : null,
      disarmSnapshot: disarmJson is Map<String, dynamic>
          ? PerformanceDisarmSnapshot.fromJson(disarmJson)
          : null,
    );
  }

  /// The bundle's directory-name slug (`perf-YYYYMMDD-HHMMSS`, D-NAME).
  final String slug;

  /// Whether finalize completed (the crash-salvage marker, D-SALVAGE).
  final bool finalized;

  /// The raw decoded `performance.json` map, as last read from disk —
  /// carries every native field (`sample_rate`, `capture_frames`,
  /// `overrun_count`, `zero_filled_frames`, `overrun_gaps`, `layers`,
  /// `stopped_early`) verbatim.
  final Map<String, dynamic> native;

  /// The arm-time snapshot, or `null` if the capture crashed before it could
  /// be written (see `arm-snapshot.json`'s own crash-survival note).
  final PerformanceArmSnapshot? armSnapshot;

  /// The disarm-time snapshot, or `null` for a capture recovered from a crash
  /// (there is no live engine left to take a second pass from).
  final PerformanceDisarmSnapshot? disarmSnapshot;

  /// The negotiated sample rate, from the native fields.
  int get sampleRate => (native['sample_rate'] as num?)?.toInt() ?? 0;

  /// Total frames captured since arm, from the native fields.
  int get captureFrames => (native['capture_frames'] as num?)?.toInt() ?? 0;

  /// Capture ring overruns since arm, from the native fields.
  int get overrunCount => (native['overrun_count'] as num?)?.toInt() ?? 0;

  /// Frames of digital silence the drain substituted into the take, summed
  /// over every capture file, from the native fields.
  ///
  /// Not the same as [overrunCount]: that counts frames the audio thread
  /// could not enqueue, while this counts the silence actually written —
  /// which a take can carry with a clean [overrunCount] (#710). `0` on a
  /// sidecar written before the field existed.
  int get zeroFilledFrames =>
      (native['zero_filled_frames'] as num?)?.toInt() ?? 0;

  /// Why capture stopped early (`disk_full` / `device_changed`), or `null`
  /// for a normal disarm.
  String? get stoppedEarly => native['stopped_early'] as String?;

  /// The take's id (32 lower-case hex digits), from the native fields;
  /// null for a capture written before takes had ids.
  String? get takeId => native['take_id'] as String?;

  /// Samples above full scale in the whole take, from the native fields;
  /// 0 for a capture written before overs were counted.
  int get overs => (native['overs'] as num?)?.toInt() ?? 0;

  /// Every recorded part of every stream, in the order the native drain
  /// listed them; empty for a capture written before ordered parts.
  ///
  /// Throws [FormatException] for a malformed entry.
  List<TakePart> get parts => [
    for (final p in (native['parts'] as List<dynamic>? ?? const []))
      TakePart.fromJson(p as Map<String, dynamic>),
  ];

  /// Every retired overdub layer's raw PCM file (part 5), from the native
  /// fields.
  List<PerformanceLayerEntry> get layers => [
    for (final l in (native['layers'] as List<dynamic>? ?? const []))
      PerformanceLayerEntry.fromJson(l as Map<String, dynamic>),
  ];

  /// Serializes this manifest to a JSON map: every native field verbatim,
  /// overlaid with this package's own fields.
  Map<String, dynamic> toJson() => {
    ...native,
    'slug': slug,
    if (armSnapshot != null) 'armSnapshot': armSnapshot!.toJson(),
    if (disarmSnapshot != null) 'disarmSnapshot': disarmSnapshot!.toJson(),
    'finalized': finalized,
  };
}
