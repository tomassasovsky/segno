import 'dart:math' as math;

import 'package:audio_values/audio_values.dart';
import 'package:meta/meta.dart';
import 'package:segno_engine/segno_engine.dart' show kMaxSources;
import 'package:session_repository/src/engine_contract.dart';
import 'package:session_repository/src/models/session_instruments.dart';
import 'package:session_repository/src/session_exception.dart';

/// What one recorded image is: the digest of its samples and the format they
/// are stored in (SEG-58). A file holds the image only when all of it
/// matches; its name says nothing.
@immutable
class SessionAudioIdentity {
  /// Creates a [SessionAudioIdentity].
  const new({
    required this.audioId,
    required this.frames,
    required this.sampleRate,
    required this.channels,
    this.encoding = float32,
  });

  /// The identity in [json], or `null` when it holds none that is whole. A
  /// malformed one never stops a session from opening: its image is then
  /// unverified, as one saved before identities is.
  static SessionAudioIdentity? tryParse(Object? json) => switch (json) {
    {
      'audioId': final String audioId,
      'frames': final int frames,
      'sampleRate': final int sampleRate,
      'channels': final int channels,
      'encoding': final String encoding,
    }
        when _audioIdPattern.hasMatch(audioId) && frames > 0 && channels > 0 =>
      SessionAudioIdentity(
        audioId: audioId,
        frames: frames,
        sampleRate: sampleRate,
        channels: channels,
        encoding: encoding,
      ),
    _ => null,
  };

  static final RegExp _audioIdPattern = RegExp(r'^sha256:[0-9a-f]{64}$');

  /// The one [encoding] a save writes: little-endian IEEE float32.
  static const String float32 = 'f32';

  /// `sha256:` and the SHA-256 of the WAV's `data` bytes, in lower-case hex.
  final String audioId;

  /// Frames in the image.
  final int frames;

  /// The rate the image was recorded at, in Hz.
  final int sampleRate;

  /// Interleaved channels: 1 for a take, 2 for its heard image.
  final int channels;

  /// How a sample is stored.
  final String encoding;

  /// Serializes this identity to a JSON map.
  Map<String, dynamic> toJson() => {
    'audioId': audioId,
    'frames': frames,
    'sampleRate': sampleRate,
    'channels': channels,
    'encoding': encoding,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionAudioIdentity &&
          runtimeType == other.runtimeType &&
          audioId == other.audioId &&
          frames == other.frames &&
          sampleRate == other.sampleRate &&
          channels == other.channels &&
          encoding == other.encoding;

  @override
  int get hashCode =>
      Object.hash(audioId, frames, sampleRate, channels, encoding);
}

/// One captured audio buffer within a [SessionLane]: a single overdub layer,
/// stored as the WAV [file] in the session bundle. The audio itself lives in
/// the referenced file, not in this manifest.
///
/// A track's schema-v3 lanes carry an ordered list of these. Part 1 writes
/// exactly one per lane (the live buffer); the undo/redo layers are a later
/// revision, at which point a lane holds several.
@immutable
class SessionLayer {
  /// Creates a [SessionLayer].
  const new({
    required this.file,
    this.identity,
    this.heard,
    this.heardIdentity,
    this.lengthFrames,
  });

  /// Projects a [SessionLayer] from a decoded JSON map.
  factory fromJson(Map<String, dynamic> json) => SessionLayer(
    file: json['file'] as String,
    identity: SessionAudioIdentity.tryParse(json),
    heard: json['heard'] as String?,
    heardIdentity: SessionAudioIdentity.tryParse(json['heardAudio']),
    lengthFrames: (json['lengthFrames'] as num?)?.toInt(),
  );

  /// Filename of this layer's WAV within the session bundle.
  final String file;

  /// What [file] must hold, or `null` when the layer is unverified: saved
  /// before identities were (SEG-58), so no copy of it can be checked.
  final SessionAudioIdentity? identity;

  /// Filename of this layer's heard image (schema v19, #1713): the input
  /// chain's output recorded with the take, a stereo 32-bit float WAV frame
  /// for frame as long as [file]. `null` when the image has none (a take
  /// recorded dry, or saved before v19), which then plays [file] through
  /// its lane's chain.
  final String? heard;

  /// What [heard] must hold; `null` without one, or when it is unverified.
  final SessionAudioIdentity? heardIdentity;

  /// How long the layer is at [Session.sampleRate], when it was recorded at
  /// another rate (schema v34, SEG-288). [identity] then has the rate and the
  /// frames that were recorded, and [heardIdentity] the same. `null` for a
  /// layer of the session's own rate, which is as long as its recording.
  final int? lengthFrames;

  /// Serializes this layer to a JSON map.
  Map<String, dynamic> toJson() => {
    'file': file,
    ...?identity?.toJson(),
    'heard': ?heard,
    'heardAudio': ?heardIdentity?.toJson(),
    'lengthFrames': ?lengthFrames,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionLayer &&
          runtimeType == other.runtimeType &&
          file == other.file &&
          identity == other.identity &&
          heard == other.heard &&
          heardIdentity == other.heardIdentity &&
          lengthFrames == other.lengthFrames;

  @override
  int get hashCode =>
      Object.hash(file, identity, heard, heardIdentity, lengthFrames);
}

/// One lane of a [SessionTrack] (schema v3): its mix/routing plus the ordered
/// audio [layers]. A lane records one input into its own mono buffer, so a
/// track persists one of these per active lane.
///
/// [history] is the track's audio history (schema v12, #1164): the
/// [undoCount] undo entries oldest first, then the [redoCount] redo entries
/// newest-adjacent first, each with its kind and, for a length edit (schema
/// v14, #1168), its playhead map. [layers] holds the images they name
/// oldest→newest: one per undo entry, the live buffer at `layers[liveIndex]`
/// (== [undoCount]), then one per redo entry except a Peel marker, which
/// holds no image ([TrackHistory.imageCount]). A length edit's images differ
/// in length from the live one (`TrackHistory.lengthMalformation`).
@immutable
class SessionLane {
  /// Creates a [SessionLane].
  const new({
    required this.lane,
    required this.volume,
    required this.muted,
    required this.outputMask,
    required this.inputChannel,
    required this.layers,
    required this.history,
    this.pan = 0,
    this.balance = 1,
    this.recordedInput = -1,
  });

  /// Projects a [SessionLane] from a decoded JSON map. The stored
  /// `redoCount` is derived on write and cross-checked by
  /// [SessionTrack.fromJson].
  factory fromJson(Map<String, dynamic> json) => SessionLane(
    lane: (json['lane'] as num).toInt(),
    volume: (json['volume'] as num).toDouble(),
    muted: json['muted'] as bool,
    outputMask: (json['outputMask'] as num).toInt(),
    inputChannel: (json['inputChannel'] as num).toInt(),
    layers: [
      for (final l in json['layers'] as List<dynamic>)
        SessionLayer.fromJson(l as Map<String, dynamic>),
    ],
    pan: (json['pan'] as num?)?.toDouble() ?? 0,
    balance: (json['balance'] as num?)?.toDouble() ?? 1,
    recordedInput: (json['recordedInput'] as num).toInt(),
    history: TrackHistory(
      _readHistory(json['history']),
      undoCount: (json['undoCount'] as num).toInt(),
    ),
  );

  /// Lane index within the track.
  final int lane;

  /// The lane's LEVEL in `0..LE_MAX_GAIN` (2.0, +6.02 dB headroom above
  /// unity): the looper repository's intent, not the gain the engine holds
  /// (that is the level times [balance]). Captured from the repository's
  /// projection when the save hands it in; a capture without one (an export)
  /// falls back to the engine's gain with a [balance] of `1`, which plays the
  /// same.
  final double volume;

  /// Whether the lane is muted.
  final bool muted;

  /// Bitmask of output channels this lane plays to (bit c => output c).
  final int outputMask;

  /// Hardware input channel this lane records (`-1` = none): the setting
  /// for the next take.
  final int inputChannel;

  /// The hardware input the lane's take was captured from (schema v18),
  /// `-1` when unknown. Fixed when the take starts, so changing
  /// [inputChannel] afterwards never renames the take. A session saved
  /// before the field existed takes its [inputChannel] on conversion.
  final int recordedInput;

  /// The lane's recorded image (slice 3), `-1` (left) .. `1` (right): where
  /// its input sat when the take was recorded, without the track's own pan
  /// ([Session.trackPans]), which the looper repository lands on top on
  /// load. Read from the repository's projection (`Lane.imagePan`), never
  /// from the engine, which only holds the sum. Written only when off
  /// centre; omitted at the current-schema default of `0`.
  final double pan;

  /// The gain the input pair's balance gave this lane's side when the take
  /// was recorded, `0..1` (`1` for a mono input; slice 3). The engine plays
  /// the lane at [volume] times this, and the mixdown does the same. Written
  /// only when below unity; omitted at the current-schema default of `1`.
  final double balance;

  /// The lane's audio images, oldest undo → live → newest redo.
  final List<SessionLayer> layers;

  /// The track's audio history in image-ordinal order: [undoCount] undo
  /// entries, then [redoCount] redo entries. Every lane of a track carries the
  /// same history; a lane with no history is [TrackHistory.none].
  final TrackHistory history;

  /// Number of leading [history] entries (and [layers]) on the undo side,
  /// below the live buffer.
  int get undoCount => history.undoCount;

  /// Number of trailing [history] entries on the redo side, above the live
  /// buffer.
  int get redoCount => history.redoCount;

  /// Maximum layers a lane can hold, mirroring the engine's `LE_POOL_SLOTS`
  /// (one live buffer plus up to 255 undo/redo snapshots). A bundle claiming
  /// more is rejected on load.
  static const int maxLayers = TrackHistory.maxImages;

  /// Index into [layers] of the live (currently playing) buffer.
  int get liveIndex => undoCount;

  /// This lane with [layers] in place of its own, and [history] when given.
  SessionLane withLayers(List<SessionLayer> layers, {TrackHistory? history}) =>
      SessionLane(
        lane: lane,
        volume: volume,
        muted: muted,
        outputMask: outputMask,
        inputChannel: inputChannel,
        layers: layers,
        history: history ?? this.history,
        pan: pan,
        balance: balance,
        recordedInput: recordedInput,
      );

  /// Serializes this lane to a JSON map.
  Map<String, dynamic> toJson() => {
    'lane': lane,
    'volume': volume,
    'muted': muted,
    'outputMask': outputMask,
    'inputChannel': inputChannel,
    'recordedInput': recordedInput,
    'layers': [for (final l in layers) l.toJson()],
    if (pan != 0) 'pan': pan,
    if (balance != 1) 'balance': balance,
    'history': [
      for (final e in history.entries)
        {
          'kind': e.kind.name,
          'skipped': e.skipped,
          if (e.kind == HistoryKind.length || e.start != 0) 'start': e.start,
        },
    ],
    'undoCount': undoCount,
    'redoCount': redoCount,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionLane &&
          runtimeType == other.runtimeType &&
          lane == other.lane &&
          volume == other.volume &&
          muted == other.muted &&
          outputMask == other.outputMask &&
          inputChannel == other.inputChannel &&
          recordedInput == other.recordedInput &&
          pan == other.pan &&
          balance == other.balance &&
          history == other.history &&
          _listEquals(layers, other.layers);

  @override
  int get hashCode => Object.hash(
    lane,
    volume,
    muted,
    outputMask,
    inputChannel,
    recordedInput,
    pan,
    balance,
    history,
    Object.hashAll(layers),
  );
}

/// One track's persisted settings within a [Session]: its length and its
/// [lanes] (schema v3). The audio lives in the lanes' layer WAV files, not in
/// this manifest.
@immutable
class SessionTrack {
  /// Creates a [SessionTrack].
  const new({
    required this.channel,
    required this.multiple,
    required this.lengthFrames,
    required this.fadeAmount,
    required this.reversed,
    required this.lanes,
    this.spanFrames = 0,
    this.anchorLap = 0,
    this.transposeSemitones = 0,
  });

  /// Projects a [SessionTrack] from a current-schema JSON map.
  factory fromJson(Map<String, dynamic> json) {
    final amount = json['fadeAmount'];
    if (amount is! num || !amount.isFinite || amount < 0 || amount > 1) {
      throw const FormatException('invalid track Fade amount');
    }
    final reversed = json['reversed'];
    if (reversed is! bool) {
      throw const FormatException('invalid track playback direction');
    }
    final channel = (json['channel'] as num).toInt();
    final lanes = <SessionLane>[];
    for (final raw in json['lanes'] as List<dynamic>) {
      final laneJson = raw as Map<String, dynamic>;
      final lane = SessionLane.fromJson(laneJson);
      _checkHistory(
        channel,
        lane,
        storedRedoCount: (laneJson['redoCount'] as num).toInt(),
      );
      lanes.add(lane);
    }
    for (final lane in lanes) {
      if (lane.history != lanes.first.history) {
        throw SessionCorruptLayers(
          channel: channel,
          lane: lane.lane,
          reason: 'history differs from lane ${lanes.first.lane}',
        );
      }
    }
    final span = json['spanFrames'];
    if (span is! int || span < 0) {
      throw const FormatException('invalid track span');
    }
    final multiple = (json['multiple'] as num).toInt();
    final anchor = json['anchorLap'];
    if (anchor is! int || anchor < 0 || anchor >= math.max(multiple, 1)) {
      throw const FormatException('invalid track anchor lap');
    }
    final transpose = json['transposeSemitones'];
    if (transpose is! int || transpose < -12 || transpose > 12) {
      throw const FormatException('invalid track Transpose');
    }
    return SessionTrack(
      channel: channel,
      multiple: multiple,
      lengthFrames: (json['lengthFrames'] as num).toInt(),
      fadeAmount: amount.toDouble(),
      reversed: reversed,
      lanes: lanes,
      spanFrames: span,
      anchorLap: anchor,
      transposeSemitones: transpose,
    );
  }

  /// Track channel index.
  final int channel;

  /// Track length in whole base loops (`>= 1`); `1` for a Sync division.
  final int multiple;

  /// Captured length in frames: [multiple] × the base length, or base/2 for
  /// a Sync division (#1168). Informational: recall takes each image's
  /// length from its WAV.
  final int lengthFrames;

  /// Captured Fade coefficient, recalled as a stationary amount.
  final double fadeAmount;

  /// Whether the track plays reversed (#1162). Recalled before the stopped
  /// commit, so Play starts at the reversed lap start.
  final bool reversed;

  /// The track's lanes, each with its own mix/routing and audio layers.
  final List<SessionLane> lanes;

  /// The master length the take was laid down against when that is not
  /// [Session.recordedLengthFrames] (#1179, schema 16): a take recorded
  /// after a retime. 0 for a take on the recorded master. Recalled through
  /// the engine's import span, so the take reads at its own ratio.
  final int spanFrames;

  /// The lap the take was played on (#854, schema 17): the master lap,
  /// counted from the rig's lap 0 and reduced modulo [multiple], that the
  /// take's first lap plays on. Recalled through the engine's import anchor,
  /// so a take of several base loops plays where it was played against the
  /// others rather than from lap 0.
  final int anchorLap;

  /// The pitch the player set, -12 to 12 semitones (Transpose, #1179, schema
  /// 26), kept while [Session.transposeBypass] is on. Recalled before the
  /// stopped commit, like [reversed].
  final int transposeSemitones;

  /// This track with [lanes] in place of its own.
  SessionTrack withLanes(List<SessionLane> lanes) => SessionTrack(
    channel: channel,
    multiple: multiple,
    lengthFrames: lengthFrames,
    fadeAmount: fadeAmount,
    reversed: reversed,
    transposeSemitones: transposeSemitones,
    lanes: lanes,
    spanFrames: spanFrames,
    anchorLap: anchorLap,
  );

  /// Serializes this track to a JSON map.
  Map<String, dynamic> toJson() => {
    'channel': channel,
    'multiple': multiple,
    'lengthFrames': lengthFrames,
    'fadeAmount': fadeAmount,
    'reversed': reversed,
    'spanFrames': spanFrames,
    'anchorLap': anchorLap,
    'lanes': [for (final l in lanes) l.toJson()],
    'transposeSemitones': transposeSemitones,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionTrack &&
          runtimeType == other.runtimeType &&
          channel == other.channel &&
          multiple == other.multiple &&
          lengthFrames == other.lengthFrames &&
          fadeAmount == other.fadeAmount &&
          reversed == other.reversed &&
          spanFrames == other.spanFrames &&
          anchorLap == other.anchorLap &&
          transposeSemitones == other.transposeSemitones &&
          _listEquals(lanes, other.lanes);

  @override
  int get hashCode => Object.hash(
    channel,
    multiple,
    lengthFrames,
    fadeAmount,
    reversed,
    spanFrames,
    anchorLap,
    transposeSemitones,
    Object.hashAll(lanes),
  );
}

/// One lane's Loop-stage effect chain within a [Session].
///
/// The chain is stored as the opaque [encoded] string the looper domain
/// produces — the same wire format settings persist — so this data package
/// never depends on the effect model. The string is the looper domain's chain
/// envelope (`encodeFxChain`: entries, enable flags, and inheritance).
/// Chains exist independently of audio, so a [channel]/[lane] here may not
/// match any [SessionTrack].
@immutable
class SessionLaneChain {
  /// Creates a [SessionLaneChain].
  const new({required this.channel, required this.lane, required this.encoded});

  /// Projects a [SessionLaneChain] from a decoded JSON map.
  factory fromJson(Map<String, dynamic> json) => SessionLaneChain(
    channel: (json['channel'] as num).toInt(),
    lane: (json['lane'] as num).toInt(),
    encoded: json['encoded'] as String,
  );

  /// Track channel this chain belongs to.
  final int channel;

  /// Lane index within the track.
  final int lane;

  /// The chain as an opaque `encodeTrackEffects` string.
  final String encoded;

  /// Serializes this chain to a JSON map.
  Map<String, dynamic> toJson() => {
    'channel': channel,
    'lane': lane,
    'encoded': encoded,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionLaneChain &&
          runtimeType == other.runtimeType &&
          channel == other.channel &&
          lane == other.lane &&
          encoded == other.encoded;

  @override
  int get hashCode => Object.hash(channel, lane, encoded);
}

/// One track's Track-stage (stereo bus) effect chain within a [Session]
/// (schema v5).
///
/// The Track stage sits downstream of a track's lanes, so — unlike a
/// [SessionLaneChain] — one of these exists per track channel, with no lane
/// coordinate. Stored as the same opaque [encoded] envelope string (see
/// [SessionLaneChain]), so this data package still never depends on the effect
/// model. Chains exist independently of audio, so a [channel] here may not
/// match any [SessionTrack].
@immutable
class SessionTrackChain {
  /// Creates a [SessionTrackChain].
  const new({required this.channel, required this.encoded});

  /// Projects a [SessionTrackChain] from a decoded JSON map.
  factory fromJson(Map<String, dynamic> json) => SessionTrackChain(
    channel: (json['channel'] as num).toInt(),
    encoded: json['encoded'] as String,
  );

  /// Track channel whose stereo bus this chain sits on.
  final int channel;

  /// The chain as an opaque chain-envelope string.
  final String encoded;

  /// Serializes this chain to a JSON map.
  Map<String, dynamic> toJson() => {'channel': channel, 'encoded': encoded};

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionTrackChain &&
          runtimeType == other.runtimeType &&
          channel == other.channel &&
          encoded == other.encoded;

  @override
  int get hashCode => Object.hash(channel, encoded);
}

/// One output destination's post-sum effect chain within a [Session] (schema
/// v9): the destination [bus] and its [encoded] chain envelope.
@immutable
class SessionOutputChain {
  /// Creates a [SessionOutputChain].
  const new({required this.bus, required this.encoded});

  /// Projects a [SessionOutputChain] from a decoded JSON map.
  factory fromJson(Map<String, dynamic> json) {
    final bus = json['bus'];
    if (bus is! int || bus < 0 || bus >= 16) {
      throw const FormatException('invalid output chain destination');
    }
    return SessionOutputChain(bus: bus, encoded: json['encoded'] as String);
  }

  /// The output destination this chain sits after.
  final int bus;

  /// The chain as an opaque chain-envelope string.
  final String encoded;

  /// Serializes this chain to a JSON map.
  Map<String, dynamic> toJson() => {'bus': bus, 'encoded': encoded};

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionOutputChain &&
          runtimeType == other.runtimeType &&
          bus == other.bus &&
          encoded == other.encoded;

  @override
  int get hashCode => Object.hash(bus, encoded);
}

/// One hardware input's live-monitor configuration within a [Session]:
/// routing / mix plus the monitor's [encoded] effect chain.
@immutable
class SessionMonitor {
  /// Creates a [SessionMonitor].
  const new({
    required this.input,
    required this.mode,
    required this.outputMask,
    required this.volume,
    required this.muted,
    required this.encoded,
  });

  /// Projects a [SessionMonitor] from a decoded JSON map.
  factory fromJson(Map<String, dynamic> json) {
    final mode = json['mode'];
    if (mode != 'off' && mode != 'on' && mode != 'auto') {
      throw const FormatException('invalid session monitor mode');
    }
    final volume = (json['volume'] as num).toDouble();
    if (!volume.isFinite || volume < 0 || volume > 1) {
      throw const FormatException('invalid session monitor volume');
    }
    return SessionMonitor(
      input: (json['input'] as num).toInt(),
      mode: mode as String,
      outputMask: (json['outputMask'] as num).toInt(),
      volume: volume,
      muted: json['muted'] as bool,
      encoded: json['encoded'] as String,
    );
  }

  /// Hardware input index.
  final int input;

  /// Bitmask of output channels the monitor plays to.
  final int outputMask;

  /// Monitor output gain from silence to unity (0–100%).
  final double volume;

  /// Whether the monitor is muted.
  final bool muted;

  /// The monitor chain as an opaque `encodeTrackEffects` string.
  final String encoded;

  /// The monitor's gate as its own name: `off`, `on`, or `auto`.
  ///
  /// A NAME, not the looper domain's enum: this package does not know that
  /// domain and must not learn it to carry one field. The app maps it, the
  /// same way the settings keys already store a mode by name.
  ///
  final String mode;

  /// Serializes this monitor to a JSON map.
  ///
  /// No pan: a monitor's pan is derived from [Session.inputPans] on load
  /// (a pair member sits hard on its side, a mono input follows its pan),
  /// so a written copy would never be read back.
  Map<String, dynamic> toJson() => {
    'input': input,
    'mode': mode,
    'outputMask': outputMask,
    'volume': volume,
    'muted': muted,
    'encoded': encoded,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionMonitor &&
          runtimeType == other.runtimeType &&
          input == other.input &&
          outputMask == other.outputMask &&
          volume == other.volume &&
          muted == other.muted &&
          encoded == other.encoded &&
          mode == other.mode;

  @override
  int get hashCode =>
      Object.hash(input, outputMask, volume, muted, encoded, mode);
}

/// The output setup a session persists (slice 3b): every output
/// destination's level, mute, Stereo/Mono and balance, each map keyed by
/// the destination (bus, one per stereo pair of outputs) and holding only
/// the destinations off that fact's default (unity, unmuted, Stereo,
/// centre), so an untouched rig serializes to nothing.
///
/// Plain maps rather than the looper domain's `OutputSetup`: this package
/// does not know that domain (the same rule the chain strings follow). The
/// app maps between the two. Serialized as `{"level": {"1": 0.5}, "muted":
/// {"0": true}, "mono": {"1": true}, "balance": {"0": -0.2}}` with each
/// empty map left out and the whole object omitted from the manifest when
/// all four are empty; absence in the current schema reads as the default.
@immutable
class SessionOutputSetup {
  /// Creates a [SessionOutputSetup].
  const new({
    this.level = const {},
    this.muted = const {},
    this.mono = const {},
    this.balance = const {},
  });

  /// Projects a [SessionOutputSetup] from a current-schema JSON map.
  factory fromJson(Map<String, dynamic>? json) {
    if (json == null) return const SessionOutputSetup();
    if (json.keys.any(
      (key) =>
          key != 'level' && key != 'muted' && key != 'mono' && key != 'balance',
    )) {
      throw const FormatException('invalid output setup field');
    }
    double number(Object? raw) {
      if (raw is! num) throw const FormatException('invalid output number');
      return raw.toDouble();
    }

    bool flag(Object? raw) {
      if (raw is! bool) throw const FormatException('invalid output flag');
      return raw;
    }

    final result = SessionOutputSetup(
      level: _channelMapFromJson(json['level'], number),
      muted: _channelMapFromJson(json['muted'], flag),
      mono: _channelMapFromJson(json['mono'], flag),
      balance: _channelMapFromJson(json['balance'], number),
    );
    if (!result.isValid) throw const FormatException('invalid output setup');
    return result;
  }

  /// Level per destination, `0..1`.
  final Map<int, double> level;

  /// The muted destinations (`true`).
  final Map<int, bool> muted;

  /// The destinations in Mono (`true`).
  final Map<int, bool> mono;

  /// Balance per destination, `-1` (left) .. `1` (right).
  final Map<int, double> balance;

  /// Whether every map is empty (the whole object is then left out of the
  /// manifest).
  bool get isEmpty =>
      level.isEmpty && muted.isEmpty && mono.isEmpty && balance.isEmpty;

  /// Strict current-schema shape and ranges; the engine accepts 16 buses.
  bool get isValid {
    bool channels(Iterable<int> keys) =>
        keys.every((key) => key >= 0 && key < 16);
    bool numbers(Map<int, double> values, double min, double max) =>
        channels(values.keys) &&
        values.values.every(
          (value) => value.isFinite && value >= min && value <= max,
        );
    return numbers(level, 0, 1) &&
        numbers(balance, -1, 1) &&
        channels(muted.keys) &&
        muted.values.every((value) => value) &&
        channels(mono.keys) &&
        mono.values.every((value) => value);
  }

  /// Serializes this setup to a JSON map, each empty map left out.
  Map<String, dynamic> toJson() {
    if (!isValid) throw const FormatException('invalid output setup');
    return {
      if (level.isNotEmpty) 'level': _channelMapToJson(level),
      if (muted.isNotEmpty) 'muted': _channelMapToJson(muted),
      if (mono.isNotEmpty) 'mono': _channelMapToJson(mono),
      if (balance.isNotEmpty) 'balance': _channelMapToJson(balance),
    };
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionOutputSetup &&
          runtimeType == other.runtimeType &&
          _mapEquals(level, other.level) &&
          _mapEquals(muted, other.muted) &&
          _mapEquals(mono, other.mono) &&
          _mapEquals(balance, other.balance);

  @override
  int get hashCode => Object.hash(
    _mapHash(level),
    _mapHash(muted),
    _mapHash(mono),
    _mapHash(balance),
  );
}

/// One prepared backing file as a session names it (#1200 plan D9): the
/// managed asset's content identity, `sha256:<64 hex>`, and its display name,
/// so an item whose file is gone can still be named. Never matched by name.
@immutable
class SessionBackingItem {
  /// Creates a [SessionBackingItem].
  const new({required this.digest, required this.name});

  /// Reads exactly `{"digest", "name"}`; anything else is refused.
  factory fromJson(Object? json) {
    if (json is! Map<String, dynamic> ||
        json.length != 2 ||
        json['digest'] is! String ||
        json['name'] is! String) {
      throw const FormatException('invalid backing item');
    }
    final item = SessionBackingItem(
      digest: json['digest'] as String,
      name: json['name'] as String,
    );
    if (!item.isValid) throw const FormatException('invalid backing item');
    return item;
  }

  /// The asset's full SHA-256, `sha256:<64 lower-case hex>`.
  final String digest;

  /// The file's display name.
  final String name;

  static final RegExp _digest = RegExp(r'^sha256:[0-9a-f]{64}$');

  /// A well-formed digest and a non-blank name.
  bool get isValid => _digest.hasMatch(digest) && name.trim().isNotEmpty;

  /// Serializes this item.
  Map<String, dynamic> toJson() => {'digest': digest, 'name': name};

  @override
  bool operator ==(Object other) =>
      other is SessionBackingItem &&
      other.digest == digest &&
      other.name == name;

  @override
  int get hashCode => Object.hash(digest, name);
}

/// The backing player's setup a session owns (#1200 plan D9, schema 15): the
/// prepared order, the loaded item, `At end`, and the backing's level, pan
/// and output channels. The files themselves are the appliance's. Playback
/// is never saved: a recalled backing is loaded stopped at 0.
///
/// Always written, every key present; the current schema refuses a manifest
/// without it.
@immutable
class SessionBacking {
  /// Creates a [SessionBacking]; the defaults are an empty, silent player.
  const new({
    this.prepared = const [],
    this.loaded,
    this.endMode = BackingEnd.stop,
    this.level = 1,
    this.pan = 0,
    this.outputMask = 0,
  });

  /// Reads the current schema's block strictly: exactly the six keys, a
  /// prepared list without repeated digests, and every value in range.
  factory fromJson(Object? json) {
    const keys = {
      'prepared',
      'loaded',
      'endMode',
      'level',
      'pan',
      'outputMask',
    };
    if (json is! Map<String, dynamic> ||
        json.length != keys.length ||
        !json.keys.every(keys.contains)) {
      throw const FormatException('invalid backing setup');
    }
    final prepared = json['prepared'];
    final level = json['level'];
    final pan = json['pan'];
    final mask = json['outputMask'];
    if (prepared is! List || level is! num || pan is! num || mask is! int) {
      throw const FormatException('invalid backing setup');
    }
    final loaded = json['loaded'];
    final backing = SessionBacking(
      prepared: List.unmodifiable(prepared.map(SessionBackingItem.fromJson)),
      loaded: loaded == null ? null : SessionBackingItem.fromJson(loaded),
      endMode: _readEnum(json['endMode'], BackingEnd.values),
      level: level.toDouble(),
      pan: pan.toDouble(),
      outputMask: mask,
    );
    if (!backing.isValid) throw const FormatException('invalid backing setup');
    return backing;
  }

  /// The prepared order.
  final List<SessionBackingItem> prepared;

  /// The item the player held, or null. It need not be prepared: Remove from
  /// prepared keeps the playing file.
  final SessionBackingItem? loaded;

  /// What happens at the loaded file's end.
  final BackingEnd endMode;

  /// Backing gain, `0..2`.
  final double level;

  /// Backing balance, `-1..1`.
  final double pan;

  /// The output channels the backing sounds on; 0 is none.
  final int outputMask;

  /// Unique prepared digests, valid items and values in range.
  bool get isValid =>
      prepared.every((item) => item.isValid) &&
      prepared.map((item) => item.digest).toSet().length == prepared.length &&
      (loaded?.isValid ?? true) &&
      level.isFinite &&
      level >= 0 &&
      level <= 2 &&
      pan.isFinite &&
      pan >= -1 &&
      pan <= 1 &&
      outputMask >= 0 &&
      outputMask <= 0xffffffff;

  /// Serializes the block, every key present.
  Map<String, dynamic> toJson() {
    if (!isValid) throw const FormatException('invalid backing setup');
    return {
      'prepared': [for (final item in prepared) item.toJson()],
      'loaded': loaded?.toJson(),
      'endMode': endMode.name,
      'level': level,
      'pan': pan,
      'outputMask': outputMask,
    };
  }

  @override
  bool operator ==(Object other) =>
      other is SessionBacking &&
      _listEquals(prepared, other.prepared) &&
      loaded == other.loaded &&
      endMode == other.endMode &&
      level == other.level &&
      pan == other.pan &&
      outputMask == other.outputMask;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(prepared),
    loaded,
    endMode,
    level,
    pan,
    outputMask,
  );
}

/// A saved Segno session, paired with per-lane, per-layer WAV files in a
/// `.segno` bundle directory. Only the current schema 15 is accepted; older
/// ones convert first.
///
/// Track settings are session-level maps, independent of audio entries.
/// Missing entries inherit the session default; explicit values, including
/// Loop (`false`) and values equal to the default, remain explicit.
/// Mixer gain and pan live in [trackLevels] and [trackPans], so an empty track
/// keeps both choices. Input pans live in [inputPans]; recording trims and
/// stereo pairs are the console's and are not here.
/// [trackChains] and [outputChains] are the bus stages; [monitors] and
/// [laneChains] are the input and loop stages. Their chain strings use the
/// current chain envelope.
@immutable
class Session {
  /// Creates a [Session].
  const new({
    required this.sampleRate,
    required this.channels,
    required this.baseLengthFrames,
    required this.tracks,
    this.name,
    this.laneChains = const [],
    this.monitors = const [],
    this.trackChains = const [],
    this.outputChains = const [],
    this.allTracksChain = '',
    this.tempoBpm = 0,
    this.tempoSource = TempoSource.none,
    this.tsNum = 4,
    this.tsDen = 4,
    this.quantizeDiv = GridDivision.off,
    this.loopBars = 0,
    int? loopBeats,
    this.recordTiming = RecordTiming.immediately,
    this.overdubDecay = 0,
    this.clickMode = ClickMode.off,
    this.clickOutputMask = 0,
    this.clickVolume = 1,
    this.countInBars = 0,
    this.looperMode = LooperMode.multi,
    this.primaryTrack = -1,
    this.rhythmTracks = const {0},
    this.defaultOneShot = false,
    this.defaultLengthPresetBars = 0,
    this.defaultFadeDurationMs = 4000,
    this.trackFadeDurationOverrides = const {},
    this.defaultFadePasses = 1,
    this.trackFadePassOverrides = const {},
    this.trackRecordTimingOverrides = const {},
    this.trackOverdubDecayOverrides = const {},
    this.trackOneShotOverrides = const {},
    this.trackLengthPresetOverrides = const {},
    this.trackLevels = const {},
    this.trackPans = const {},
    this.laneInputs = const {},
    this.laneOutputs = const {},
    this.laneCounts = const {},
    this.syncTempo = true,
    this.recDub = false,
    this.autoRecord = false,
    this.inputPans = const {},
    this.outputSetup = const SessionOutputSetup(),
    this.backing = const SessionBacking(),
    this.clickPan = 0,
    this.recordedTempoBpm = 0,
    this.recordedLengthFrames = 0,
    this.defaultFollowTempo = true,
    this.trackFollowTempoOverrides = const {},
    this.defaultPitchMode = PitchMode.unchanged,
    this.trackPitchModeOverrides = const {},
    this.defaultLoopQuantize = LoopQuantize.off,
    this.trackLoopQuantizeOverrides = const {},
    this.trackMonitorThrough = const {},
    this.speed = SpeedFactor.normal,
    this.transposeBypass = false,
    this.loopQuantizeBypass = false,
    this.instruments = const SessionInstruments(),
    this.trackNames = const {},
  }) : loopBeats = loopBeats ?? loopBars * tsNum;

  /// Projects a [Session] from a decoded JSON map.
  ///
  /// Requires the current integer schema version. Current-schema defaults
  /// omitted by [toJson] still read as their declared defaults.
  factory fromJson(Map<String, dynamic> json) {
    final version = json['version'];
    if (version is! int) {
      throw const FormatException('session version must be an integer');
    }
    if (version != formatVersion) {
      throw SessionUnsupportedVersion(
        version: version,
        supported: formatVersion,
      );
    }
    final recorded = _readRecorded(
      json['recordedTempoBpm'],
      json['recordedLengthFrames'],
    );
    return Session(
      name: _readName(json['name']),
      sampleRate: (json['sampleRate'] as num).toInt(),
      channels: (json['channels'] as num).toInt(),
      baseLengthFrames: (json['baseLengthFrames'] as num).toInt(),
      tracks: [
        for (final t in json['tracks'] as List<dynamic>)
          SessionTrack.fromJson(t as Map<String, dynamic>),
      ],
      laneChains: [
        for (final c in json['laneChains'] as List<dynamic>)
          SessionLaneChain.fromJson(c as Map<String, dynamic>),
      ],
      monitors: [
        for (final m in json['monitors'] as List<dynamic>)
          SessionMonitor.fromJson(m as Map<String, dynamic>),
      ],
      trackChains: [
        for (final c in json['trackChains'] as List<dynamic>)
          SessionTrackChain.fromJson(c as Map<String, dynamic>),
      ],
      outputChains: _readOutputChains(json['outputChains']),
      allTracksChain: json['allTracksChain'] as String,
      tempoBpm: (json['tempoBpm'] as num).toDouble(),
      tempoSource: _readEnum(json['tempoSource'], TempoSource.values),
      tsNum: (json['tsNum'] as num).toInt(),
      tsDen: (json['tsDen'] as num).toInt(),
      quantizeDiv: _readEnum(json['quantizeDiv'], GridDivision.values),
      loopBars: (json['loopBars'] as num).toInt(),
      loopBeats: (json['loopBeats'] as num).toInt(),
      recordTiming: _readEnum(json['recordTiming'], RecordTiming.values),
      overdubDecay: (json['overdubDecay'] as num).toInt(),
      clickMode: _readEnum(json['clickMode'], ClickMode.values),
      clickOutputMask: (json['clickOutputMask'] as num).toInt(),
      clickVolume: (json['clickVolume'] as num).toDouble(),
      countInBars: _readCountIn(json['countInBars']),
      looperMode: _readEnum(json['looperMode'], LooperMode.values),
      primaryTrack: (json['primaryTrack'] as num).toInt(),
      rhythmTracks: {
        for (final channel in json['rhythmTracks'] as List<dynamic>)
          (channel as num).toInt(),
      },
      defaultFadeDurationMs: _fadeDuration(json['defaultFadeDurationMs']),
      trackFadeDurationOverrides: _fadeOverrides(
        json['trackFadeDurationOverrides'],
        _fadeDuration,
      ),
      defaultFadePasses: _fadePasses(json['defaultFadePasses']),
      trackFadePassOverrides: _fadeOverrides(
        json['trackFadePassOverrides'],
        _fadePasses,
      ),
      defaultOneShot: json['defaultOneShot'] as bool,
      defaultLengthPresetBars: (json['defaultLengthPresetBars'] as num).toInt(),
      trackRecordTimingOverrides: _readTrackOverrides(
        json['trackRecordTimingOverrides'] as Map<String, dynamic>,
        (value) => RecordTiming.values.byName(value! as String),
      ),
      trackOverdubDecayOverrides: _readTrackOverrides(
        json['trackOverdubDecayOverrides'] as Map<String, dynamic>,
        (value) => (value! as num).toInt(),
      ),
      trackOneShotOverrides: _readTrackOverrides(
        json['trackOneShotOverrides'] as Map<String, dynamic>,
        (value) => value! as bool,
      ),
      trackLengthPresetOverrides: _readTrackOverrides(
        json['trackLengthPresetOverrides'] as Map<String, dynamic>,
        (value) => (value! as num).toInt(),
      ),
      trackPans: _readTrackOverrides(
        json['trackPans'],
        (value) => (value! as num).toDouble(),
      ),
      trackLevels: _readTrackLevels(json['trackLevels']),
      // Any source (#1197): a device channel or an instrument slot.
      laneInputs: _laneMapFromJson(
        json['laneInputs'],
        min: -1,
        max: kMaxSources - 1,
      ),
      laneOutputs: _laneMapFromJson(
        json['laneOutputs'],
        min: 0,
        max: 0xffffffff,
      ),
      laneCounts: _routingCountsFromJson(json['laneCounts']),
      syncTempo: json['syncTempo'] as bool,
      recDub: json['recDub'] as bool,
      autoRecord: json['autoRecord'] as bool,
      inputPans: _channelMapFromJson(
        (json['inputSetup'] as Map<String, dynamic>?)?['pan'],
        (raw) => (raw! as num).toDouble(),
      ),
      outputSetup: SessionOutputSetup.fromJson(
        json['outputSetup'] as Map<String, dynamic>?,
      ),
      backing: SessionBacking.fromJson(json['backing']),
      clickPan: _readClickPan(json['clickPan']),
      recordedTempoBpm: recorded.tempo,
      recordedLengthFrames: recorded.length,
      defaultFollowTempo: json['defaultFollowTempo'] as bool,
      trackFollowTempoOverrides: _readTrackOverrides(
        json['trackFollowTempoOverrides'] as Map<String, dynamic>,
        (value) => value! as bool,
      ),
      defaultPitchMode: _readEnum(json['defaultPitchMode'], PitchMode.values),
      trackPitchModeOverrides: _readTrackOverrides(
        json['trackPitchModeOverrides'] as Map<String, dynamic>,
        (value) => _readEnum(value, PitchMode.values),
      ),
      defaultLoopQuantize: _readLoopQuantize(json['defaultLoopQuantize']),
      trackLoopQuantizeOverrides: _readTrackOverrides(
        json['trackLoopQuantizeOverrides'] as Map<String, dynamic>,
        _readLoopQuantize,
      ),
      trackMonitorThrough: _readTrackOverrides(
        json['trackMonitorThrough'] as Map<String, dynamic>,
        (value) => _readEnum(value, MonitorThrough.values),
      ),
      speed: _readEnum(json['speed'], SpeedFactor.values),
      transposeBypass: json['transposeBypass'] as bool,
      loopQuantizeBypass: json['loopQuantizeBypass'] as bool,
      instruments: SessionInstruments.fromJson(json['instruments']),
      trackNames: _readTrackOverrides(
        json['trackNames'] as Map<String, dynamic>,
        (value) => value! as String,
      ),
    );
  }

  /// The current manifest schema stores per-track settings (including each
  /// track's playback direction since 13), all FX stages, since 14
  /// (#1168) length edits in a lane's history with their playhead maps
  /// (`start`) and the grid in beats (`loopBeats`), since 15 (#1200) the
  /// backing setup and the click's pan, and since 16 (#1179 Part 4b) the
  /// recorded tempo, each take's span and the Audio & tempo settings, and
  /// since 17 (#854) the lap each take was played on, and since 18 (#1678)
  /// the input each lane's take was captured from, and since 19 (#1713)
  /// each layer's heard image, and since 20 (#1197) the instruments, with
  /// lane routes and live monitors on their sources, and since 21 (SEG-109)
  /// an instrument may play a Live device's sound, and since 22 (#1197)
  /// the notes each instrument's buttons play. Since 23 (SEG-197) a session
  /// carries no pedal map: the console's map is the only one. Since 24
  /// (SEG-252) a session carries the names of its tracks. Since 25 (SEG-125)
  /// it carries when each track's effects are heard on the inputs it records.
  /// Since 26 (#1179) it carries its Speed, each track's Transpose and the
  /// Transpose bypass. Since 27 (SEG-203) it names Band's rhythm tracks.
  /// Since 28 (SEG-192) it carries the Fade times in loop passes beside those
  /// in seconds; which of the two is in use is the console's. Since 29
  /// (SEG-109) a Live device's sound keeps its wavetables, samples and
  /// effects. Since 30 (SEG-109) it keeps the chains and returns of a rack
  /// that plays several side by side, and its effects' samples. Since 31
  /// (SEG-306) it carries the Quantize settings and their bypass. Since 32
  /// (SEG-109) it keeps what a chain's notes pass before its instrument, and
  /// where that instrument's expression rests. Since 33 (SEG-308)
  /// an instrument says whether it is a layer. Since 34 (SEG-288) a layer may
  /// have been recorded at another rate than the session's.
  static const int formatVersion = 34;

  /// The manifest filename within a session bundle.
  static const String manifestName = 'session.json';

  /// The session's display name, or `null` for a bundle saved before names
  /// were metadata (the catalog then shows the bundle directory's name).
  ///
  /// Rename rewrites this field and nothing else: the directory is the
  /// session's identity and the audio files are never touched. Read leniently
  /// (a blank or non-string value reads as absent) and written only when set,
  /// so a manifest without it stays byte-for-byte what it was.
  final String? name;

  /// Negotiated device sample rate the session was recorded at.
  final int sampleRate;

  /// Interleaved channel count of the stems.
  final int channels;

  /// The base (master) loop length in frames.
  final int baseLengthFrames;

  /// The session's tracks (those that hold audio).
  final List<SessionTrack> tracks;

  /// The Loop-stage (per-lane) effect chains the session defines.
  final List<SessionLaneChain> laneChains;

  /// The Input-stage per-input live monitors the session defines.
  final List<SessionMonitor> monitors;

  /// The Track-stage (per-track stereo bus) effect chains the session defines.
  final List<SessionTrackChain> trackChains;

  /// The single Master insert chain as an opaque chain-envelope string;
  /// `''` when the session defines none.
  final List<SessionOutputChain> outputChains;

  /// The single All tracks recorded-mix chain as an opaque chain-envelope
  /// string; `''` when the session defines none.
  final String allTracksChain;

  /// Denominator-note beats per minute (schema v4, Phase A); `0` = unset (no
  /// tempo was ever set — mirrors `TransportState.tempoBpm`/
  /// `EngineSnapshot.tempoBpm`).
  final double tempoBpm;

  /// Where [tempoBpm] came from (D7 precedence); [TempoSource.none] when
  /// unset.
  final TempoSource tempoSource;

  /// Time-signature numerator (schema v4, Phase A; default `4`).
  final int tsNum;

  /// Time-signature denominator, `4` or `8` (schema v4, Phase A; default
  /// `4`).
  final int tsDen;

  /// Musical quantization granularity (schema v4, Phase A; default
  /// [GridDivision.off]).
  final GridDivision quantizeDiv;

  /// Exact saved relationship between the master loop and the musical grid.
  /// Zero preserves an intentionally grid-free loop, or one whose beats do
  /// not make whole bars ([loopBeats]).
  final int loopBars;

  /// The same grid in beats (denominator notes), the engine's own count
  /// (schema 14, #1168): [loopBars] × [tsNum] for a whole-bar loop, or the
  /// beats a Divide of a sole loop kept (2 for a halved bar of 4/4) with
  /// [loopBars] zero. Defaults to the bars' beats when constructed without
  /// it.
  final int loopBeats;

  /// The session's default record timing (accepted design, slice 2b): the
  /// engine's quantize gate and [quantizeDiv] as the one setting they pair
  /// into. Captured on save like the tempo-grid fields.
  final RecordTiming recordTiming;

  /// The session's default overdub decay in percent (`0..100`, slice 2b);
  /// `0` keeps every layer whole. Captured on save like the tempo-grid
  /// fields.
  final int overdubDecay;

  /// Click audibility mode (schema v4, Phase A; default [ClickMode.off]).
  /// The richer 4-value replacement for the index plan ERD's `metronomeOn`
  /// sketch — see the class doc.
  final ClickMode clickMode;

  /// Bitmask of hardware output channels the click sounds on (schema v4,
  /// Phase A; default `0`, no outputs — matches D5's "click defaults to no
  /// master outputs").
  final int clickOutputMask;

  /// Click volume in `0..LE_MAX_GAIN` (schema v4, Phase A; default `1`).
  final double clickVolume;

  /// Count-in length in measures (schema v4, Phase A); `0` = off (default).
  /// The richer measures-count replacement for the index plan ERD's
  /// `countIn` boolean sketch — see the class doc.
  final int countInBars;

  /// The session's looper mode, restored with its musical settings on load.
  final LooperMode looperMode;

  /// The session's crowned primary track (schema v4, B5c, D18); `-1` = none
  /// was ever crowned (default).
  final int primaryTrack;

  /// Band's rhythm tracks (SEG-203): they play together, and every other
  /// track is a section, one at a time.
  final Set<int> rhythmTracks;

  /// The default playback choice: Loop (`false`) or Once (`true`).
  final bool defaultOneShot;

  /// Default length for future recordings: zero is Auto, otherwise bars.
  final int defaultLengthPresetBars;

  /// Full-travel Fade time for tracks inheriting Default.
  final int defaultFadeDurationMs;

  /// Explicit Custom durations in milliseconds, including equality to Default.
  final Map<int, int> trackFadeDurationOverrides;

  /// The Fade time in loop passes for tracks inheriting Default (SEG-192).
  final double defaultFadePasses;

  /// Explicit Custom Fade times in loop passes.
  final Map<int, double> trackFadePassOverrides;

  /// Explicit record timing choices, including choices equal to the default.
  final Map<int, RecordTiming> trackRecordTimingOverrides;

  /// Explicit decay percentages; missing tracks follow [overdubDecay].
  final Map<int, int> trackOverdubDecayOverrides;

  /// Explicit playback choices; missing tracks follow [defaultOneShot].
  final Map<int, bool> trackOneShotOverrides;

  /// Configured track lengths in bars, independent of recorded audio.
  final Map<int, int> trackLengthPresetOverrides;

  /// Confirmed track pans, independent of whether a track holds audio.
  final Map<int, double> trackPans;

  /// Confirmed whole-track gains, independent of recorded lane levels.
  final Map<int, double> trackLevels;

  /// Whether the musical grid follows loop timing.
  final bool syncTempo;

  /// Whether ending a recording starts overdubbing.
  final bool recDub;

  /// Whether sound starts the recording.
  final bool autoRecord;

  /// The pan of each mono input, `-1` (left) .. `1` (right): where its live
  /// monitor sits. Written as `inputSetup.pan`, and omitted when every input
  /// is centred. The recording trims and stereo pairs that sessions saved
  /// beside it until SEG-204 are ignored: they are the console's settings.
  final Map<int, double> inputPans;

  /// The output setup the session was saved with (slice 3b): every
  /// destination's level, mute, Stereo/Mono and balance. Session-level like
  /// [inputPans]: a destination's setup exists whether or not anything was
  /// recorded. Omitted from the manifest when it is the default setup.
  final SessionOutputSetup outputSetup;

  /// The backing player's setup (schema 15, #1200).
  final SessionBacking backing;

  /// The click's balance, `-1..1` (schema 15, #1200 D6); 0 is centre.
  final double clickPan;

  /// The names the player gave the tracks, by channel (schema 24, SEG-252). A
  /// track that is not here has its default name.
  final Map<int, String> trackNames;

  /// The tempo the takes were laid down at and the master length it measured
  /// (#1179, schema 16); both 0 when the takes are at [tempoBpm] on
  /// [baseLengthFrames] or there is no grid. A recall commits the takes at
  /// this pair and then retimes to [tempoBpm], which lands on
  /// [baseLengthFrames].
  final double recordedTempoBpm;

  /// See [recordedTempoBpm].
  final int recordedLengthFrames;

  /// The Follow tempo default every track inherits (#1179, schema 16).
  final bool defaultFollowTempo;

  /// Explicit Follow tempo choices; missing tracks follow
  /// [defaultFollowTempo].
  final Map<int, bool> trackFollowTempoOverrides;

  /// The Pitch default every following track inherits (#1179, schema 16).
  final PitchMode defaultPitchMode;

  /// Explicit Pitch choices; missing tracks follow [defaultPitchMode].
  final Map<int, PitchMode> trackPitchModeOverrides;

  /// The Quantize setting every track inherits (SEG-306, schema 31).
  final LoopQuantize defaultLoopQuantize;

  /// Explicit Quantize settings; missing tracks follow [defaultLoopQuantize].
  final Map<int, LoopQuantize> trackLoopQuantizeOverrides;

  /// When each track's effects are heard on the inputs it records (schema 25,
  /// SEG-125). A track that is not here is off.
  final Map<int, MonitorThrough> trackMonitorThrough;

  /// The speed every recorded track plays at (#1179, schema 26). Recalled
  /// once the takes are in; [SpeedFactor.normal] in a session without any.
  final SpeedFactor speed;

  /// Whether every track plays at its recorded pitch, each
  /// [SessionTrack.transposeSemitones] kept (#1179, schema 26).
  final bool transposeBypass;

  /// Whether every track plays as recorded, its Quantize setting kept
  /// (SEG-306, schema 31).
  final bool loopQuantizeBypass;

  /// The instruments' definitions and removed-instrument labels (schema 20,
  /// #1197 D7). Lane routes and monitors name their sources like any input's.
  final SessionInstruments instruments;

  /// Explicit source choices retained for inactive lanes and empty tracks.
  final Map<(int, int), int> laneInputs;

  /// Explicit destination choices retained for future-grown lanes.
  final Map<(int, int), int> laneOutputs;

  /// Active lane counts, including tracks without recorded audio.
  final Map<int, int> laneCounts;

  /// The session `New session` starts from this one (plan D9): every recorded
  /// thing goes and every setting stays.
  ///
  /// No [tracks], so no lane mix or history; [baseLengthFrames] and
  /// [loopBars] 0, because an empty rig that kept a grid would lock the next
  /// take's length; [primaryTrack] -1, because the crown goes with the
  /// content; no [name], because the new session takes its own. Every other
  /// field is copied as it is (the recorded tempo and length go with the
  /// takes): tempo, signature, mode, defaults and their
  /// per-track overrides, click, count-in, Fade durations, levels, pans,
  /// lane routing, input pans, output setup, all four chain stages, the
  /// backing setup and click pan (#1200; New session only
  /// stops the backing, plan D9), and the instruments (#1197 D7).
  ///
  /// Each field is named here on purpose, with no copy helper: a field added
  /// to [Session] later reads its default until its New session fate is written
  /// into this constructor call, and the field-table test fails until it is.
  ///
  /// A loop template (#1513) passes its own [trackChains] and [laneChains]
  /// in place of this session's, and its own [laneInputs], [laneOutputs] and
  /// [laneCounts] when it sets what its tracks record (SEG-280).
  ///
  /// It has no name unless [name] gives one, as a song that opens with empty
  /// tracks has its session's (SEG-309).
  ///
  /// Without [keepSetup] (the New session sheet's `Keep your effects, tempo
  /// and pedal setup` turned off, SEG-235) the effects and the tempo go too:
  /// every chain stage is empty unless the template's [trackChains] and
  /// [laneChains] say otherwise, the monitors keep their routing with no
  /// chain, and the tempo is 0, for the first take to set. The pedal map is
  /// the console's, not the session's, so it is not here to keep.
  Session forNewLoop({
    List<SessionTrackChain>? trackChains,
    List<SessionLaneChain>? laneChains,
    Map<(int, int), int>? laneInputs,
    Map<(int, int), int>? laneOutputs,
    Map<int, int>? laneCounts,
    bool keepSetup = true,
    String? name,
  }) => Session(
    name: name,
    sampleRate: sampleRate,
    channels: channels,
    baseLengthFrames: 0,
    tracks: const [],
    laneChains: laneChains ?? (keepSetup ? this.laneChains : const []),
    monitors: keepSetup
        ? monitors
        : [
            for (final monitor in monitors)
              SessionMonitor(
                input: monitor.input,
                mode: monitor.mode,
                outputMask: monitor.outputMask,
                volume: monitor.volume,
                muted: monitor.muted,
                encoded: '',
              ),
          ],
    trackChains: trackChains ?? (keepSetup ? this.trackChains : const []),
    outputChains: keepSetup ? outputChains : const [],
    allTracksChain: keepSetup ? allTracksChain : '',
    tempoBpm: keepSetup ? tempoBpm : 0,
    tempoSource: keepSetup ? tempoSource : TempoSource.none,
    tsNum: tsNum,
    tsDen: tsDen,
    quantizeDiv: quantizeDiv,
    recordTiming: recordTiming,
    overdubDecay: overdubDecay,
    clickMode: clickMode,
    clickOutputMask: clickOutputMask,
    clickVolume: clickVolume,
    countInBars: countInBars,
    looperMode: looperMode,
    rhythmTracks: rhythmTracks,
    defaultOneShot: defaultOneShot,
    defaultLengthPresetBars: defaultLengthPresetBars,
    defaultFadeDurationMs: defaultFadeDurationMs,
    trackFadeDurationOverrides: trackFadeDurationOverrides,
    defaultFadePasses: defaultFadePasses,
    trackFadePassOverrides: trackFadePassOverrides,
    trackRecordTimingOverrides: trackRecordTimingOverrides,
    trackOverdubDecayOverrides: trackOverdubDecayOverrides,
    trackOneShotOverrides: trackOneShotOverrides,
    trackLengthPresetOverrides: trackLengthPresetOverrides,
    trackLevels: trackLevels,
    trackPans: trackPans,
    laneInputs: laneInputs ?? this.laneInputs,
    laneOutputs: laneOutputs ?? this.laneOutputs,
    laneCounts: laneCounts ?? this.laneCounts,
    syncTempo: syncTempo,
    recDub: recDub,
    autoRecord: autoRecord,
    inputPans: inputPans,
    outputSetup: outputSetup,
    backing: backing,
    clickPan: clickPan,
    // The recorded pair describes the takes, which New session drops, and
    // Speed and the Transpose and Quantize bypasses play them, so they go too;
    // Follow tempo, Pitch and Quantize are settings and stay.
    defaultFollowTempo: defaultFollowTempo,
    trackFollowTempoOverrides: trackFollowTempoOverrides,
    defaultPitchMode: defaultPitchMode,
    trackPitchModeOverrides: trackPitchModeOverrides,
    defaultLoopQuantize: defaultLoopQuantize,
    trackLoopQuantizeOverrides: trackLoopQuantizeOverrides,
    // It belongs to the effects, and goes with them.
    trackMonitorThrough: keepSetup ? trackMonitorThrough : const {},
    // The instruments are settings and stay (#1197 D7).
    instruments: instruments,
    trackNames: trackNames,
  );

  /// This session named [name] with [tracks], some of its own less what is
  /// lost (SEG-58). A track that is not among them is empty, and keeps every
  /// setting a session holds for an empty one: its level, pan, effects, and
  /// the source, output and count of its lanes. The crown goes with its take.
  Session withTracks(List<SessionTrack> tracks, {required String name}) {
    final kept = {for (final track in tracks) track.channel};
    final emptied = [
      for (final track in this.tracks)
        if (!kept.contains(track.channel)) track,
    ];
    return Session.fromJson({
      ...toJson(),
      'name': name,
      'tracks': [for (final track in tracks) track.toJson()],
      if (emptied.any((track) => track.channel == primaryTrack))
        'primaryTrack': -1,
      'laneInputs': _laneMapToJson({
        for (final track in emptied)
          for (final lane in track.lanes)
            (track.channel, lane.lane): lane.inputChannel,
        ...laneInputs,
      }),
      'laneOutputs': _laneMapToJson({
        for (final track in emptied)
          for (final lane in track.lanes)
            (track.channel, lane.lane): lane.outputMask,
        ...laneOutputs,
      }),
      'laneCounts': _channelMapToJson({
        for (final track in emptied)
          track.channel: track.lanes.map((l) => l.lane).reduce(math.max) + 1,
        ...laneCounts,
      }),
    });
  }

  /// Serializes this session manifest to a JSON map. Always writes the
  /// current [formatVersion].
  Map<String, dynamic> toJson() => {
    'version': formatVersion,
    if (name != null) 'name': name,
    'sampleRate': sampleRate,
    'channels': channels,
    'baseLengthFrames': baseLengthFrames,
    'tracks': [for (final t in tracks) t.toJson()],
    'laneChains': [for (final c in laneChains) c.toJson()],
    'monitors': [for (final m in monitors) m.toJson()],
    'trackChains': [for (final c in trackChains) c.toJson()],
    'outputChains': [for (final c in outputChains) c.toJson()],
    'allTracksChain': allTracksChain,
    'tempoBpm': tempoBpm,
    'tempoSource': tempoSource.name,
    'tsNum': tsNum,
    'tsDen': tsDen,
    'quantizeDiv': quantizeDiv.name,
    'loopBars': loopBars,
    'loopBeats': loopBeats,
    'recordTiming': recordTiming.name,
    'overdubDecay': overdubDecay,
    'clickMode': clickMode.name,
    'clickOutputMask': clickOutputMask,
    'clickVolume': clickVolume,
    'countInBars': countInBars,
    'looperMode': looperMode.name,
    'primaryTrack': primaryTrack,
    'rhythmTracks': rhythmTracks.toList()..sort(),
    'defaultOneShot': defaultOneShot,
    'defaultLengthPresetBars': defaultLengthPresetBars,
    'defaultFadeDurationMs': defaultFadeDurationMs,
    'trackFadeDurationOverrides': {
      for (final e in trackFadeDurationOverrides.entries) '${e.key}': e.value,
    },
    'defaultFadePasses': defaultFadePasses,
    'trackFadePassOverrides': {
      for (final e in trackFadePassOverrides.entries) '${e.key}': e.value,
    },
    'trackRecordTimingOverrides': {
      for (final entry in trackRecordTimingOverrides.entries)
        '${entry.key}': entry.value.name,
    },
    'trackOverdubDecayOverrides': {
      for (final entry in trackOverdubDecayOverrides.entries)
        '${entry.key}': entry.value,
    },
    'trackOneShotOverrides': {
      for (final entry in trackOneShotOverrides.entries)
        '${entry.key}': entry.value,
    },
    'trackLengthPresetOverrides': {
      for (final entry in trackLengthPresetOverrides.entries)
        '${entry.key}': entry.value,
    },
    if (trackPans.isNotEmpty)
      'trackPans': {
        for (final entry in trackPans.entries) '${entry.key}': entry.value,
      },
    if (trackLevels.isNotEmpty)
      'trackLevels': {
        for (final entry in trackLevels.entries) '${entry.key}': entry.value,
      },
    if (laneInputs.isNotEmpty) 'laneInputs': _laneMapToJson(laneInputs),
    if (laneOutputs.isNotEmpty) 'laneOutputs': _laneMapToJson(laneOutputs),
    if (laneCounts.isNotEmpty) 'laneCounts': _channelMapToJson(laneCounts),
    'syncTempo': syncTempo,
    'recDub': recDub,
    'autoRecord': autoRecord,
    if (inputPans.isNotEmpty)
      'inputSetup': {'pan': _channelMapToJson(inputPans)},
    if (!outputSetup.isEmpty) 'outputSetup': outputSetup.toJson(),
    'backing': backing.toJson(),
    'clickPan': clickPan,
    'trackNames': _channelMapToJson(trackNames),
    'recordedTempoBpm': recordedTempoBpm,
    'recordedLengthFrames': recordedLengthFrames,
    'defaultFollowTempo': defaultFollowTempo,
    'trackFollowTempoOverrides': {
      for (final entry in trackFollowTempoOverrides.entries)
        '${entry.key}': entry.value,
    },
    'defaultPitchMode': defaultPitchMode.name,
    'trackPitchModeOverrides': {
      for (final entry in trackPitchModeOverrides.entries)
        '${entry.key}': entry.value.name,
    },
    'defaultLoopQuantize': _loopQuantizeToJson(defaultLoopQuantize),
    'trackLoopQuantizeOverrides': {
      for (final entry in trackLoopQuantizeOverrides.entries)
        '${entry.key}': _loopQuantizeToJson(entry.value),
    },
    'trackMonitorThrough': {
      for (final entry in trackMonitorThrough.entries)
        '${entry.key}': entry.value.name,
    },
    'instruments': instruments.toJson(),
    'speed': speed.name,
    'transposeBypass': transposeBypass,
    'loopQuantizeBypass': loopQuantizeBypass,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Session &&
          runtimeType == other.runtimeType &&
          name == other.name &&
          sampleRate == other.sampleRate &&
          channels == other.channels &&
          baseLengthFrames == other.baseLengthFrames &&
          tempoBpm == other.tempoBpm &&
          tempoSource == other.tempoSource &&
          tsNum == other.tsNum &&
          tsDen == other.tsDen &&
          quantizeDiv == other.quantizeDiv &&
          loopBars == other.loopBars &&
          loopBeats == other.loopBeats &&
          recordTiming == other.recordTiming &&
          overdubDecay == other.overdubDecay &&
          clickMode == other.clickMode &&
          clickOutputMask == other.clickOutputMask &&
          clickVolume == other.clickVolume &&
          countInBars == other.countInBars &&
          looperMode == other.looperMode &&
          primaryTrack == other.primaryTrack &&
          rhythmTracks.length == other.rhythmTracks.length &&
          rhythmTracks.containsAll(other.rhythmTracks) &&
          _listEquals(outputChains, other.outputChains) &&
          allTracksChain == other.allTracksChain &&
          _listEquals(tracks, other.tracks) &&
          _listEquals(laneChains, other.laneChains) &&
          _listEquals(monitors, other.monitors) &&
          _listEquals(trackChains, other.trackChains) &&
          defaultOneShot == other.defaultOneShot &&
          defaultLengthPresetBars == other.defaultLengthPresetBars &&
          defaultFadeDurationMs == other.defaultFadeDurationMs &&
          _mapEquals(
            trackFadeDurationOverrides,
            other.trackFadeDurationOverrides,
          ) &&
          defaultFadePasses == other.defaultFadePasses &&
          _mapEquals(trackFadePassOverrides, other.trackFadePassOverrides) &&
          syncTempo == other.syncTempo &&
          recDub == other.recDub &&
          autoRecord == other.autoRecord &&
          _mapEquals(
            trackRecordTimingOverrides,
            other.trackRecordTimingOverrides,
          ) &&
          _mapEquals(
            trackOverdubDecayOverrides,
            other.trackOverdubDecayOverrides,
          ) &&
          _mapEquals(trackOneShotOverrides, other.trackOneShotOverrides) &&
          _mapEquals(
            trackLengthPresetOverrides,
            other.trackLengthPresetOverrides,
          ) &&
          _mapEquals(trackPans, other.trackPans) &&
          _mapEquals(trackLevels, other.trackLevels) &&
          _laneMapEquals(laneInputs, other.laneInputs) &&
          _laneMapEquals(laneOutputs, other.laneOutputs) &&
          _mapEquals(laneCounts, other.laneCounts) &&
          _mapEquals(inputPans, other.inputPans) &&
          outputSetup == other.outputSetup &&
          backing == other.backing &&
          clickPan == other.clickPan &&
          recordedTempoBpm == other.recordedTempoBpm &&
          recordedLengthFrames == other.recordedLengthFrames &&
          defaultFollowTempo == other.defaultFollowTempo &&
          _mapEquals(
            trackFollowTempoOverrides,
            other.trackFollowTempoOverrides,
          ) &&
          defaultPitchMode == other.defaultPitchMode &&
          _mapEquals(trackPitchModeOverrides, other.trackPitchModeOverrides) &&
          defaultLoopQuantize == other.defaultLoopQuantize &&
          _mapEquals(
            trackLoopQuantizeOverrides,
            other.trackLoopQuantizeOverrides,
          ) &&
          speed == other.speed &&
          transposeBypass == other.transposeBypass &&
          loopQuantizeBypass == other.loopQuantizeBypass &&
          _mapEquals(trackMonitorThrough, other.trackMonitorThrough) &&
          instruments == other.instruments &&
          _mapEquals(trackNames, other.trackNames);

  // hashAll, not hash: `Object.hash` caps at 20 positional arguments.
  @override
  int get hashCode => Object.hashAll([
    name,
    sampleRate,
    channels,
    baseLengthFrames,
    tempoBpm,
    tempoSource,
    tsNum,
    tsDen,
    quantizeDiv,
    loopBars,
    loopBeats,
    recordTiming,
    overdubDecay,
    clickMode,
    clickOutputMask,
    clickVolume,
    countInBars,
    looperMode,
    primaryTrack,
    Object.hashAllUnordered(rhythmTracks),
    Object.hashAll(outputChains),
    allTracksChain,
    Object.hashAll(tracks),
    Object.hashAll(laneChains),
    Object.hashAll(monitors),
    Object.hashAll(trackChains),
    defaultOneShot,
    defaultLengthPresetBars,
    syncTempo,
    recDub,
    autoRecord,
    _mapHash(trackRecordTimingOverrides),
    _mapHash(trackOverdubDecayOverrides),
    _mapHash(trackOneShotOverrides),
    _mapHash(trackLengthPresetOverrides),
    defaultFadeDurationMs,
    _mapHash(trackFadeDurationOverrides),
    defaultFadePasses,
    _mapHash(trackFadePassOverrides),
    _mapHash(trackPans),
    _mapHash(trackLevels),
    _laneMapHash(laneInputs),
    _laneMapHash(laneOutputs),
    _mapHash(laneCounts),
    _mapHash(inputPans),
    outputSetup,
    backing,
    clickPan,
    recordedTempoBpm,
    recordedLengthFrames,
    defaultFollowTempo,
    _mapHash(trackFollowTempoOverrides),
    defaultPitchMode,
    _mapHash(trackPitchModeOverrides),
    defaultLoopQuantize,
    _mapHash(trackLoopQuantizeOverrides),
    _mapHash(trackMonitorThrough),
    _mapHash(trackNames),
    speed,
    transposeBypass,
    loopQuantizeBypass,
    instruments,
  ]);
}

/// The recorded pair (#1179): both 0, or a tempo the engine accepts with a
/// positive length.
({double tempo, int length}) _readRecorded(Object? tempo, Object? length) {
  if (tempo is! num || length is! int || !tempo.isFinite || length < 0) {
    throw const FormatException('invalid recorded tempo');
  }
  final none = tempo == 0 && length == 0;
  if (!none && (tempo < 30 || tempo > 300 || length == 0)) {
    throw const FormatException('invalid recorded tempo');
  }
  return (tempo: tempo.toDouble(), length: length);
}

/// A blank or non-string `name` reads as absent rather than failing the load:
/// the name is display metadata, never a reason to refuse a bundle.
String? _readName(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

T _readEnum<T extends Enum>(Object? raw, List<T> values) {
  if (raw is! String) throw const FormatException('missing enum value');
  for (final value in values) {
    if (value.name == raw) return value;
  }
  throw FormatException('unknown enum value: $raw');
}

/// Decodes a Quantize setting: its note value's name and its amount in
/// percent.
LoopQuantize _readLoopQuantize(Object? raw) {
  if (raw is! Map<String, dynamic>) {
    throw const FormatException('missing Quantize setting');
  }
  final setting = LoopQuantize(
    _readEnum(raw['note'], LoopQuantizeNote.values),
    amount: raw['amount'] as int,
  );
  if (!setting.isValid) {
    throw const FormatException('invalid Quantize amount');
  }
  return setting;
}

Map<String, dynamic> _loopQuantizeToJson(LoopQuantize setting) => {
  'note': setting.note.name,
  'amount': setting.amount,
};

/// Decodes a lane's history entries: each exactly `{kind, skipped}` with a
/// known kind name and an integer count, plus an integer `start` (the
/// playhead map, #1168) where one is set.
List<HistoryEntry> _readHistory(Object? raw) {
  if (raw is! List) throw const FormatException('lane history must be a list');
  return [
    for (final entry in raw)
      switch (entry) {
        {
          'kind': final String kind,
          'skipped': final int skipped,
          'start': final int start,
        }
            when entry.length == 3 =>
          HistoryEntry(
            _readEnum(kind, HistoryKind.values),
            skipped: skipped,
            start: start,
          ),
        {'kind': final String kind, 'skipped': final int skipped}
            when entry.length == 2 =>
          HistoryEntry(_readEnum(kind, HistoryKind.values), skipped: skipped),
        _ => throw FormatException('invalid history entry: $entry'),
      },
  ];
}

/// Rejects a lane whose history the engine could not rebuild (#1164): a
/// stored redo count that disagrees with the entries, any
/// `TrackHistory.malformation` (the same rules as the engine's
/// `le_engine_finalize_history`), or an image list that is not exactly one
/// image per image-bearing entry plus the live buffer.
void _checkHistory(
  int channel,
  SessionLane lane, {
  required int storedRedoCount,
}) {
  Never corrupt(String reason) => throw SessionCorruptLayers(
    channel: channel,
    lane: lane.lane,
    reason: reason,
  );
  final history = lane.history;
  if (storedRedoCount != history.redoCount) {
    corrupt(
      'redoCount $storedRedoCount but ${history.entries.length} entries '
      'with undoCount ${history.undoCount}',
    );
  }
  final malformation = history.malformation;
  if (malformation != null) corrupt(malformation);
  final images = history.imageCount;
  if (lane.layers.length != images) {
    corrupt('${lane.layers.length} layers but the history names $images');
  }
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Map<int, T> _readOverrides<T>(Object? json, T Function(Object?) decode) => {
  for (final entry in (json as Map<String, dynamic>? ?? const {}).entries)
    int.parse(entry.key): decode(entry.value),
};

/// A per-track map whose keys must name one of the eight fixed tracks, so a
/// bad Session is refused at decode, before the rig is cleared.
Map<int, T> _readTrackOverrides<T>(Object? json, T Function(Object?) decode) {
  final values = _readOverrides(json, decode);
  if (values.keys.any((channel) => channel < 0 || channel >= 8)) {
    throw const FormatException('invalid session track override');
  }
  return values;
}

/// The click's balance: a number in `-1..1`.
double _readClickPan(Object? raw) {
  if (raw is! num || !raw.isFinite || raw < -1 || raw > 1) {
    throw const FormatException('invalid click pan');
  }
  return raw.toDouble();
}

/// Count-in is Off or 1, 2 or 4 bars.
int _readCountIn(Object? raw) {
  if (raw is! num || !const [0, 1, 2, 4].contains(raw)) {
    throw const FormatException('invalid session count-in');
  }
  return raw.toInt();
}

Map<int, double> _readTrackLevels(Object? raw) {
  final values = _readOverrides(raw, (value) {
    if (value is! num) throw const FormatException('invalid track gain');
    return value.toDouble();
  });
  if (values.entries.any(
    (entry) =>
        entry.key < 0 ||
        entry.key >= 8 ||
        !entry.value.isFinite ||
        entry.value < 0 ||
        entry.value > 2,
  )) {
    throw const FormatException('invalid track gain');
  }
  return values;
}

bool _mapEquals<T>(Map<int, T> a, Map<int, T> b) =>
    a.length == b.length &&
    a.entries.every((entry) => b[entry.key] == entry.value);

int _mapHash<T>(Map<int, T> values) => Object.hashAllUnordered(
  values.entries.map((entry) => Object.hash(entry.key, entry.value)),
);

Map<String, int> _laneMapToJson(Map<(int, int), int> values) => {
  for (final e in values.entries) '${e.key.$1}.${e.key.$2}': e.value,
};

Map<(int, int), int> _laneMapFromJson(
  Object? raw, {
  required int min,
  required int max,
}) {
  if (raw == null) return const {};
  final result = <(int, int), int>{};
  for (final entry in (raw as Map<String, dynamic>).entries) {
    final address = entry.key.split('.');
    if (address.length != 2 || entry.value is! int) {
      throw const FormatException('invalid lane map');
    }
    final channel = int.parse(address[0]);
    final lane = int.parse(address[1]);
    final value = entry.value as int;
    if (channel < 0 ||
        channel >= 8 ||
        lane < 0 ||
        lane >= 8 ||
        value < min ||
        value > max) {
      throw const FormatException('invalid lane address');
    }
    result[(channel, lane)] = value;
  }
  return result;
}

Map<int, int> _routingCountsFromJson(Object? raw) {
  if (raw == null) return const {};
  final result = <int, int>{};
  for (final entry in (raw as Map<String, dynamic>).entries) {
    final channel = int.parse(entry.key);
    final count = entry.value;
    if (channel < 0 ||
        channel >= 8 ||
        count is! int ||
        count < 1 ||
        count > 8) {
      throw const FormatException('invalid lane count');
    }
    result[channel] = count;
  }
  return result;
}

bool _laneMapEquals(Map<(int, int), int> a, Map<(int, int), int> b) =>
    a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

int _laneMapHash(Map<(int, int), int> values) => Object.hashAllUnordered(
  values.entries.map((e) => Object.hash(e.key, e.value)),
);

Map<String, Object?> _channelMapToJson<V>(Map<int, V> map) => {
  for (final entry in map.entries) '${entry.key}': entry.value,
};

Map<int, V> _channelMapFromJson<V>(Object? raw, V Function(Object?) value) {
  if (raw == null) return const {};
  return {
    for (final entry in (raw as Map<String, dynamic>).entries)
      int.parse(entry.key): value(entry.value),
  };
}

List<SessionOutputChain> _readOutputChains(Object? value) {
  final chains = [
    for (final c in value! as List<dynamic>)
      SessionOutputChain.fromJson(c as Map<String, dynamic>),
  ];
  if (chains.map((chain) => chain.bus).toSet().length != chains.length) {
    throw const FormatException('duplicate output chain destination');
  }
  return chains;
}

int _fadeDuration(Object? value) {
  if (value is! int || value < 500 || value > 30000 || value % 500 != 0) {
    throw const FormatException('Invalid Fade duration');
  }
  return value;
}

double _fadePasses(Object? value) {
  if (value is! num || !const [0.25, 0.5, 1, 2, 4, 8].contains(value)) {
    throw const FormatException('Invalid Fade time in loop passes');
  }
  return value.toDouble();
}

Map<int, T> _fadeOverrides<T>(Object? value, T Function(Object?) read) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('Missing or invalid Fade overrides');
  }
  return Map.unmodifiable({
    for (final entry in value.entries)
      _fadeChannel(entry.key): read(entry.value),
  });
}

int _fadeChannel(String key) {
  final channel = int.tryParse(key);
  if (channel == null || channel < 0 || channel > 7 || '$channel' != key) {
    throw const FormatException('Invalid Fade track');
  }
  return channel;
}
