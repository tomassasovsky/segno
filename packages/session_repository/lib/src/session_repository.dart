import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audio_values/audio_values.dart';
import 'package:meta/meta.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno_engine/segno_engine.dart'
    hide
        AuditionStart,
        AuditionState,
        BackingEnd,
        ClickMode,
        EngineResult,
        GridDivision,
        HistoryEntry,
        HistoryKind,
        LooperMode,
        MonitorThrough,
        PitchMode,
        RecordTiming,
        SpeedFactor,
        TempoSource,
        TrackHistory,
        TrackState;
import 'package:segno_engine/segno_engine.dart' as engine show TrackState;
import 'package:session_repository/src/engine_contract.dart';
import 'package:session_repository/src/models/audition_state.dart';
import 'package:session_repository/src/models/session.dart';
import 'package:session_repository/src/models/session_instruments.dart';
import 'package:session_repository/src/models/session_mixdown.dart';
import 'package:session_repository/src/models/session_preview.dart';
import 'package:session_repository/src/models/session_summary.dart';
import 'package:session_repository/src/session_controls.dart';
import 'package:session_repository/src/session_exception.dart';
import 'package:session_repository/src/session_id.dart';
import 'package:session_repository/src/session_migration.dart';
import 'package:session_repository/src/session_name.dart';
import 'package:wav_codec/wav_codec.dart';

/// The decoded contents of a `.segno` session bundle: the manifest plus each
/// lane's ordinal-ordered layer PCM (undo… live … redo), keyed by
/// `(channel, lane)`, and `heardStems`: for a lane whose layers hold heard
/// images (#1713), each layer's interleaved stereo heard image in the same
/// order, empty for a layer without one. A lane with no heard image has no
/// `heardStems` entry.
typedef SessionBundle = ({
  Session session,
  Map<(int, int), List<Float32List>> laneStems,
  Map<(int, int), List<Float32List>> heardStems,
});

/// A bundle opened for loading: its decoded [SessionBundle] and, when the
/// manifest was written by an older schema, the in-memory conversion that
/// [SessionRepository.commitConversion] writes back once the load succeeds.
typedef OpenedSession = ({SessionBundle bundle, SessionConversion? conversion});

/// The effect-chain data a [SessionRepository.save] persists that the engine
/// snapshot alone cannot supply: every FX stage's chains — Input
/// ([monitors]), Loop ([laneChains]), Track ([trackChains]), All tracks
/// ([allTracksChain]) and the output destinations ([outputChains]).
///
/// The bloc layer gathers these from the looper repository (the live rig is
/// the truth being saved) and hands them to [SessionRepository.save]. Kept as
/// pre-built manifest models so this package never depends on the effect model:
/// each chain arrives as an already-encoded opaque envelope string.
@immutable
class SessionChains {
  /// Creates a [SessionChains].
  const new({
    this.laneChains = const [],
    this.monitors = const [],
    this.trackChains = const [],
    this.outputChains = const [],
    this.allTracksChain = '',
  });

  /// The Loop-stage (per-lane) effect chains to persist.
  final List<SessionLaneChain> laneChains;

  /// The Input-stage per-input monitor configurations to persist.
  final List<SessionMonitor> monitors;

  /// The Track-stage (per-track stereo bus) effect chains to persist.
  final List<SessionTrackChain> trackChains;

  /// Each output destination's post-sum chain to persist, one entry per
  /// destination the rig configured.
  final List<SessionOutputChain> outputChains;

  /// The All tracks recorded-mix chain to persist as an opaque envelope
  /// string; `''` when the rig has none.
  final String allTracksChain;
}

/// Repository-owned lane mix that cannot be recovered from engine products.
///
/// `recordedInput` is the input the lane's take was captured from (`-1`
/// when unknown).
typedef SessionLaneMix = ({
  double level,
  double imagePan,
  double balance,
  int recordedInput,
});

/// [instruments] with every list copied and unmodifiable, down to each
/// instrument's parameters or device values, remaps and notes, so a caller's
/// later edits do not reach a Save in flight.
SessionInstruments _detachedInstruments(
  SessionInstruments instruments,
) => SessionInstruments(
  definitions: List.unmodifiable([
    for (final i in instruments.definitions)
      SessionInstrument(
        id: i.id,
        slot: i.slot,
        name: i.name,
        sound: switch (i.sound) {
          SessionPatchSound(:final soundId, :final params) => SessionPatchSound(
            soundId: soundId,
            params: List.unmodifiable(params),
          ),
          SessionAbletonSound(:final device, :final preset, :final values) =>
            SessionAbletonSound(
              device: device,
              preset: preset,
              values: Map.unmodifiable(values),
            ),
        },
        midi: SessionMidiInput(
          enabled: i.midi.enabled,
          low: i.midi.low,
          high: i.midi.high,
          deviceId: i.midi.deviceId,
          channel: i.midi.channel,
          remaps: List.unmodifiable([
            for (final r in i.midi.remaps)
              SessionNoteRemap(
                trigger: r.trigger,
                number: r.number,
                channel: r.channel,
                notes: List.unmodifiable(r.notes),
              ),
          ]),
        ),
        keys: SessionComputerKeys(
          enabled: i.keys.enabled,
          mappings: List.unmodifiable([
            for (final k in i.keys.mappings)
              SessionKeyMapping(key: k.key, notes: List.unmodifiable(k.notes)),
          ]),
        ),
        buttonNotes: List.unmodifiable(i.buttonNotes),
      ),
  ]),
  tombstones: List.unmodifiable(instruments.tombstones),
);

/// Desired musical settings supplied by the app layer when saving.
///
/// These values belong to the live repository, independently of the engine's
/// running state and of whether a track contains recorded audio. Missing map
/// entries mean Use default; explicit entries are never collapsed to defaults.
@immutable
class SessionSettings {
  /// Creates the settings payload for a session save.
  const new({
    this.tempoBpm = 0,
    this.tempoSource = TempoSource.none,
    this.tsNum = 4,
    this.tsDen = 4,
    this.syncTempo = true,
    this.quantizeDiv = GridDivision.off,
    this.loopBars = 0,
    int? loopBeats,
    this.recordTiming = RecordTiming.immediately,
    this.overdubDecay = 0,
    this.defaultOneShot = false,
    this.defaultLengthPresetBars = 0,
    this.defaultFadeDurationMs = 4000,
    this.trackFadeDurationOverrides = const {},
    this.trackRecordTimingOverrides = const {},
    this.trackOverdubDecayOverrides = const {},
    this.trackOneShotOverrides = const {},
    this.trackLengthPresetOverrides = const {},
    this.clickMode = ClickMode.off,
    this.clickMask = 0,
    this.clickVolume = 1,
    this.countInBars = 0,
    this.recDub = false,
    this.autoRecord = false,
    this.looperMode = LooperMode.multi,
    this.primaryTrack = -1,
    this.trackLevels = const {},
    this.trackPans = const {},
    this.laneMix = const {},
    this.laneInputs = const {},
    this.laneOutputs = const {},
    this.laneCounts = const {},
    this.inputSetup = const SessionInputSetup(),
    this.outputSetup = const SessionOutputSetup(),
    this.backing = const SessionBacking(),
    this.clickPan = 0,
    this.defaultFollowTempo = true,
    this.trackFollowTempoOverrides = const {},
    this.defaultPitchMode = PitchMode.unchanged,
    this.trackPitchModeOverrides = const {},
    this.trackMonitorThrough = const {},
    this.instruments = const SessionInstruments(),
    this.trackNames = const {},
  }) : loopBeats = loopBeats ?? loopBars * tsNum;

  new _detached(SessionSettings source)
    : tempoBpm = source.tempoBpm,
      tempoSource = source.tempoSource,
      tsNum = source.tsNum,
      tsDen = source.tsDen,
      syncTempo = source.syncTempo,
      quantizeDiv = source.quantizeDiv,
      loopBars = source.loopBars,
      loopBeats = source.loopBeats,
      recordTiming = source.recordTiming,
      overdubDecay = source.overdubDecay,
      defaultOneShot = source.defaultOneShot,
      defaultLengthPresetBars = source.defaultLengthPresetBars,
      defaultFadeDurationMs = source.defaultFadeDurationMs,
      trackFadeDurationOverrides = Map.unmodifiable(
        source.trackFadeDurationOverrides,
      ),
      trackRecordTimingOverrides = Map.unmodifiable(
        source.trackRecordTimingOverrides,
      ),
      trackOverdubDecayOverrides = Map.unmodifiable(
        source.trackOverdubDecayOverrides,
      ),
      trackOneShotOverrides = Map.unmodifiable(source.trackOneShotOverrides),
      trackLengthPresetOverrides = Map.unmodifiable(
        source.trackLengthPresetOverrides,
      ),
      clickMode = source.clickMode,
      clickMask = source.clickMask,
      clickVolume = source.clickVolume,
      countInBars = source.countInBars,
      recDub = source.recDub,
      autoRecord = source.autoRecord,
      looperMode = source.looperMode,
      primaryTrack = source.primaryTrack,
      trackLevels = Map.unmodifiable(source.trackLevels),
      trackPans = Map.unmodifiable(source.trackPans),
      laneMix = Map.unmodifiable(source.laneMix),
      laneInputs = Map.unmodifiable(source.laneInputs),
      laneOutputs = Map.unmodifiable(source.laneOutputs),
      laneCounts = Map.unmodifiable(source.laneCounts),
      inputSetup = SessionInputSetup(
        trimDb: Map.unmodifiable(source.inputSetup.trimDb),
        pan: Map.unmodifiable(source.inputSetup.pan),
        pairs: Map.unmodifiable(source.inputSetup.pairs),
      ),
      outputSetup = SessionOutputSetup(
        level: Map.unmodifiable(source.outputSetup.level),
        muted: Map.unmodifiable(source.outputSetup.muted),
        mono: Map.unmodifiable(source.outputSetup.mono),
        balance: Map.unmodifiable(source.outputSetup.balance),
      ),
      backing = SessionBacking(
        prepared: List.unmodifiable(source.backing.prepared),
        loaded: source.backing.loaded,
        endMode: source.backing.endMode,
        level: source.backing.level,
        pan: source.backing.pan,
        outputMask: source.backing.outputMask,
      ),
      clickPan = source.clickPan,
      defaultFollowTempo = source.defaultFollowTempo,
      trackFollowTempoOverrides = Map.unmodifiable(
        source.trackFollowTempoOverrides,
      ),
      defaultPitchMode = source.defaultPitchMode,
      trackPitchModeOverrides = Map.unmodifiable(
        source.trackPitchModeOverrides,
      ),
      trackMonitorThrough = Map.unmodifiable(source.trackMonitorThrough),
      instruments = _detachedInstruments(source.instruments),
      trackNames = Map.unmodifiable(source.trackNames);

  /// Denominator-note beats per minute; zero means unset.
  final double tempoBpm;

  /// The origin of the stored tempo.
  final TempoSource tempoSource;

  /// Time-signature numerator.
  final int tsNum;

  /// Time-signature denominator.
  final int tsDen;

  /// Whether loop and musical grid timing are synchronized.
  final bool syncTempo;

  /// The musical grid division.
  final GridDivision quantizeDiv;

  /// Saved master-loop grid relationship; zero preserves a grid-free loop
  /// or one whose beats do not make whole bars ([loopBeats]).
  final int loopBars;

  /// The same grid in beats (#1168); the bars' beats when not given.
  final int loopBeats;

  /// The default record timing.
  final RecordTiming recordTiming;

  /// The default overdub decay percentage.
  final int overdubDecay;

  /// The default playback choice: Loop or Once.
  final bool defaultOneShot;

  /// Default length for future recordings: zero is Auto, otherwise bars.
  final int defaultLengthPresetBars;

  /// Default full-travel Fade duration in milliseconds.
  final int defaultFadeDurationMs;

  /// Explicit Custom durations for the eight track slots.
  final Map<int, int> trackFadeDurationOverrides;

  /// Explicit record timing choices for any track.
  final Map<int, RecordTiming> trackRecordTimingOverrides;

  /// Explicit overdub decay percentages for any track.
  final Map<int, int> trackOverdubDecayOverrides;

  /// Explicit playback choices for any track.
  final Map<int, bool> trackOneShotOverrides;

  /// Configured track lengths in bars, including empty tracks.
  final Map<int, int> trackLengthPresetOverrides;

  /// Click audibility mode.
  final ClickMode clickMode;

  /// Click output-channel mask.
  final int clickMask;

  /// Click output gain.
  final double clickVolume;

  /// Count-in duration in bars.
  final int countInBars;

  /// Whether ending recording begins overdubbing.
  final bool recDub;

  /// Whether sound starts recording.
  final bool autoRecord;

  /// The session recording mode.
  final LooperMode looperMode;

  /// The crowned track, or minus one when none is crowned.
  final int primaryTrack;

  /// Confirmed pan for every track, including tracks without recorded audio.
  final Map<int, double> trackPans;

  /// Confirmed gain for every track, independent of lane levels.
  final Map<int, double> trackLevels;

  /// Recorded image, balance, and level for every captured lane.
  final Map<(int, int), SessionLaneMix> laneMix;

  /// Recorded source choices, including inactive future lanes.
  final Map<(int, int), int> laneInputs;

  /// Playback destination choices, including inactive future lanes.
  final Map<(int, int), int> laneOutputs;

  /// Active lane counts for tracks whether or not they hold audio.
  final Map<int, int> laneCounts;

  /// Session-owned recording trim, mono pan, and stereo pair balance.
  final SessionInputSetup inputSetup;

  /// The Follow tempo default every track inherits (#1179).
  final bool defaultFollowTempo;

  /// Explicit Follow tempo choices for any track.
  final Map<int, bool> trackFollowTempoOverrides;

  /// The Pitch default every following track inherits (#1179).
  final PitchMode defaultPitchMode;

  /// Explicit Pitch choices for any track.
  final Map<int, PitchMode> trackPitchModeOverrides;

  /// When each track's effects are heard on the inputs it records (SEG-125);
  /// a track absent here is off.
  final Map<int, MonitorThrough> trackMonitorThrough;

  /// The output setup (slice 3b), persisted session-level.
  final SessionOutputSetup outputSetup;

  /// The backing player's prepared setup and mix (#1200).
  final SessionBacking backing;

  /// The click's balance, `-1..1` (#1200).
  final double clickPan;

  /// The instruments' definitions and removed-instrument labels (#1197 D7).
  final SessionInstruments instruments;

  /// The names the player gave the tracks, by channel (SEG-252).
  final Map<int, String> trackNames;
}

/// A restore that is copying: the backup's name, and the session it adds.
typedef RunningRestore = ({String name, Future<SessionId> session});

/// Saves Segno sessions, reads them back, keeps their catalog, and exports a
/// saved bundle's mixdown and stems.
///
/// A session is a `.segno` bundle directory: a [Session.manifestName] manifest,
/// one 32-bit-float WAV per layer, and a `mixdown.wav`. This repository only
/// does file I/O plus the engine READS a save needs (snapshot + loop PCM);
/// applying a loaded session to the engine is the looper repository's job
/// (the single owner of looper state) — see [read].
class SessionRepository {
  /// Creates a [SessionRepository] capturing from [_engine].
  ///
  /// [_sessionsRoot] resolves the `sessions/` root directory the catalog
  /// ([listSessions] / [bundlePathOf] / [renameSession] / [deleteSession] and
  /// the rest) operates under; it is optional so the path-addressed
  /// save/read flow needs no root. The catalog methods throw [StateError]
  /// when it is absent. Injecting a resolver keeps the catalog testable
  /// (point it at a temp dir). [_now] stamps new bundle ids ([newSessionId]);
  /// injectable for deterministic tests.
  ///
  /// [_clearPollInterval]/[_clearPollAttempts] bound how long a save/export waits
  /// for queued commands and in-flight overdub layers to settle before
  /// capturing. Tests can shrink
  /// these. [syncDirectory] flushes the parent directory after a swap, and
  /// each repository keeps the function it was given. [_storageIo] makes the
  /// engine's digest, without an engine.
  new({
    required this._engine,
    required this._guards,
    required void Function(String path) syncDirectory,
    this._sessionsRoot,
    this._now = DateTime.now,
    this._clearPollInterval = const Duration(milliseconds: 8),
    this._clearPollAttempts = 64,
    this._storageIo = const NativeStorageIo(),
  }) : _directorySync = syncDirectory;

  final AudioEngine _engine;

  /// What the console's controls and its sessions share: the signal that a
  /// session loaded, the release of held momentaries, and the session
  /// commands.
  final SessionControls controls = SessionControls();

  /// Directory durability for this repository. Saves and recovery run through
  /// static methods, so each call carries this function. A later repository
  /// does not replace it.
  final void Function(String path) _directorySync;
  final Future<String> Function()? _sessionsRoot;
  final DateTime Function() _now;
  final Duration _clearPollInterval;
  final int _clearPollAttempts;
  final StorageIo _storageIo;

  /// The app's one guard table (accepted behaviour 6.12). A save holds a
  /// `sessionWrite` guard on its bundle while it writes, so a second write
  /// of the same bundle and a shutdown are refused at their commits, and the
  /// save itself is refused once a shutdown has begun.
  final GuardRegistry _guards;

  /// What a refusal names a session write by.
  static const String writePurpose = 'saving a session';

  /// The mixdown filename within a session bundle.
  static const String mixdownName = 'mixdown.wav';

  // ---- the session catalog ----
  //
  // `sessions/[<folder>/]<id>/` bundles. A bundle's directory name is its
  // identity ([SessionId]); its display name is manifest metadata. A directory
  // without a manifest is a folder (one level only), unless it holds layer
  // WAVs or a mixdown, in which case it is an interrupted save and belongs to
  // nobody here. The filesystem is the only index. These methods never touch
  // the path-addressed read/save below — the bloc layer resolves an id to a
  // path via [bundlePathOf] and feeds that into those.

  Future<String> _rootPath() async {
    final resolver = _sessionsRoot;
    if (resolver == null) {
      throw StateError('SessionRepository has no sessionsRoot configured');
    }
    final root = await resolver();
    _recoverInterruptedSwaps(
      Directory(root),
      inFlight: _staging,
      sync: _directorySync,
    );
    return root;
  }

  static bool _isBundle(String path) =>
      File('$path/${Session.manifestName}').existsSync();

  /// A manifest-less directory holding what a save writes is a save that
  /// never reached its manifest, not a folder: it is listed nowhere and left
  /// alone.
  static bool _isInterruptedSave(Directory dir) {
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      final name = _basename(entity.path);
      if (name == mixdownName || _layerFilePattern.hasMatch(name)) return true;
    }
    return false;
  }

  static bool _isFolder(Directory dir) =>
      !_isTransient(_basename(dir.path)) &&
      !_isBundle(dir.path) &&
      !_isInterruptedSave(dir) &&
      !_isReservation(dir);

  /// An empty directory named like a minted id is a reservation
  /// ([newSessionId]): a save in flight, or one a crash or a failed copy left
  /// behind. It is no folder, so it never shows as a chip.
  static bool _isReservation(Directory dir) =>
      isMintedSessionId(_basename(dir.path)) && dir.listSync().isEmpty;

  static String _requireId(SessionId id) {
    if (!isValidSessionId(id)) {
      throw ArgumentError.value(id, 'id', 'not a valid session id');
    }
    return id;
  }

  static String _requireName(String name, String argument) {
    final slug = sessionSlug(name);
    if (slug == null) {
      throw ArgumentError.value(name, argument, 'not a valid session name');
    }
    return slug;
  }

  /// The bundle directory holding [id], at the root or one folder down, or
  /// `null` when no bundle has that id.
  String? _locate(String root, SessionId id) {
    if (_isBundle('$root/$id')) return '$root/$id';
    final dir = Directory(root);
    if (!dir.existsSync()) return null;
    for (final entity in dir.listSync()) {
      if (entity is Directory &&
          _isFolder(entity) &&
          _isBundle('${entity.path}/$id')) {
        return '${entity.path}/$id';
      }
    }
    return null;
  }

  /// Resolves [id]'s bundle directory: where it lives today, or `root/<id>`
  /// (Unfiled) for an id that has no bundle yet. Throws [ArgumentError] for
  /// an id that cannot be a directory name.
  Future<String> bundlePathOf(SessionId id) async {
    _requireId(id);
    final root = await _rootPath();
    return _locate(root, id) ?? '$root/$id';
  }

  /// Mints an unused bundle id from the clock, `s-YYYYMMDD-HHMMSS`, and
  /// reserves it by creating its empty bundle directory at the root
  /// (Unfiled). The id takes a `-N` suffix when any directory at the root or
  /// one level down already has that name (a bundle, a folder, an interrupted
  /// save or another reservation), so a same-second Save as and Duplicate, or
  /// a folder named like an id, can never share a directory.
  ///
  /// A caller whose save then fails gives the id back with
  /// [releaseSessionId]; an empty directory would otherwise list as a folder,
  /// and a half-written one would hold the save's name.
  Future<SessionId> newSessionId() async => _reserveId(await _rootPath());

  /// Picks the first free id for this second and creates `parent/<id>`
  /// (`parent` defaults to the root).
  ///
  /// The check and the create are synchronous with no await between them, so
  /// no other catalog call in this isolate can claim the same id in between.
  SessionId _reserveId(String root, {String? parent}) {
    final base = sessionIdFor(_now());
    var candidate = base;
    for (var n = 2; _isTaken(root, candidate); n++) {
      candidate = '$base-$n';
    }
    Directory('${parent ?? root}/$candidate').createSync(recursive: true);
    return candidate;
  }

  /// Whether any entry named [id] exists at the root or inside any directory
  /// directly under it.
  static bool _isTaken(String root, String id) {
    bool exists(String path) =>
        FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound;
    if (exists('$root/$id')) return true;
    final dir = Directory(root);
    if (!dir.existsSync()) return false;
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is Directory && exists('${entity.path}/$id')) return true;
    }
    return false;
  }

  /// Gives back an id [newSessionId] reserved when the save that was meant
  /// to fill it failed: removes its directory with whatever that save wrote
  /// into it, as a failed Duplicate removes its partial copy. Only the
  /// caller that reserved [id] may give it back, and only before its save
  /// has succeeded: everything in the directory is then that save's own,
  /// and the live rig still holds it. A missing id is a no-op.
  Future<void> releaseSessionId(SessionId id) async {
    _requireId(id);
    final dir = Directory('${await _rootPath()}/$id');
    try {
      if (!dir.existsSync()) return;
      // The manifest first: whatever a failure leaves after it is a hidden
      // interrupted save, never a bundle still holding the name.
      final manifest = File('${dir.path}/${Session.manifestName}');
      if (manifest.existsSync()) manifest.deleteSync();
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // The caller's own failure is the one to report.
    }
  }

  /// Lists every bundle under the root and one folder down, newest save
  /// first (unknown dates last, then by name). A bundle whose manifest does
  /// not decode still lists, flagged [SessionSummary.unreadable]; an
  /// interrupted save lists nowhere. Empty when the root does not exist yet.
  Future<List<SessionSummary>> listSessions() async {
    final root = Directory(await _rootPath());
    if (!root.existsSync()) return const [];
    final out = <SessionSummary>[];
    for (final entity in root.listSync()) {
      if (entity is! Directory) continue;
      if (_isTransient(_basename(entity.path))) continue;
      if (_isBundle(entity.path)) {
        out.add(_summaryOf(entity, folder: null));
        continue;
      }
      if (_isInterruptedSave(entity)) continue;
      final folder = _basename(entity.path);
      for (final child in entity.listSync()) {
        if (child is Directory &&
            !_isTransient(_basename(child.path)) &&
            _isBundle(child.path)) {
          out.add(_summaryOf(child, folder: folder));
        }
      }
    }
    out.sort(_newestFirst);
    return out;
  }

  static int _newestFirst(SessionSummary a, SessionSummary b) {
    final at = a.modifiedAt;
    final bt = b.modifiedAt;
    if (at != null && bt != null && at != bt) return bt.compareTo(at);
    if (at == null && bt != null) return 1;
    if (at != null && bt == null) return -1;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  }

  /// The catalog row for the bundle at [dir]: a lenient read of its manifest
  /// as a JSON map, never through [Session.fromJson], so a bundle this build
  /// cannot load is still listed.
  SessionSummary _summaryOf(Directory dir, {required String? folder}) {
    final id = _basename(dir.path);
    final manifest = File('${dir.path}/${Session.manifestName}');
    final modifiedAt = _manifestModifiedAt(manifest);
    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(manifest.readAsStringSync());
      if (decoded is Map<String, dynamic>) json = decoded;
    } on Object {
      json = null;
    }
    if (json == null) {
      return SessionSummary(
        id: id,
        name: id,
        folder: folder,
        modifiedAt: modifiedAt,
        unreadable: true,
      );
    }
    return SessionSummary(
      id: id,
      name: _displayName(json['name'], id),
      folder: folder,
      modifiedAt: modifiedAt,
      trackCount: _lengthOf(json['tracks']),
      populatedChannels: _channelsOf(json['tracks']),
      tempoBpm: _doubleOf(json['tempoBpm'], 0),
      tsNum: _intOf(json['tsNum'], 4),
      tsDen: _intOf(json['tsDen'], 4),
      fxCount: _fxCountOf(json),
      looperMode: _looperModeOf(json['looperMode']),
    );
  }

  /// The looper mode a manifest names, or null for a name this build does
  /// not know: the row then says nothing about the mode.
  static LooperMode? _looperModeOf(Object? raw) {
    for (final mode in LooperMode.values) {
      if (mode.name == raw) return mode;
    }
    return null;
  }

  static String _displayName(Object? raw, String fallback) {
    if (raw is! String) return fallback;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? fallback : trimmed;
  }

  static int _lengthOf(Object? raw) => raw is List ? raw.length : 0;

  static List<int> _channelsOf(Object? raw) => raw is! List
      ? const []
      : [
          for (final track in raw)
            if (track is Map<String, dynamic> && track['channel'] is num)
              (track['channel'] as num).toInt(),
        ];

  static double _doubleOf(Object? raw, double fallback) =>
      raw is num && raw.isFinite ? raw.toDouble() : fallback;

  static int _intOf(Object? raw, int fallback) =>
      raw is num && raw.isFinite ? raw.toInt() : fallback;

  /// Effect entries across every chain stage the manifest carries.
  ///
  /// The one place this package looks inside a chain string, and only as far
  /// as counting its entries: the envelope is `{"entries": [...]}` or a bare
  /// array (`docs/formats/session-bundle-format.md`), and the Library's row
  /// shows the count. Anything else reads as zero.
  static int _fxCountOf(Map<String, dynamic> json) {
    // `masterChain` is the older schemas' spelling of a bus-stage chain.
    var count =
        _chainEntries(json['allTracksChain']) +
        _chainEntries(json['masterChain']);
    for (final key in const [
      'laneChains',
      'monitors',
      'trackChains',
      'outputChains',
    ]) {
      final chains = json[key];
      if (chains is! List) continue;
      for (final chain in chains) {
        if (chain is Map<String, dynamic>) {
          count += _chainEntries(chain['encoded']);
        }
      }
    }
    return count;
  }

  static int _chainEntries(Object? encoded) {
    if (encoded is! String || encoded.isEmpty) return 0;
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is List) return decoded.length;
      if (decoded is Map<String, dynamic>) {
        final entries = decoded['entries'];
        return entries is List ? entries.length : 0;
      }
    } on FormatException {
      return 0;
    }
    return 0;
  }

  /// The manifest's mtime — the moment the session was last SAVED, which is
  /// what the Library's date column claims. Null on a stat failure rather than
  /// epoch: a wrong "1 Jan 1970" is worse than no date.
  static DateTime? _manifestModifiedAt(File manifest) {
    try {
      return manifest.lastModifiedSync();
    } on FileSystemException {
      return null;
    }
  }

  /// The decoded manifest and derived facts for a preview panel — the
  /// setup (looper mode, loop length, the stored chains by place) and the
  /// populated tracks, bars, layers, mutes, effect counts — with no audio
  /// read. Throws the typed [SessionException]s a load would, and
  /// [StateError] for an id with no bundle.
  Future<SessionPreview> readPreview(SessionId id) async {
    _requireId(id);
    final root = await _rootPath();
    final path = _locate(root, id);
    if (path == null) throw StateError('no session with id "$id"');
    final dir = Directory(path);
    final folder = dir.parent.path == root ? null : _basename(dir.parent.path);
    final summary = _summaryOf(dir, folder: folder);
    final (:session, :conversion) = decodeSessionManifest(
      await File('$path/${Session.manifestName}').readAsString(),
    );
    final laneFx = <int, int>{};
    for (final chain in session.laneChains) {
      laneFx[chain.channel] =
          (laneFx[chain.channel] ?? 0) + _chainEntries(chain.encoded);
    }
    for (final chain in session.trackChains) {
      laneFx[chain.channel] =
          (laneFx[chain.channel] ?? 0) + _chainEntries(chain.encoded);
    }
    final tracks = <SessionPreviewTrack>[];
    for (final track in session.tracks) {
      if (track.lanes.isEmpty) continue;
      final lane0 = track.lanes.first;
      final live = lane0.undoCount < lane0.layers.length
          ? lane0.layers[lane0.undoCount].file
          : lane0.layers.last.file;
      tracks.add(
        SessionPreviewTrack(
          channel: track.channel,
          lengthFrames: track.lengthFrames,
          baseLengthFrames: session.baseLengthFrames,
          bars: _barsOf(
            frames: track.lengthFrames,
            sampleRate: session.sampleRate,
            tempoBpm: session.tempoBpm,
            tsNum: session.tsNum,
            tsDen: session.tsDen,
          ),
          layers: lane0.undoCount + 1,
          muted: track.lanes.every((lane) => lane.muted),
          fxCount: laneFx[track.channel] ?? 0,
          liveLayerFile: live,
        ),
      );
    }
    tracks.sort((a, b) => a.channel.compareTo(b.channel));
    return SessionPreview(
      summary: summary,
      tracks: tracks,
      fxCount: summary.fxCount,
      sampleRate: session.sampleRate,
      trackNames: (conversion?.fromVersion ?? Session.formatVersion) < 24
          ? null
          : session.trackNames,
      hasMixdown: File('$path/$mixdownName').existsSync(),
      looperMode: session.looperMode,
      loopBars: session.loopBars,
      inputChains: [
        for (final monitor in [
          ...session.monitors,
        ]..sort((a, b) => a.input.compareTo(b.input)))
          if (monitor.encoded.isNotEmpty) monitor.encoded,
      ],
      trackChains: [
        for (final chain
            in [...session.laneChains]..sort(
              (a, b) => a.channel != b.channel
                  ? a.channel.compareTo(b.channel)
                  : a.lane.compareTo(b.lane),
            ))
          if (chain.encoded.isNotEmpty) chain.encoded,
        for (final chain in [
          ...session.trackChains,
        ]..sort((a, b) => a.channel.compareTo(b.channel)))
          if (chain.encoded.isNotEmpty) chain.encoded,
      ],
      allTracksChain: session.allTracksChain,
      outputChains: [
        for (final chain in [
          ...session.outputChains,
        ]..sort((a, b) => a.bus.compareTo(b.bus)))
          if (chain.encoded.isNotEmpty) chain.encoded,
      ],
    );
  }

  /// Starts the Library's preview of the saved session [id] (plan D10): its
  /// `mixdown.wav` through the engine's audition voice on every enabled output,
  /// decoded off the UI isolate by the engine's one decoder, at most
  /// two minutes of it ([AuditionStart.truncated] says when the
  /// file is longer). A session with no mixdown is refused with
  /// [EngineResult.invalid] and nothing reaches the engine. Never loads the
  /// session. [stillWanted] is handed to the engine: a start the caller
  /// withdrew while it decoded never reaches the voice
  /// ([AuditionStart.cancelled]).
  Future<AuditionStart> startAudition(
    SessionId id, {
    bool Function()? stillWanted,
  }) async {
    _requireId(id);
    final path = _locate(await _rootPath(), id);
    if (path == null) {
      return const AuditionStart(result: EngineResult.invalid);
    }
    final mixdown = '$path/$mixdownName';
    if (!File(mixdown).existsSync()) {
      return const AuditionStart(result: EngineResult.invalid);
    }
    return (await _engine.auditionStartFile(
      mixdown,
      stillWanted: stillWanted,
    )).toRepo;
  }

  /// Silences the Library's preview at the next block.
  EngineResult stopAudition() => _engine.auditionStop().toRepo;

  /// The preview as the engine last reported it; a length of 0 means none
  /// plays (it ended, was stopped, or a device reopen or a performance arm
  /// ended it).
  AuditionState auditionState() => _engine.auditionState().toRepo;

  /// [buckets] absolute peaks over [track]'s lane-0 live layer in the saved
  /// session [id], streamed off the UI isolate through the app's one decoder,
  /// or null when the layer cannot be read (plan D11: the lane then draws its
  /// length only).
  Future<Float32List?> readPeaks(
    SessionId id,
    SessionPreviewTrack track, {
    int buckets = 256,
  }) async {
    _requireId(id);
    final path = _locate(await _rootPath(), id);
    if (path == null || !_layerFilePattern.hasMatch(track.liveLayerFile)) {
      return null;
    }
    final layer = '$path/${track.liveLayerFile}';
    if (!File(layer).existsSync()) return null;
    return await _engine.filePeaks(layer, buckets: buckets);
  }

  /// The saved bundle [id]'s mixdown, read from its WAV header, or null when
  /// the bundle has none (an empty session) or its header does not read
  /// (#1178 Part 7: the Audio tab lists sessions with a mixdown).
  Future<SessionMixdown?> mixdownOf(SessionId id) async {
    _requireId(id);
    final path = _locate(await _rootPath(), id);
    if (path == null) return null;
    return _readMixdownHeader(File('$path/$mixdownName'));
  }

  /// [buckets] absolute peaks over the saved bundle [id]'s mixdown, streamed
  /// off the UI isolate through the engine's one decoder, or null when there
  /// is none or it does not read.
  Future<Float32List?> readMixdownPeaks(
    SessionId id, {
    int buckets = 256,
  }) async {
    _requireId(id);
    final path = _locate(await _rootPath(), id);
    if (path == null) return null;
    final mixdown = '$path/$mixdownName';
    if (!File(mixdown).existsSync()) return null;
    return await _engine.filePeaks(mixdown, buckets: buckets);
  }

  /// The canonical 44-byte header [WavCodec] writes: `RIFF`/`WAVE`, `fmt `
  /// with the channels, rate and bit depth, then `data` and its size.
  static SessionMixdown? _readMixdownHeader(File file) {
    final Uint8List head;
    final int length;
    try {
      if (!file.existsSync()) return null;
      length = file.lengthSync();
      final raf = file.openSync();
      try {
        head = raf.readSync(44);
      } finally {
        raf.closeSync();
      }
    } on FileSystemException {
      return null;
    }
    if (head.length < 44) return null;
    String tag(int at) => String.fromCharCodes(head.sublist(at, at + 4));
    if (tag(0) != 'RIFF' || tag(8) != 'WAVE' || tag(36) != 'data') {
      return null;
    }
    final view = ByteData.sublistView(head);
    final channels = view.getUint16(22, Endian.little);
    final sampleRate = view.getUint32(24, Endian.little);
    final bits = view.getUint16(34, Endian.little);
    final dataBytes = view.getUint32(40, Endian.little);
    final frameBytes = channels * bits ~/ 8;
    if (frameBytes <= 0 || sampleRate <= 0) return null;
    return SessionMixdown(
      frames: dataBytes ~/ frameBytes,
      sampleRate: sampleRate,
      bytes: length,
    );
  }

  /// Whole bars at the saved tempo and signature, or 0 without a tempo.
  static int _barsOf({
    required int frames,
    required int sampleRate,
    required double tempoBpm,
    required int tsNum,
    required int tsDen,
  }) {
    if (tempoBpm <= 0 || sampleRate <= 0 || tsNum <= 0 || tsDen <= 0) return 0;
    final framesPerBeat = sampleRate * 60 / tempoBpm * (4 / tsDen);
    return (frames / (framesPerBeat * tsNum)).round();
  }

  /// The smallest `"<prefix> N"` (N from 1) no catalog name carries,
  /// compared case-insensitively so an automatic name never differs from an
  /// existing one by case alone. This only skips numbers and never refuses;
  /// a name the player picks collides case-sensitively ([_requireFreeName]).
  Future<String> nextAutomaticName(String prefix) async =>
      automaticNameAfter(prefix, await listSessions());

  /// [nextAutomaticName] over [catalog], a listing already read.
  static String automaticNameAfter(
    String prefix,
    Iterable<SessionSummary> catalog,
  ) {
    final taken = {for (final s in catalog) s.name.toLowerCase()};
    for (var n = 1; ; n++) {
      final candidate = '$prefix $n';
      if (!taken.contains(candidate.toLowerCase())) return candidate;
    }
  }

  /// Throws [SessionNameCollision] when another session already carries
  /// exactly [slug]. [except] is the id allowed to carry it.
  ///
  /// Case-sensitive, as the appliance has always been: a name used to be a
  /// directory on case-sensitive ext4, so `Song` and `song` could both be
  /// saved and existing installs may hold such pairs. Refusing them now would
  /// turn a Save as that used to work into an error (rule 1, preserve
  /// existing installs).
  Future<void> _requireFreeName(String slug, {SessionId? except}) async {
    for (final s in await listSessions()) {
      if (s.id != except && s.name == slug) {
        throw SessionNameCollision(slug: slug);
      }
    }
  }

  /// Rewrites the manifest's `name` and nothing else; the bundle's identity
  /// and every WAV stay as they are. Throws [SessionNameCollision] when
  /// another session carries the name and [ArgumentError] for an invalid
  /// name. Renaming a session to its own name, or a missing id, is a no-op.
  Future<void> renameSession(SessionId id, String name) async {
    _requireId(id);
    final slug = _requireName(name, 'name');
    final root = await _rootPath();
    final path = _locate(root, id);
    if (path == null) return;
    final current = _summaryOf(Directory(path), folder: null).name;
    if (current == slug) return;
    await _requireFreeName(slug, except: id);
    final manifest = '$path/${Session.manifestName}';
    _writeManifestNamed(from: manifest, to: manifest, name: slug);
  }

  /// Writes the manifest at [from] to [to] carrying [name], atomically: the
  /// new manifest is written and flushed to a sibling temp file, then
  /// renamed into place, so a power cut leaves the old manifest (or none)
  /// or the new one at [to], never a torn file that would make the session
  /// unopenable.
  static void _writeManifestNamed({
    required String from,
    required String to,
    required String name,
  }) {
    final json =
        jsonDecode(File(from).readAsStringSync()) as Map<String, dynamic>;
    json['name'] = name;
    final temp = File('$to.tmp');
    try {
      temp
        ..writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(json),
          flush: true,
        )
        ..renameSync(to);
    } on Object {
      if (temp.existsSync()) temp.deleteSync();
      rethrow;
    }
  }

  /// Copies the bundle [from] to a new bundle beside it (same folder) under
  /// a fresh id, carrying [name] in the copy's own manifest. Returns the new
  /// id. Throws [SessionNameCollision] when a session already carries [name],
  /// [ArgumentError] for an invalid name, and [StateError] when [from] has no
  /// bundle. The copy is independent — editing it never touches [from].
  Future<SessionId> duplicateSession(SessionId from, String name) async {
    _requireId(from);
    final slug = _requireName(name, 'name');
    final root = await _rootPath();
    final source = _locate(root, from);
    if (source == null) throw StateError('no session with id "$from"');
    await _requireFreeName(slug);
    final parent = Directory(source).parent.path;
    final id = _reserveId(root, parent: parent);
    final target = Directory('$parent/$id');
    try {
      // The manifest goes last: until it lands, the copy is a manifest-less
      // directory of layer WAVs, an interrupted save that lists nowhere, so
      // a power cut mid-copy never lists a half copy (D2).
      _copyDirSync(
        Directory(source),
        target,
        skip: const {Session.manifestName, '${Session.manifestName}.tmp'},
      );
      _writeManifestNamed(
        from: '$source/${Session.manifestName}',
        to: '${target.path}/${Session.manifestName}',
        name: slug,
      );
      debugOnDuplicateWrite?.call('${target.path}/${Session.manifestName}');
    } on Object {
      // Everything in the reserved directory is this copy's own: remove it,
      // so a failed Duplicate leaves neither a half bundle under the
      // source's name nor an empty reservation. The source is untouched.
      if (target.existsSync()) target.deleteSync(recursive: true);
      rethrow;
    }
    return id;
  }

  /// Every file of the saved bundle [id], relative to its directory, the
  /// manifest last (#1178 Part 8: what `Back up to USB` copies). That is the
  /// manifest, every layer and the mixdown, and whatever else the bundle
  /// keeps (a foreign file a save carried, an older schema's original
  /// manifest or folder), so a backup restores to the same bundle. A
  /// manifest still being written (`session.json.tmp`) is left out. Throws
  /// [StateError] when there is no bundle [id].
  Future<List<String>> bundleFiles(SessionId id) async {
    _requireId(id);
    final path = _locate(await _rootPath(), id);
    if (path == null) throw StateError('no session with id "$id"');
    return [..._bundleFilesAt(path), Session.manifestName];
  }

  /// Every file under the bundle at [path], relative to it and sorted, but
  /// for its manifest and one still being written.
  static List<String> _bundleFilesAt(String path) =>
      [
          for (final entity in Directory(path).listSync(recursive: true))
            if (entity is File) entity.path.substring(path.length + 1),
        ]
        ..removeWhere(
          (f) =>
              f == Session.manifestName || f == '${Session.manifestName}.tmp',
        )
        ..sort();

  /// The backups under [root] (a drive's `Segno/Sessions/`), newest save
  /// first, each read as leniently as the catalog reads its own: a backup
  /// whose manifest does not decode is listed [SessionSummary.unreadable].
  /// The summary's id is the backup's directory name. Directories without a
  /// manifest and hidden ones (a copy still being assembled) are left out;
  /// a missing or unreadable [root] lists nothing.
  List<SessionSummary> listBackups(String root) {
    final List<FileSystemEntity> entries;
    try {
      entries = Directory(root).listSync();
    } on FileSystemException {
      return const [];
    }
    return [
      for (final entity in entries)
        if (entity is Directory &&
            !_basename(entity.path).startsWith('.') &&
            _isBundle(entity.path))
          _summaryOf(entity, folder: null),
    ]..sort(_newestFirst);
  }

  /// Copies the backup bundle at [source] into the catalog as a new,
  /// independent session (#1178 Part 8, pen 34 `Restored session
  /// selected`) and returns its id. The copy gets a fresh id
  /// ([newSessionId]'s rule) at the root, Unfiled, and keeps the backup's
  /// name, or `<name> (2)`, `(3)`... when a session already carries it.
  /// Nothing reaches the engine; the live rig and every other bundle are
  /// untouched.
  ///
  /// The files copy one at a time off the UI isolate, so the screen keeps
  /// drawing and other catalog calls run meanwhile. The copy fills a staged
  /// `<id>.saving` directory, which no catalog call lists, and takes its
  /// name in one rename once its manifest, carrying the name, is written. A
  /// power cut leaves the staged directory, which the next catalog read
  /// removes, never a half session, and a failure removes the copy. It holds
  /// a `sessionWrite` guard on the new bundle while it writes the manifest
  /// and the name, so it is refused during a shutdown; the caller holds the
  /// drive for the copy.
  ///
  /// Throws [ArgumentError] when [source] is not a bundle, [GuardRefused]
  /// when the guard table forbids the write and [FileSystemException] when
  /// the backup is replaced while it copies.
  Future<SessionId> restoreFrom(String source) async {
    if (!_isBundle(source)) {
      throw ArgumentError.value(source, 'source', 'not a session bundle');
    }
    final name = _summaryOf(Directory(source), folder: null).name;
    final restore = _runningRestore = (
      name: name,
      session: _copyRestored(source, name),
    );
    try {
      return await restore.session;
    } finally {
      if (_runningRestore == restore) _runningRestore = null;
    }
  }

  /// The restore copying now, or null. It outlives the page that started it,
  /// so a Library opened meanwhile can show it and wait for it.
  RunningRestore? get runningRestore => _runningRestore;
  RunningRestore? _runningRestore;

  Future<SessionId> _copyRestored(String source, String name) async {
    final root = await _rootPath();
    final id = _reserveId(root);
    final target = Directory('$root/$id');
    final staging = Directory('${target.path}$_stagingSuffix');
    OperationGuard? guard;
    _staging.add(staging.path);
    try {
      staging.createSync();
      final sourceManifest = File('$source/${Session.manifestName}');
      final before = sourceManifest.readAsStringSync();
      for (final file in _bundleFilesAt(source)) {
        final copy = File('${staging.path}/$file');
        copy.parent.createSync(recursive: true);
        await File('$source/$file').copy(copy.path);
        // On the device before the rename lists it, as a save's layers are.
        final written = await copy.open(mode: FileMode.append);
        try {
          await written.flush();
        } finally {
          await written.close();
        }
        debugOnDuplicateWrite?.call(copy.path);
      }
      // A backup replaced on the drive meanwhile would mix two versions.
      if (sourceManifest.readAsStringSync() != before) {
        throw FileSystemException('backup changed while it copied', source);
      }
      // Only now is a session written: the copy is no one else's to see, and
      // another session may open while it runs.
      guard = _guards.enter(
        GuardKind.sessionWrite,
        GuardScope.internal(item: target.path),
        purpose: name,
      );
      final manifest = '${staging.path}/${Session.manifestName}';
      _writeManifestNamed(
        from: sourceManifest.path,
        to: manifest,
        // Read after the copy: a save may have taken the name meanwhile.
        name: await _freeRestoredName(name),
      );
      debugOnDuplicateWrite?.call(manifest);
      // Onto the empty reservation, which the rename replaces.
      staging.renameSync(target.path);
      _syncDirectory(root, _directorySync);
    } on Object {
      for (final dir in [staging, target]) {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      }
      rethrow;
    } finally {
      _staging.remove(staging.path);
      guard?.release();
    }
    return id;
  }

  /// [name], or the first `<name> (n)` from 2 no session carries exactly.
  Future<String> _freeRestoredName(String name) async {
    final taken = {for (final s in await listSessions()) s.name};
    if (!taken.contains(name)) return name;
    for (var n = 2; ; n++) {
      final candidate = '$name ($n)';
      if (!taken.contains(candidate)) return candidate;
    }
  }

  /// Called with each path a Duplicate has just written, in order, so a
  /// test can see what a power cut at that moment would leave behind.
  @visibleForTesting
  static void Function(String path)? debugOnDuplicateWrite;

  /// Recursively copies [src] to [dst] (files + nested folders), leaving out
  /// the top-level entries named in [skip]. The catalog bundles are
  /// shallow, but this stays correct for any nesting.
  static void _copyDirSync(
    Directory src,
    Directory dst, {
    Set<String> skip = const {},
  }) {
    dst.createSync(recursive: true);
    for (final entity in src.listSync()) {
      final name = _basename(entity.path);
      if (skip.contains(name)) continue;
      if (entity is Directory) {
        _copyDirSync(entity, Directory('${dst.path}/$name'));
      } else if (entity is File) {
        entity.copySync('${dst.path}/$name');
        debugOnDuplicateWrite?.call('${dst.path}/$name');
      }
    }
  }

  /// Deletes the bundle [id] wherever it sits. A missing id is a no-op.
  Future<void> deleteSession(SessionId id) async {
    _requireId(id);
    final path = _locate(await _rootPath(), id);
    if (path != null) Directory(path).deleteSync(recursive: true);
  }

  /// Moves the bundle [id] into [folder], or to the root (Unfiled) when
  /// [folder] is null. Throws [ArgumentError] when the folder does not exist.
  /// A move to where the bundle already is, or of a missing id, is a no-op.
  Future<void> moveSession(SessionId id, {String? folder}) async {
    _requireId(id);
    final root = await _rootPath();
    final path = _locate(root, id);
    if (path == null) return;
    final String parent;
    if (folder == null) {
      parent = root;
    } else {
      final slug = _requireName(folder, 'folder');
      final dir = Directory('$root/$slug');
      if (!dir.existsSync() || !_isFolder(dir)) {
        throw ArgumentError.value(folder, 'folder', 'no such folder');
      }
      parent = dir.path;
    }
    final target = '$parent/$id';
    if (target == path) return;
    Directory(path).renameSync(target);
  }

  /// The one-level folders under the root, sorted case-insensitively.
  Future<List<String>> listFolders() async {
    final root = Directory(await _rootPath());
    if (!root.existsSync()) return const [];
    return <String>[
      for (final entity in root.listSync())
        if (entity is Directory && _isFolder(entity)) _basename(entity.path),
    ]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  /// Creates the folder [name] under the root. Throws [SessionNameCollision]
  /// when a folder or bundle already has that directory name and
  /// [ArgumentError] for an invalid name, or one shaped like a session id.
  Future<void> createFolder(String name) async {
    final slug = _requireName(name, 'name');
    if (isMintedSessionId(slug)) {
      // An empty folder with an id's name would read as a reservation.
      throw ArgumentError.value(name, 'name', 'reads as a session id');
    }
    final root = await _rootPath();
    if (Directory('$root/$slug').existsSync()) {
      throw SessionNameCollision(slug: slug, folder: true);
    }
    Directory('$root/$slug').createSync(recursive: true);
  }

  /// Renames the folder [name] to [to]; the sessions inside move with it and
  /// keep their ids. Throws [SessionNameCollision] when a folder or bundle
  /// already has that directory name, [ArgumentError] for an invalid name
  /// (or one shaped like a session id) and for a missing folder. Renaming a
  /// folder to its own name is a no-op.
  Future<void> renameFolder(String name, String to) async {
    final from = _requireName(name, 'name');
    final slug = _requireName(to, 'to');
    if (isMintedSessionId(slug)) {
      throw ArgumentError.value(to, 'to', 'reads as a session id');
    }
    final root = await _rootPath();
    final dir = Directory('$root/$from');
    if (!dir.existsSync() || !_isFolder(dir)) {
      throw ArgumentError.value(name, 'name', 'no such folder');
    }
    if (slug == from) return;
    if (FileSystemEntity.typeSync('$root/$slug', followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw SessionNameCollision(slug: slug, folder: true);
    }
    dir.renameSync('$root/$slug');
  }

  /// Deletes the folder [name]. Throws [SessionFolderNotEmpty] while any
  /// directory inside it holds anything: a bundle, or an interrupted save
  /// the catalog does not list but leaves in place (plan D2). A missing
  /// folder is a no-op.
  Future<void> deleteFolder(String name) async {
    final slug = _requireName(name, 'name');
    final dir = Directory('${await _rootPath()}/$slug');
    if (!dir.existsSync() || !_isFolder(dir)) return;
    for (final child in dir.listSync(followLinks: false)) {
      if (child is Directory && child.listSync().isNotEmpty) {
        throw SessionFolderNotEmpty(folder: slug);
      }
    }
    dir.deleteSync(recursive: true);
  }

  // ---- the Sessions face's list (#1921) ----

  /// The file beside the bundles that holds what the player set for the
  /// Sessions face: the sessions kept off it. The catalog lists directories
  /// only, so it shows nowhere.
  static const String faceListName = 'sessions-face.json';

  /// Called with the written temporary file before it is renamed into
  /// place; a test throws from it to stand for a failed rename.
  @visibleForTesting
  static void Function(String path)? debugOnWriteFaceList;

  /// The sessions the player keeps off the Sessions face. Empty when none
  /// was hidden yet, and when the file does not read: every session is then
  /// on the face, and the next change writes a good file.
  ///
  /// An id that has no bundle any more (its session was deleted) is left
  /// out.
  Future<Set<SessionId>> readHiddenFromFace() async {
    final root = await _rootPath();
    final file = File('$root/$faceListName');
    if (!file.existsSync()) return const {};
    final Object? decoded;
    try {
      decoded = jsonDecode(await file.readAsString());
    } on Object {
      return const {};
    }
    final raw = decoded is Map<String, dynamic> ? decoded['hidden'] : null;
    if (raw is! List || raw.isEmpty) return const {};
    final saved = _bundleIds(root);
    return {
      for (final id in raw)
        if (id is String && saved.contains(id)) id,
    };
  }

  /// The id of every bundle under [root] and one folder down, from one pass
  /// over the directories, without reading a manifest.
  static Set<SessionId> _bundleIds(String root) {
    final dir = Directory(root);
    if (!dir.existsSync()) return const {};
    final ids = <SessionId>{};
    for (final entity in dir.listSync()) {
      if (entity is! Directory || _isTransient(_basename(entity.path))) {
        continue;
      }
      if (_isBundle(entity.path)) {
        ids.add(_basename(entity.path));
        continue;
      }
      for (final child in entity.listSync()) {
        if (child is Directory &&
            !_isTransient(_basename(child.path)) &&
            _isBundle(child.path)) {
          ids.add(_basename(child.path));
        }
      }
    }
    return ids;
  }

  /// Writes [hidden] as the sessions kept off the Sessions face, through a
  /// temporary file and a rename, so a crash leaves either the old file or
  /// the new one.
  Future<void> writeHiddenFromFace(Set<SessionId> hidden) async {
    final root = await _rootPath();
    Directory(root).createSync(recursive: true);
    final temporary = File('$root/$faceListName.tmp');
    try {
      await temporary.writeAsString(
        jsonEncode({'version': 1, 'hidden': hidden.toList()..sort()}),
        flush: true,
      );
      debugOnWriteFaceList?.call(temporary.path);
      await temporary.rename('$root/$faceListName');
    } on Object {
      if (temporary.existsSync()) temporary.deleteSync();
      rethrow;
    }
  }

  /// A new, empty directory to [exportMixdown] or [exportStems] into before
  /// the files are copied to a drive. The caller deletes it with
  /// [deleteExportScratch] however the export ends.
  String createExportScratch() =>
      Directory.systemTemp.createTempSync('segno_export').path;

  /// The names of the files directly in [directory], sorted: the stems
  /// [exportStems] wrote into an export scratch directory.
  List<String> exportedFiles(String directory) => [
    for (final entity in Directory(directory).listSync())
      if (entity is File)
        entity.path.split('/').where((s) => s.isNotEmpty).last,
  ]..sort();

  /// Deletes an export scratch [directory] and everything in it; nothing when
  /// it is gone already.
  void deleteExportScratch(String directory) {
    final scratch = Directory(directory);
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  }

  /// Copies the saved bundle [id]'s `mixdown.wav` to [destinationPath]
  /// (creating its parent). Reads the saved bundle, never the live engine.
  /// Throws [StateError] when the bundle or its mixdown is missing (an empty
  /// session has none).
  Future<void> exportMixdown(SessionId id, String destinationPath) async {
    _requireId(id);
    final path = _locate(await _rootPath(), id);
    if (path == null) throw StateError('no session with id "$id"');
    final source = File('$path/$mixdownName');
    if (!source.existsSync()) {
      throw StateError('session "$id" has no mixdown to export');
    }
    await File(destinationPath).parent.create(recursive: true);
    await source.copy(destinationPath);
  }

  /// Copies every lane's live layer of the saved bundle [id] into
  /// [directory] as `track{c}_lane{l}_L0.wav` — the stems a DAW expects, one
  /// per lane, history dropped — and a live layer's heard image beside it as
  /// `track{c}_lane{l}_L0_heard.wav` (#1713). Reads the saved bundle, never
  /// the live engine. Throws the typed [SessionException]s a load would and
  /// [StateError] when the bundle is missing.
  Future<void> exportStems(SessionId id, String directory) async {
    _requireId(id);
    final path = _locate(await _rootPath(), id);
    if (path == null) throw StateError('no session with id "$id"');
    final session = decodeSessionManifest(
      await File('$path/${Session.manifestName}').readAsString(),
    ).session;
    await Directory(directory).create(recursive: true);
    for (final track in session.tracks) {
      for (final lane in track.lanes) {
        if (lane.layers.isEmpty) continue;
        final live = lane.undoCount < lane.layers.length
            ? lane.layers[lane.undoCount]
            : lane.layers.last;
        final stem = '$directory/track${track.channel}_lane${lane.lane}_L0';
        await File('$path/${live.file}').copy('$stem.wav');
        // What the player heard (#1713), beside the clean take a DAW can
        // re-amp.
        final heard = live.heard;
        final heardStem = File('${stem}_heard.wav');
        if (heard != null) {
          await File('$path/$heard').copy(heardStem.path);
        } else if (heardStem.existsSync()) {
          // An earlier export's heard stem is not this take's.
          await heardStem.delete();
        }
      }
    }
  }

  /// The final path segment of [path] (the folder name), split on either
  /// separator so it is correct on every OS.
  static String _basename(String path) =>
      path.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).last;

  /// Saves the engine's current state to the `.segno` bundle [directory],
  /// writing the manifest, per-track stems, and a mixdown. Returns the saved
  /// [Session] manifest.
  ///
  /// The audio + per-track mix come from the engine snapshot; the effect chains
  /// come from [chains], gathered from the looper repository by the bloc layer
  /// (the live rig — not settings — is the truth being saved). Chains exist
  /// independently of audio, so they are written for every lane / monitor that
  /// has one, regardless of which tracks hold audio.
  ///
  /// [settings] carries the repository-owned musical choices, including
  /// settings for empty tracks and edits made while the engine is stopped.
  ///
  /// [name] is the session's display name, written into the manifest; `null`
  /// leaves the manifest without one (the catalog then shows the directory
  /// name).
  /// [captureStillValid] guards the snapshot boundary after asynchronous
  /// command settlement. Once [_capture] detaches the audio, this save writes
  /// that coherent image even if the device lifecycle changes afterward.
  Future<Session> save(
    String directory, {
    required SessionSettings settings,
    SessionChains chains = const SessionChains(),
    String? name,
    bool Function()? captureStillValid,
  }) async => (await _save(
    directory,
    settings: settings,
    chains: chains,
    name: name,
    captureStillValid: captureStillValid,
  ))!;

  /// Saves as [save] does, unless the write would take recorded audio away
  /// from the bundle already at [directory] (SEG-138): then nothing is
  /// written and the result is null. A save nobody asked for uses this.
  ///
  /// The audio compared is what this save captured, so a clear landing just
  /// before the capture is seen. Audio is lost when a lane the bundle holds
  /// is missing or holds fewer layers, or when a take or layer the bundle was
  /// given is no longer in the rig: recorded over, or undone and then
  /// replaced. A layer the engine dropped itself counts too: the oldest, when
  /// a track's history is full, and a snapped take's length as pressed, once
  /// another track has content. Layers added on top lose nothing.
  ///
  /// What the bundle was given is known from its last [save] or [noteOpened]
  /// in this run; a bundle holding audio that neither covers, or whose
  /// manifest cannot be read, counts as losing it. No audio is read from the
  /// disk to tell.
  Future<Session?> saveKeepingAudio(
    String directory, {
    required SessionSettings settings,
    SessionChains chains = const SessionChains(),
    String? name,
    bool Function()? captureStillValid,
  }) => _save(
    directory,
    settings: settings,
    chains: chains,
    name: name,
    captureStillValid: captureStillValid,
    keepAudio: true,
  );

  Future<Session?> _save(
    String directory, {
    required SessionSettings settings,
    required SessionChains chains,
    required String? name,
    required bool Function()? captureStillValid,
    bool keepAudio = false,
  }) async {
    // Capture intent before any asynchronous audio or file work begins.
    final savedSettings = SessionSettings._detached(settings);
    await _awaitLayersSettled();
    if (captureStillValid?.call() == false) {
      throw StateError('session changed before save capture');
    }
    final captured = _capture(savedSettings);
    if (keepAudio && _wouldLoseAudio(directory, captured)) return null;
    // The commit: the guard is taken where the bundle starts to change, and
    // a refusal leaves it untouched.
    final guard = _guards.enter(
      GuardKind.sessionWrite,
      GuardScope.internal(item: directory),
      purpose: writePurpose,
    );
    try {
      final saved = await _saveCaptured(
        directory,
        captured,
        chains,
        savedSettings,
        name,
      );
      _stored[_basename(directory)] = captured.images;
      return saved;
    } finally {
      guard.release();
    }
  }

  /// The images the bundle of each session saved or opened in this run holds,
  /// by the engine's keys ([AudioEngine.exportImageKeys]) per track; no key
  /// names two contents in the engine's life. By id, so a session moved to a
  /// folder is still known.
  final _stored = <SessionId, Map<int, List<int>>>{};

  /// Records that the rig is what session [id]'s bundle holds, once an Open
  /// has applied it, so [saveKeepingAudio] can tell what the rig still has of
  /// it.
  void noteOpened(SessionId id) {
    final tracks = _engine.snapshot().tracks;
    _stored[id] = {
      for (var i = 0; i < tracks.length; i++)
        if (_isSettled(tracks[i])) i: _engine.exportImageKeys(i),
    };
  }

  /// Whether a save exports [track]: a recording or overdubbing track's
  /// buffer is being written by the audio thread, so exporting it would race.
  static bool _isSettled(TrackSnapshot track) =>
      (track.state == engine.TrackState.playing ||
          track.state == engine.TrackState.stopped) &&
      track.lengthFrames > 0;

  /// Whether writing [captured] over the bundle at [directory] would take
  /// recorded audio away from it, as [saveKeepingAudio] counts it.
  bool _wouldLoseAudio(String directory, _Capture captured) {
    if (!_isBundle(directory)) return false;
    final Session stored;
    try {
      stored = decodeSessionManifest(
        File('$directory/${Session.manifestName}').readAsStringSync(),
      ).session;
    } on Object {
      // What cannot be read cannot be shown to be safe to replace.
      return true;
    }
    final layers = {
      for (final track in captured.tracks)
        for (final lane in track.lanes)
          (track.channel, lane.lane): lane.layers.length,
    };
    if (stored.tracks.any(
      (track) => track.lanes.any(
        (lane) =>
            (layers[(track.channel, lane.lane)] ?? 0) < lane.layers.length,
      ),
    )) {
      return true;
    }
    if (stored.tracks.isEmpty) return false;
    // As many layers as before; whether they are the same ones, only the
    // engine's keys tell.
    final known = _stored[_basename(directory)];
    if (known == null) return true;
    return stored.tracks.any((track) {
      final given = known[track.channel];
      final held = {...?captured.images[track.channel]};
      return given == null ||
          track.lanes.any((lane) => given.length < lane.layers.length) ||
          !given.every(held.contains);
    });
  }

  Future<Session> _saveCaptured(
    String directory,
    _Capture captured,
    SessionChains chains,
    SessionSettings savedSettings,
    String? name,
  ) async {
    final target = Directory(directory);
    // A save over an existing bundle never edits it in place: it writes a
    // whole new bundle beside it and swaps the two, so a failure (a full
    // disk, a power cut) leaves the previous save as it was. A new bundle is
    // written where it goes; until its manifest lands it is a hidden
    // interrupted save.
    final rewrite = _isBundle(directory);
    final dest = rewrite ? Directory('$directory$_stagingSuffix') : target;
    // A catalog read while this save writes must not take its stage for a
    // leftover: the stage is registered before it exists, so no read can
    // find it on disk unregistered, even while it is being created.
    if (rewrite) _staging.add(dest.path);
    final Session session;
    try {
      if (rewrite && dest.existsSync()) dest.deleteSync(recursive: true);
      await dest.create(recursive: true);
      session = await _writeBundle(
        dest.path,
        captured,
        chains,
        savedSettings,
        name,
      );
      if (rewrite) _carryForeignFiles(from: target, to: dest);
    } on Object {
      _staging.remove(dest.path);
      if (rewrite && dest.existsSync()) dest.deleteSync(recursive: true);
      rethrow;
    }
    try {
      if (rewrite) {
        _swapIn(staging: dest, target: target, sync: _directorySync);
      }
    } on Object {
      // The previous save is back in place; the stage is not needed.
      if (dest.existsSync()) dest.deleteSync(recursive: true);
      rethrow;
    } finally {
      _staging.remove(dest.path);
    }
    return session;
  }

  /// The stages of write-backs being written right now, by any repository
  /// in this isolate: they all share the one sessions root.
  static final Set<String> _staging = {};

  /// The sibling a write-back is staged in before it is swapped in.
  static const String _stagingSuffix = '.saving';

  /// The name the previous save takes for the moment of the swap.
  static const String _retiredSuffix = '.old';

  /// Whether [name] is a staged or retired write-back, never a session or a
  /// folder: neither suffix can occur in an id or a folder name, which keep
  /// only letters, digits, spaces, hyphens and underscores.
  static bool _isTransient(String name) =>
      name.endsWith(_stagingSuffix) || name.endsWith(_retiredSuffix);

  /// Called with each file a save has just written, in order, and with the
  /// target before a write-back is swapped in; a test throws from it to
  /// stand for a full disk or a failed write at that moment.
  @visibleForTesting
  static void Function(String path)? debugOnSaveWrite;

  /// Called with each directory a save or a recovery fsyncs, just before the
  /// fsync, so a test can see what is on disk at that moment.
  @visibleForTesting
  static void Function(String path)? debugOnDirectorySync;

  static void _syncDirectory(String path, void Function(String path) sync) {
    debugOnDirectorySync?.call(path);
    sync(path);
  }

  /// Writes the layers, the manifest and the mixdown of [captured] into the
  /// directory [path], each flushed to the device, and prunes layer files
  /// the manifest does not reference.
  Future<Session> _writeBundle(
    String path,
    _Capture captured,
    SessionChains chains,
    SessionSettings settings,
    String? name,
  ) async {
    final written = <String>{};
    final rate = captured.snapshot.sampleRate;
    final tracks = <SessionTrack>[];
    for (final track in captured.tracks) {
      final lanes = <SessionLane>[];
      for (final lane in track.lanes) {
        final layerPcm = captured.laneStems[(track.channel, lane.lane)]!;
        final heardPcm = captured.heardStems[(track.channel, lane.lane)];
        final layers = <SessionLayer>[];
        for (var o = 0; o < lane.layers.length; o++) {
          final layer = lane.layers[o];
          final heard = layer.heard;
          layers.add(
            SessionLayer(
              file: layer.file,
              identity: await _writeLayer(
                path,
                layer.file,
                layerPcm[o],
                rate,
                channels: 1,
              ),
              heard: heard,
              heardIdentity: heard == null
                  ? null
                  : await _writeLayer(
                      path,
                      heard,
                      heardPcm![o],
                      rate,
                      channels: 2,
                    ),
            ),
          );
          written
            ..add(layer.file)
            ..addAll([?heard]);
        }
        lanes.add(lane.withLayers(layers));
      }
      tracks.add(track.withLanes(lanes));
    }

    final session = _sessionFrom(captured, tracks, chains, settings, name);
    await File('$path/${Session.manifestName}').writeAsString(
      const JsonEncoder.withIndent('  ').convert(session.toJson()),
      flush: true,
    );
    debugOnSaveWrite?.call('$path/${Session.manifestName}');

    // The mixdown is the saved preview (Listen) and the mixdown export. An
    // empty mix leaves none: a re-save of an emptied rig must not keep audio
    // the session no longer holds.
    final mix = _mixdown(captured);
    final mixdownFile = File('$path/$mixdownName');
    if (mix.isNotEmpty) {
      await mixdownFile.writeAsBytes(
        WavCodec.encodeFloat32(
          samples: mix,
          sampleRate: captured.snapshot.sampleRate,
          channels: 1,
        ),
        flush: true,
      );
      debugOnSaveWrite?.call(mixdownFile.path);
    } else if (mixdownFile.existsSync()) {
      mixdownFile.deleteSync();
    }
    // The per-track file set is variable (lanes x layers shrink between
    // saves), so a save over files already there would otherwise leave
    // orphaned layer WAVs. The just-written manifest is the source of truth.
    await _pruneOrphanLayers(path, written);
    return session;
  }

  /// Writes one layer image [samples] ([channels] interleaved) as [file] in
  /// the directory [path], flushed to the device, and returns what it holds.
  Future<SessionAudioIdentity> _writeLayer(
    String path,
    String file,
    Float32List samples,
    int sampleRate, {
    required int channels,
  }) async {
    final wav = WavCodec.encodeFloat32(
      samples: samples,
      sampleRate: sampleRate,
      channels: channels,
    );
    final payload = Uint8List.sublistView(wav, WavCodec.headerBytes);
    final digest = await _storageIo.digestBytesInSteps(payload);
    await File('$path/$file').writeAsBytes(wav, flush: true);
    debugOnSaveWrite?.call('$path/$file');
    return SessionAudioIdentity(
      audioId: 'sha256:$digest',
      frames: samples.length ~/ channels,
      sampleRate: sampleRate,
      channels: channels,
    );
  }

  /// Copies into the staged bundle [to] every file of the previous bundle
  /// [from] that a save does not write itself, so a file this build does not
  /// know is kept through a re-save.
  static void _carryForeignFiles({
    required Directory from,
    required Directory to,
  }) {
    // Files an older-schema original names move with it (_keepOriginals).
    final originals = {
      for (final manifest in _originalManifests(from))
        ..._layerFilesOf(File('${from.path}/$manifest').readAsStringSync()),
    };
    for (final entity in from.listSync()) {
      if (entity is! File) continue;
      final name = _basename(entity.path);
      if (originals.contains(name) ||
          name == Session.manifestName ||
          name == '${Session.manifestName}.tmp' ||
          name == mixdownName ||
          _layerFilePattern.hasMatch(name) ||
          _backupManifestPattern.hasMatch(name)) {
        continue;
      }
      entity.copySync('${to.path}/$name');
    }
  }

  /// Replaces [target] with [staging] in two renames: the previous save
  /// steps aside as `<id>.old`, the staged one takes its name, and the old
  /// one is deleted. A failed second rename puts the old one back. A power
  /// cut between the two leaves `<id>.old` and no `<id>`, which
  /// [_recoverInterruptedSwaps] puts back on the next catalog read: the
  /// previous save, whole.
  static void _swapIn({
    required Directory staging,
    required Directory target,
    required void Function(String path) sync,
  }) {
    debugOnSaveWrite?.call(target.path);
    final retired = Directory('${target.path}$_retiredSuffix');
    if (retired.existsSync()) retired.deleteSync(recursive: true);
    target.renameSync(retired.path);
    try {
      // Between the two renames: a test fails the second one here.
      debugOnSaveWrite?.call(staging.path);
      staging.renameSync(target.path);
    } on Object {
      retired.renameSync(target.path);
      _syncDirectory(target.parent.path, sync);
      rethrow;
    }
    // The swap is durable before the save reports success, and before
    // the previous save is retired.
    _syncDirectory(target.parent.path, sync);
    _retire(retired, live: target);
  }

  /// Removes the previous save [retired] once [live] has replaced it, after
  /// moving its kept originals into [live] (see [_keepOriginals]). If that
  /// move fails, [retired] stays for the next catalog read to finish.
  static void _retire(Directory retired, {required Directory live}) {
    try {
      _keepOriginals(from: retired, to: live);
      retired.deleteSync(recursive: true);
    } on FileSystemException {
      // Left for the next catalog read to finish.
    }
  }

  /// Keeps every original of an older schema that the previous save
  /// [from] held, as a whole bundle folder inside [to] that opens on its
  /// own. A backup manifest (`session.v<N>.json`) and, when [from] was
  /// itself never converted, its own older manifest are first each
  /// assembled into a `session.v<N>/` folder inside [from], with the layer
  /// WAVs they name and the manifest last; then every complete folder moves
  /// into [to] in one rename. Moves, never copies: [from] is about to be
  /// deleted.
  ///
  /// Resumable: a folder without its manifest is an assembly a power cut
  /// interrupted, and the manifest it was for is still in [from], so the
  /// next run reuses that folder and finishes it. A folder is only ever
  /// moved whole, so a backup never ends up split across two folders.
  static void _keepOriginals({required Directory from, required Directory to}) {
    for (final name in _originalManifests(from)..sort()) {
      final manifest = File('${from.path}/$name');
      final source = manifest.readAsStringSync();
      // A kept backup assembles under its own name; the bundle's own older
      // manifest under the first backup name its schema has free.
      final stem = name == Session.manifestName
          ? _assemblyStem(from, _versionOf(source)!)
          : name.substring(0, name.length - '.json'.length);
      final folder = Directory('${from.path}/$stem')..createSync();
      for (final file in _layerFilesOf(source)) {
        final layer = File('${from.path}/$file');
        if (layer.existsSync()) layer.renameSync('${folder.path}/$file');
      }
      debugOnKeepOriginal?.call(folder.path);
      manifest.renameSync('${folder.path}/${Session.manifestName}');
    }
    for (final entity in from.listSync()) {
      final name = _basename(entity.path);
      if (entity is Directory &&
          _backupFolderPattern.hasMatch(name) &&
          _isBundle(entity.path)) {
        entity.renameSync('${to.path}/${_freeBackupStem(to, name)}');
      }
    }
  }

  /// Called with each backup folder once its layer files are in and before
  /// its manifest is; a test throws from it to stand for a power cut there.
  @visibleForTesting
  static void Function(String folder)? debugOnKeepOriginal;

  /// The folder in [dir] to assemble a bundle's own schema-[version]
  /// manifest in: an unfinished one (no manifest yet) if there is one, else
  /// the first backup name no file or folder holds.
  static String _assemblyStem(Directory dir, int version) {
    for (var attempt = 1; ; attempt++) {
      final candidate = backupName(version, attempt).replaceAll('.json', '');
      final folder = Directory('${dir.path}/$candidate');
      if (folder.existsSync() && !_isBundle(folder.path)) return candidate;
      if (!folder.existsSync() &&
          !File('${dir.path}/$candidate.json').existsSync()) {
        return candidate;
      }
    }
  }

  /// The older-schema manifests in [dir]: its kept backups and, when it was
  /// never converted, its own `session.json`.
  static List<String> _originalManifests(Directory dir) {
    final names = [
      for (final entity in dir.listSync())
        if (entity is File &&
            _backupManifestPattern.hasMatch(_basename(entity.path)))
          _basename(entity.path),
    ];
    final own = File('${dir.path}/${Session.manifestName}');
    if (own.existsSync()) {
      final version = _versionOf(own.readAsStringSync());
      if (version != null && version < Session.formatVersion) {
        names.add(Session.manifestName);
      }
    }
    return names;
  }

  /// [stem], or the next numbered stem when [dir] already holds it as a
  /// backup file or folder.
  static String _freeBackupStem(Directory dir, String stem) {
    final match = RegExp(r'^session\.v(\d+)(?:\.(\d+))?$').firstMatch(stem)!;
    final version = int.parse(match.group(1)!);
    for (var attempt = int.parse(match.group(2) ?? '1'); ; attempt++) {
      final candidate = backupName(version, attempt).replaceAll('.json', '');
      if (!File('${dir.path}/$candidate.json').existsSync() &&
          !Directory('${dir.path}/$candidate').existsSync()) {
        return candidate;
      }
    }
  }

  /// The layer files a manifest [source] of any schema names.
  static Iterable<String> _layerFilesOf(String source) sync* {
    final Object? json;
    try {
      json = jsonDecode(source);
    } on FormatException {
      return;
    }
    if (json is! Map<String, dynamic>) return;
    for (final track in json['tracks'] as List<dynamic>? ?? const []) {
      if (track is! Map<String, dynamic>) continue;
      final stem = track['stem'];
      if (stem is String) yield stem;
      for (final lane in track['lanes'] as List<dynamic>? ?? const []) {
        if (lane is! Map<String, dynamic>) continue;
        for (final layer in lane['layers'] as List<dynamic>? ?? const []) {
          if (layer is! Map<String, dynamic>) continue;
          if (layer['file'] case final String file) yield file;
          if (layer['heard'] case final String heard) yield heard;
        }
      }
    }
  }

  /// A kept original manifest, `session.v<N>.json` or `session.v<N>.<k>.json`.
  static final RegExp _backupManifestPattern = RegExp(
    r'^session\.v\d+(\.\d+)?\.json$',
  );

  /// A kept original bundle folder, `session.v<N>` or `session.v<N>.<k>`.
  static final RegExp _backupFolderPattern = RegExp(r'^session\.v\d+(\.\d+)?$');

  /// Finishes or undoes write-backs a power cut interrupted, under [dir]
  /// (the root, then one folder down): a retired `<id>.old` with no `<id>`
  /// is put back (the swap never committed), one beside its `<id>` is
  /// deleted (it did), and a staged `<id>.saving` that is not [inFlight] is
  /// deleted (it was never swapped in).
  static void _recoverInterruptedSwaps(
    Directory dir, {
    required Set<String> inFlight,
    required void Function(String path) sync,
    bool folders = true,
  }) {
    if (!dir.existsSync()) return;
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! Directory) continue;
      final path = entity.path;
      try {
        if (path.endsWith(_retiredSuffix)) {
          final live = path.substring(0, path.length - _retiredSuffix.length);
          if (Directory(live).existsSync()) {
            _retire(entity, live: Directory(live));
          } else {
            entity.renameSync(live);
            _syncDirectory(dir.path, sync);
          }
        } else if (path.endsWith(_stagingSuffix)) {
          if (!inFlight.contains(path)) entity.deleteSync(recursive: true);
        } else if (folders && !_isBundle(path)) {
          _recoverInterruptedSwaps(
            Directory(path),
            inFlight: inFlight,
            sync: sync,
            folders: false,
          );
        }
      } on FileSystemException {
        // Tried again on the next catalog read.
      }
    }
  }

  /// A fingerprint of everything [save] would write for the live rig, with
  /// no audio exported and no file touched (plan D7).
  ///
  /// It is the manifest [save] would build from [settings] and [chains],
  /// except that each lane's layer list is replaced by its
  /// track's content revision ([AudioEngine.trackAudioRev]), which changes
  /// on every write to that track's audio. Two equal fingerprints mean a
  /// save would write the same session; any edit to audio, effects, the
  /// mix, routing or settings changes it. Only ever
  /// compared with another fingerprint from this method, never with a
  /// manifest.
  String fingerprint({
    required SessionSettings settings,
    SessionChains chains = const SessionChains(),
  }) {
    final snapshot = _engine.snapshot();
    final tracks = <SessionTrack>[];
    for (var i = 0; i < snapshot.tracks.length; i++) {
      final track = snapshot.tracks[i];
      if (track.state == engine.TrackState.empty) continue;
      // A take in progress is content the next save may hold, so a
      // capturing track reads as changed. Playing and stopped are transport,
      // which a save does not write: a rig that was only played is
      // unchanged.
      final capturing =
          track.state == engine.TrackState.recording ||
          track.state == engine.TrackState.overdubbing;
      final content =
          'rev${_engine.trackAudioRev(i)}${capturing ? ':capturing' : ''}';
      final history = _engine.exportHistory(i).toRepo;
      tracks.add(
        SessionTrack(
          channel: i,
          multiple: track.multiple,
          lengthFrames: track.lengthFrames,
          fadeAmount: track.fade.amount,
          reversed: track.reversed,
          anchorLap: _anchorOf(track),
          transposeSemitones: track.transpose.stored,
          lanes: [
            for (var l = 0; l < track.lanes.length; l++)
              SessionLane(
                lane: l,
                volume:
                    settings.laneMix[(i, l)]?.level ?? track.lanes[l].volume,
                muted: track.lanes[l].muted,
                outputMask: track.lanes[l].outputMask,
                inputChannel: track.lanes[l].inputChannel,
                layers: [SessionLayer(file: content)],
                pan: settings.laneMix[(i, l)]?.imagePan ?? 0,
                balance: settings.laneMix[(i, l)]?.balance ?? 1,
                recordedInput:
                    settings.laneMix[(i, l)]?.recordedInput ??
                    track.lanes[l].inputChannel,
                history: history,
              ),
          ],
        ),
      );
    }
    final session = _sessionFrom(
      _Capture(
        snapshot: snapshot,
        laneStems: const {},
        tracks: tracks,
        trackLevels: const {},
      ),
      tracks,
      chains,
      SessionSettings._detached(settings),
      null,
    );
    return jsonEncode(session.toJson());
  }

  /// The manifest [save] would build from [settings] and [chains], without
  /// its tracks, audio or name, and with no file touched: the settings half
  /// of the live rig, for `New session` to start from (plan D9, through
  /// [Session.forNewLoop]).
  Session liveSession({
    required SessionSettings settings,
    SessionChains chains = const SessionChains(),
  }) => _sessionFrom(
    _Capture(
      snapshot: _engine.snapshot(),
      laneStems: const {},
      tracks: const [],
      trackLevels: const {},
    ),
    const [],
    chains,
    SessionSettings._detached(settings),
    null,
  );

  /// The pattern of a bundle's per-layer WAV filenames
  /// (`track{c}_lane{l}_L{n}.wav`, and `track{c}_lane{l}_L{n}_heard.wav` for
  /// a layer's heard image).
  static final RegExp _layerFilePattern = RegExp(
    r'^track\d+_lane\d+_L\d+(_heard)?\.wav$',
  );

  /// Deletes every layer WAV in [directory] not in the [keep] set — the
  /// orphans a shrinking re-save leaves behind.
  Future<void> _pruneOrphanLayers(String directory, Set<String> keep) async {
    final dir = Directory(directory);
    if (!dir.existsSync()) return;
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      final name = _basename(entity.path);
      if (_layerFilePattern.hasMatch(name) && !keep.contains(name)) {
        entity.deleteSync();
      }
    }
  }

  /// Reads and validates the `.segno` bundle [directory]: decodes the manifest
  /// and every lane's layer WAVs. Pure I/O — the engine is never driven and
  /// nothing is written; the caller (the bloc layer) hands the result to the
  /// looper repository's `applySession`, the one apply path. A manifest from
  /// an older schema is converted in memory with every formerly global
  /// setting at its default; [open] is the load path that keeps the player's.
  Future<SessionBundle> read(String directory) async =>
      (await open(directory)).bundle;

  /// Decodes the layer [file] of the bundle [directory]; one that is missing
  /// or damaged throws [SessionCorruptLayers].
  Future<WavData> _readLayer(
    String directory,
    String file, {
    required int channel,
    required int lane,
  }) async {
    Never corrupt(String reason) => throw SessionCorruptLayers(
      channel: channel,
      lane: lane,
      reason: '$file: $reason',
    );
    try {
      return WavCodec.decodeFloat32(
        await File('$directory/$file').readAsBytes(),
      );
    } on FileSystemException catch (error) {
      corrupt(error.message);
    } on FormatException catch (error) {
      corrupt(error.message);
    }
  }

  /// Reads and validates the `.segno` bundle [directory] for loading, as
  /// [read] does, and converts a manifest written by an older schema in
  /// memory (see [decodeSessionManifest]). [liveSettings] supplies the
  /// player's current settings and is asked only for such a manifest. The
  /// bundle on disk is never touched here: [commitConversion] writes the
  /// conversion back once the caller has loaded it. Every refusal leaves the
  /// bundle byte-identical.
  ///
  /// The stems are raw PCM at the saved rate; loading them on a device running
  /// a different rate would play the session back at the wrong pitch (there is
  /// no resampling), so this refuses with [SessionSampleRateMismatch] rather
  /// than decode something unusable. A session without audio can restore its
  /// settings at any device sample rate.
  Future<OpenedSession> open(
    String directory, {
    FutureOr<SessionSettings> Function()? liveSettings,
  }) async {
    final source = await File('$directory/${Session.manifestName}')
        .readAsString();
    final version = _versionOf(source);
    final live =
        version != null &&
            version < Session.formatVersion &&
            liveSettings != null
        ? await liveSettings()
        : const SessionSettings();
    final (:session, :conversion) = decodeSessionManifest(source, live: live);
    try {
      _validateMusicalGrid(session);
    } on FormatException catch (error) {
      if (conversion == null) rethrow;
      throw SessionUnconvertible(
        version: conversion.fromVersion,
        reason: error.message,
      );
    }

    final current = _engine.snapshot();
    if (session.tracks.isNotEmpty &&
        current.sampleRate > 0 &&
        session.sampleRate > 0 &&
        current.sampleRate != session.sampleRate) {
      throw SessionSampleRateMismatch(
        sessionRate: session.sampleRate,
        deviceRate: current.sampleRate,
      );
    }

    // Decode every lane's layers in ordinal order (undo… live … redo).
    final laneStems = <(int, int), List<Float32List>>{};
    final heardStems = <(int, int), List<Float32List>>{};
    for (final track in session.tracks) {
      List<int>? trackLengths;
      for (final lane in track.lanes) {
        final layers = <Float32List>[];
        final heardLayers = <Float32List>[];
        for (final layer in lane.layers) {
          final clean = (await _readLayer(
            directory,
            layer.file,
            channel: track.channel,
            lane: lane.lane,
          )).samples;
          layers.add(clean);
          final heard = layer.heard;
          if (heard == null) {
            heardLayers.add(Float32List(0));
            continue;
          }
          // The heard image stands frame for frame beside the clean take
          // (#1713); the engine refuses any other import.
          final wav = await _readLayer(
            directory,
            heard,
            channel: track.channel,
            lane: lane.lane,
          );
          if (wav.channels != 2 || wav.frames != clean.length) {
            throw SessionCorruptLayers(
              channel: track.channel,
              lane: lane.lane,
              reason:
                  'heard image $heard is ${wav.channels} channels of '
                  '${wav.frames} frames, not stereo beside ${clean.length}',
            );
          }
          heardLayers.add(wav.samples);
        }
        // Every image is as long as its lineage gives (#1168), and every
        // lane of the track carries the same lengths: refused here, before
        // the rig is cleared, as the engine's finalize would refuse it.
        final lengths = [for (final pcm in layers) pcm.length];
        final reason =
            lane.history.lengthMalformation(lengths) ??
            (trackLengths == null || _sameLengths(lengths, trackLengths)
                ? null
                : 'image lengths $lengths differ from lane '
                      '${track.lanes.first.lane}');
        if (reason != null) {
          throw SessionCorruptLayers(
            channel: track.channel,
            lane: lane.lane,
            reason: reason,
          );
        }
        // The live image is a whole multiple of the base recall commits on
        // (the recorded master of a retimed rig, #1179) or exactly half of it
        // (a Sync division, SEG-200); the engine would read past a
        // shorter slot. A take a retimed rig saved with its own span reads
        // at its own rate over it, so any length laps it. Free and Song keep
        // independent lengths, and a bundle without a base commits no loop.
        final live = lengths.isEmpty ? 0 : lengths[lane.undoCount];
        final retimed =
            session.recordedLengthFrames > 0 && session.recordedTempoBpm > 0;
        final base = retimed
            ? session.recordedLengthFrames
            : session.baseLengthFrames;
        final spanned = retimed && track.spanFrames > 0;
        if (session.looperMode != LooperMode.free &&
            session.looperMode != LooperMode.song &&
            !spanned &&
            base > 0 &&
            live % base != 0 &&
            live * 2 != base) {
          // A quarter was a Sync division before SEG-200 dropped it: the
          // session is whole, it just no longer fits its mode.
          if (live * 4 == base) {
            throw SessionModeMismatch(
              channel: track.channel,
              reason: 'live length $live is a quarter of the base $base',
            );
          }
          throw SessionCorruptLayers(
            channel: track.channel,
            lane: lane.lane,
            reason:
                'live length $live is neither a whole multiple of the '
                'base $base nor half of it',
          );
        }
        trackLengths ??= lengths;
        laneStems[(track.channel, lane.lane)] = layers;
        if (heardLayers.any((pcm) => pcm.isNotEmpty)) {
          heardStems[(track.channel, lane.lane)] = heardLayers;
        }
      }
    }
    return (
      bundle: (session: session, laneStems: laneStems, heardStems: heardStems),
      conversion: conversion,
    );
  }

  /// Writes an opened bundle's [conversion] back to [directory]: the original
  /// manifest is kept byte for byte beside it as `session.v<N>.json` (see
  /// [backupName]), then the converted manifest replaces `session.json`
  /// atomically. Does nothing when the manifest on disk is no longer the one
  /// that was converted. Until the next save the audio files are shared with
  /// the converted manifest, so the backup opens by putting it back as
  /// `session.json`; that save moves the backup and the original layer files
  /// into a `session.v<N>/` folder that opens as a bundle of its own.
  ///
  /// Returns whether the conversion was written: false when the manifest had
  /// changed, so nothing was.
  Future<bool> commitConversion(
    String directory,
    SessionConversion conversion,
  ) async {
    final manifest = File('$directory/${Session.manifestName}');
    if (await manifest.readAsString() != conversion.original) return false;
    await _keepOriginal(directory, conversion.fromVersion, conversion.original);
    await _replaceManifest(
      directory,
      const JsonEncoder.withIndent('  ').convert(conversion.manifest),
    );
    return true;
  }

  /// The backup name for an original manifest of schema [version]: a name no
  /// bundle file uses (`session.json`, `mixdown.wav`, the layer WAVs).
  /// [attempt] numbers further backups when one already holds other bytes.
  @visibleForTesting
  static String backupName(int version, [int attempt = 1]) => attempt == 1
      ? 'session.v$version.json'
      : 'session.v$version.$attempt.json';

  /// Keeps [original] under the first free backup name, or confirms an
  /// existing backup already holds exactly those bytes. Never overwrites.
  Future<void> _keepOriginal(
    String directory,
    int version,
    String original,
  ) async {
    for (var attempt = 1; ; attempt++) {
      final name = backupName(version, attempt);
      final backup = File('$directory/$name');
      final folder = File(
        '$directory/${name.replaceAll('.json', '')}/${Session.manifestName}',
      );
      if (folder.existsSync()) {
        if (await folder.readAsString() == original) return;
        continue;
      }
      if (backup.existsSync()) {
        if (await backup.readAsString() == original) return;
        continue;
      }
      try {
        await backup.create(exclusive: true);
      } on FileSystemException {
        if (backup.existsSync()) continue;
        rethrow;
      }
      await backup.writeAsString(original, flush: true);
      return;
    }
  }

  /// Called with the written temporary manifest before it is renamed into
  /// place; a test throws from it to stand for a failed rename.
  @visibleForTesting
  static void Function(String path)? debugOnReplaceManifest;

  /// Replaces the bundle's manifest with [contents] through a temporary file
  /// and a rename, so a crash leaves either the old or the new manifest.
  Future<void> _replaceManifest(String directory, String contents) async {
    final temporary = File('$directory/${Session.manifestName}.tmp');
    try {
      await temporary.writeAsString(contents, flush: true);
      debugOnReplaceManifest?.call(temporary.path);
      await temporary.rename('$directory/${Session.manifestName}');
    } on Object {
      if (temporary.existsSync()) temporary.deleteSync();
      rethrow;
    }
  }

  /// The integer `version` of a manifest [source], or null when it has none.
  static int? _versionOf(String source) {
    try {
      final json = jsonDecode(source);
      if (json is Map<String, dynamic>) {
        final version = json['version'];
        if (version is int) return version;
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  static void _validateMusicalGrid(Session session) {
    if (session.loopBars < 0 || session.loopBars > 0x7fffffff ~/ 15) {
      throw const FormatException('session contains an invalid bar grid');
    }
    // The beats are the grid; the bars restate them only when whole (#1168).
    final beats = session.loopBeats;
    if (beats < 0 ||
        beats > 0x7fffffff ~/ 15 ||
        session.tsNum <= 0 ||
        session.loopBars !=
            (beats % session.tsNum == 0 ? beats ~/ session.tsNum : 0)) {
      throw const FormatException('session contains an invalid beat grid');
    }

    final validTempo = switch (session.tempoSource) {
      TempoSource.none => session.tempoBpm == 0,
      TempoSource.manual ||
      TempoSource.tapped ||
      TempoSource.derived => session.tempoBpm >= 30 && session.tempoBpm <= 300,
      TempoSource.external => false,
    };
    if (!validTempo) {
      throw const FormatException('session contains an unsupported tempo pair');
    }
  }

  /// Reads the engine snapshot and each settled track's per-lane overdub layers
  /// once.
  ///
  /// Every active lane's full history is exported: the track's history entries
  /// with their kinds (#1164), and per lane the images they name — one per
  /// undo entry, the live buffer, then one per redo entry that is not a Peel
  /// marker (the history is track-wide, so every lane carries the same
  /// images), each at its own length: a length edit's images differ from the
  /// live one (#1168). The split is the engine's raw stack count that comes
  /// with the entries, never the snapshot's `undoDepth`, which reads 0 while a
  /// Clear restore is in flight. A lane whose live buffer is empty is skipped,
  /// and a track left with no lane is dropped.
  _Capture _capture(SessionSettings settings) {
    final snapshot = _engine.snapshot();
    final laneStems = <(int, int), List<Float32List>>{};
    final heardStems = <(int, int), List<Float32List>>{};
    final playsHeard = <(int, int)>{};
    final tracks = <SessionTrack>[];
    final trackLevels = <int, double>{};
    final images = <int, List<int>>{};
    for (var i = 0; i < snapshot.tracks.length; i++) {
      final track = snapshot.tracks[i];
      if (!_isSettled(track)) continue;
      final cap = _loopCapFrames(snapshot);
      _checkLength('track $i length', track.lengthFrames, cap);
      // The kinds name the images (#1164): a redo-side Peel marker holds
      // none, so the image count is not simply undo + 1 + redo.
      final history = _engine.exportHistory(i).toRepo;
      final undoCount = history.undoCount;
      final total = history.imageCount;
      final lanes = <SessionLane>[];
      for (var l = 0; l < track.lanes.length; l++) {
        // The live layer sits at ordinal `undoCount`; skip a lane whose live
        // buffer is empty (nothing recorded on it).
        final live = _engine.exportLayer(i, l, undoCount);
        if (live.isEmpty) continue;
        _checkLength('track $i lane $l live layer', live.length, cap);
        final layerPcm = <Float32List>[];
        final layerHeard = <Float32List>[];
        final layerFiles = <SessionLayer>[];
        for (var ordinal = 0; ordinal < total; ordinal++) {
          final pcm = ordinal == undoCount
              ? live
              : _engine.exportLayer(i, l, ordinal);
          if (pcm.isEmpty) break; // torn history — drop this lane
          _checkLength('track $i lane $l layer $ordinal', pcm.length, cap);
          // The image's heard image (#1713), stereo beside the clean take.
          final heard = _engine.exportLayerHeard(i, l, ordinal);
          _checkLength(
            'track $i lane $l heard layer $ordinal',
            heard.length ~/ 2,
            cap,
          );
          layerPcm.add(pcm);
          layerHeard.add(heard);
          final name = 'track${i}_lane${l}_L$ordinal';
          layerFiles.add(
            SessionLayer(
              file: '$name.wav',
              heard: heard.isEmpty ? null : '${name}_heard.wav',
            ),
          );
        }
        if (layerPcm.length != total) continue;
        laneStems[(i, l)] = layerPcm;
        if (layerHeard.any((pcm) => pcm.isNotEmpty)) {
          heardStems[(i, l)] = layerHeard;
        }
        final laneSnap = track.lanes[l];
        if (laneSnap.heard && laneSnap.source == LaneSource.heard) {
          playsHeard.add((i, l));
        }
        // The lane's mix (slice 3) comes from the looper repository, not
        // the engine: the engine holds the level times the balance and the
        // image plus the track's pan, and neither product can be taken
        // apart again. A lane the settings do not describe falls back to the
        // engine's gain times unity, which plays the same.
        final mix = settings.laneMix[(i, l)];
        lanes.add(
          SessionLane(
            lane: l,
            volume: mix?.level ?? laneSnap.volume,
            muted: laneSnap.muted,
            outputMask: laneSnap.outputMask,
            inputChannel: laneSnap.inputChannel,
            layers: layerFiles,
            pan: mix?.imagePan ?? 0,
            balance: mix?.balance ?? 1,
            recordedInput: mix?.recordedInput ?? laneSnap.inputChannel,
            history: history,
          ),
        );
      }
      if (lanes.isEmpty) continue;
      images[i] = _engine.exportImageKeys(i);
      // Save uses its detached confirmed settings (absence means unity).
      trackLevels[i] = settings.trackLevels[i] ?? 1;
      tracks.add(
        SessionTrack(
          channel: i,
          multiple: track.multiple,
          lengthFrames: track.lengthFrames,
          spanFrames: _spanOf(snapshot, track),
          anchorLap: _anchorOf(track),
          fadeAmount: track.fade.amount,
          reversed: track.reversed,
          transposeSemitones: track.transpose.stored,
          lanes: lanes,
        ),
      );
    }
    return _Capture(
      snapshot: snapshot,
      laneStems: laneStems,
      heardStems: heardStems,
      playsHeard: playsHeard,
      tracks: tracks,
      trackLevels: trackLevels,
      images: images,
    );
  }

  /// The longest loop the engine can hold at [snapshot]'s rate
  /// ([kMaxLoopSeconds]): no track length or layer image is longer. An
  /// engine holding a take always reports its rate; without one the save
  /// cannot bound what it writes, and is refused.
  static int _loopCapFrames(EngineSnapshot snapshot) {
    if (snapshot.sampleRate <= 0) {
      throw StateError('the engine reports no sample rate for its takes');
    }
    return snapshot.sampleRate * kMaxLoopSeconds;
  }

  /// Refuses a save whose [what], [frames] long as the engine reports it, is
  /// longer than any loop can be ([cap]): a nonsense length must not size a
  /// buffer or a file (SEG-107).
  static void _checkLength(String what, int frames, int cap) {
    if (frames <= cap) return;
    throw StateError(
      '$what reads $frames frames, longer than the $cap a loop can hold',
    );
  }

  /// The lap [track] was played on (#854), within its multiple: the engine
  /// publishes the lap once a block and the multiple as it changes, so a
  /// snapshot inside a length edit's block can pair a lap with the next
  /// multiple, and a saved lap past it would refuse the whole session.
  static int _anchorOf(TrackSnapshot track) =>
      track.multiple > 1 ? track.anchorLap % track.multiple : 0;

  /// The master length a take was laid down against when that is not the
  /// recorded one (#1179): the engine's span, or the clock in force for a
  /// take recorded after the last retime (span 0 means "the current clock").
  /// 0 for a take on the recorded master, or with no recorded pair.
  static int _spanOf(EngineSnapshot snapshot, TrackSnapshot track) {
    final recorded = snapshot.recordedLengthFrames;
    if (recorded <= 0) return 0;
    final span = track.spanFrames > 0
        ? track.spanFrames
        : snapshot.masterLengthFrames;
    return span == recorded ? 0 : span;
  }

  /// Whether the captured takes sit on a retimed master (#1179): a recorded
  /// pair whose length is not the master's, or a take laid down against
  /// another span.
  static bool _retimed(_Capture captured) {
    final snapshot = captured.snapshot;
    if (captured.tracks.isEmpty || snapshot.recordedLengthFrames <= 0) {
      return false;
    }
    return snapshot.recordedLengthFrames != snapshot.masterLengthFrames ||
        captured.tracks.any((track) => track.spanFrames > 0);
  }

  /// The manifest of [captured] with [tracks], its tracks as they are saved.
  Session _sessionFrom(
    _Capture captured,
    List<SessionTrack> tracks,
    SessionChains chains,
    SessionSettings settings,
    String? name,
  ) {
    final snapshot = captured.snapshot;
    return Session(
      name: name,
      sampleRate: snapshot.sampleRate,
      channels: 1,
      // The engine keeps the master grid alive after the last track is undone
      // to empty (redo needs it), but a session with zero tracks must not
      // persist that ghost length — loading it would re-establish a grid
      // with no content, silently locking the next recording's length.
      baseLengthFrames: captured.tracks.isEmpty
          ? 0
          : snapshot.masterLengthFrames,
      tracks: tracks,
      laneChains: chains.laneChains,
      monitors: chains.monitors,
      // The two BUS stages (schema v5): like the chains above, these are the
      // live rig's — handed in already encoded, since a chain's insides are
      // the looper domain's business, not this package's.
      trackChains: chains.trackChains,
      outputChains: chains.outputChains,
      allTracksChain: chains.allTracksChain,
      // Running captures own the tempo and exact grid as one settled report.
      // Stopped saves retain the app's intended settings instead.
      tempoBpm: snapshot.isRunning ? snapshot.tempoBpm : settings.tempoBpm,
      // The external clock is the appliance's, not the Session's: the tempo it
      // set is saved as a manual one, as selecting the internal clock keeps it.
      tempoSource: switch (snapshot.isRunning
          ? snapshot.tempoSource.toRepo
          : settings.tempoSource) {
        TempoSource.external => TempoSource.manual,
        final source => source,
      },
      tsNum: snapshot.isRunning ? snapshot.tsNum : settings.tsNum,
      tsDen: snapshot.isRunning ? snapshot.tsDen : settings.tsDen,
      syncTempo: settings.syncTempo,
      quantizeDiv: settings.quantizeDiv,
      loopBars: snapshot.isRunning ? snapshot.loopBars : settings.loopBars,
      loopBeats: snapshot.isRunning
          ? (snapshot.loopBeats > 0 || snapshot.loopBars == 0
                ? snapshot.loopBeats
                : snapshot.loopBars * snapshot.tsNum)
          : settings.loopBeats,
      recordTiming: settings.recordTiming,
      overdubDecay: settings.overdubDecay,
      defaultOneShot: settings.defaultOneShot,
      defaultLengthPresetBars: settings.defaultLengthPresetBars,
      defaultFadeDurationMs: settings.defaultFadeDurationMs,
      trackFadeDurationOverrides: settings.trackFadeDurationOverrides,
      trackRecordTimingOverrides: settings.trackRecordTimingOverrides,
      trackOverdubDecayOverrides: settings.trackOverdubDecayOverrides,
      trackOneShotOverrides: settings.trackOneShotOverrides,
      trackLengthPresetOverrides: settings.trackLengthPresetOverrides,
      trackLevels: settings.trackLevels,
      trackPans: settings.trackPans,
      laneInputs: settings.laneInputs,
      laneOutputs: settings.laneOutputs,
      laneCounts: settings.laneCounts,
      inputSetup: settings.inputSetup,
      outputSetup: settings.outputSetup,
      // The tempo the takes were laid down at (#1179): only with takes, and
      // only when a retime moved the master off it, so an unretimed rig
      // saves 0/0 exactly as schema 13 implied.
      recordedTempoBpm: _retimed(captured) ? snapshot.recordedTempoBpm : 0,
      recordedLengthFrames: _retimed(captured)
          ? snapshot.recordedLengthFrames
          : 0,
      defaultFollowTempo: settings.defaultFollowTempo,
      trackFollowTempoOverrides: settings.trackFollowTempoOverrides,
      defaultPitchMode: settings.defaultPitchMode,
      trackPitchModeOverrides: settings.trackPitchModeOverrides,
      trackMonitorThrough: settings.trackMonitorThrough,
      // Transforms of the takes (#1179), so the engine's, like Fade and
      // Reverse. A session without takes has none to play at a speed or to
      // bypass.
      speed: captured.tracks.isEmpty
          ? SpeedFactor.normal
          : snapshot.speed.toRepo,
      transposeBypass: captured.tracks.isNotEmpty && snapshot.transposeBypass,
      clickMode: settings.clickMode,
      clickOutputMask: settings.clickMask,
      clickVolume: settings.clickVolume,
      countInBars: settings.countInBars,
      recDub: settings.recDub,
      autoRecord: settings.autoRecord,
      looperMode: snapshot.isRunning
          ? snapshot.looperMode.toRepo
          : settings.looperMode,
      primaryTrack: snapshot.isRunning
          ? snapshot.primaryTrack
          : settings.primaryTrack,

      backing: settings.backing,
      clickPan: settings.clickPan,
      trackNames: settings.trackNames,
      instruments: settings.instruments,
    );
  }

  /// Sums every unmuted lane at its part level and balance, with its track
  /// fader applied once, over
  /// the session period — the LCM of the lane lengths, so every lane's loop
  /// closes cleanly. Lanes on independent clocks (Free and Song, or a
  /// division that does not divide its primary evenly) can have an LCM of
  /// hours (SEG-107: 453,792 and 435,680 frames share 32, a 24.7 GB mix);
  /// when the LCM is longer than any loop can be, the mix spans the longest
  /// lane and the shorter ones repeat within it. Lanes are summed, never
  /// merged: a two-lane track
  /// contributes both lanes to the mix. A lane playing its heard image
  /// (#1713) contributes that, its two sides averaged, so the preview sounds
  /// as the take plays.
  Float32List _mixdown(_Capture captured) {
    final active = <(Float32List, double)>[];
    for (final track in captured.tracks) {
      for (final lane in track.lanes) {
        if (lane.muted) continue;
        final key = (track.channel, lane.lane);
        final layerPcm = captured.laneStems[key];
        if (layerPcm == null) continue;
        final heardLayers = captured.heardStems[key];
        final heard = captured.playsHeard.contains(key) && heardLayers != null
            ? heardLayers[lane.liveIndex]
            : null;
        // Mix the live buffer per lane.
        final pcm = heard != null && heard.isNotEmpty
            ? _foldToMono(heard)
            : layerPcm[lane.liveIndex];
        if (pcm.isEmpty) continue;
        active.add((
          pcm,
          lane.volume * lane.balance * captured.trackLevels[track.channel]!,
        ));
      }
    }
    if (active.isEmpty) return Float32List(0);

    final cap = _loopCapFrames(captured.snapshot);
    var period = 1;
    for (final (pcm, _) in active) {
      period = _lcm(period, pcm.length);
      // Past the cap the LCM only grows; stop before it can overflow.
      if (period > cap) break;
    }
    if (period > cap) {
      period = active.map((a) => a.$1.length).reduce(math.max);
    }

    final mix = Float32List(period);
    for (final (pcm, volume) in active) {
      final frames = pcm.length;
      if (frames == 0) continue;
      for (var f = 0; f < period; f++) {
        mix[f] += pcm[f % frames] * volume;
      }
    }
    return mix;
  }

  /// Waits for queued commands to publish their reports and for no track to
  /// have an overdub undo layer in flight (the punch-out
  /// fade tail / drain window, ~tens of ms): exporting during it would copy a
  /// buffer the audio thread is still writing, losing the tail. Throws on
  /// timeout rather than silently exporting a mid-fade stem.
  Future<void> _awaitLayersSettled() async {
    for (var attempt = 0; attempt < _clearPollAttempts; attempt++) {
      // Acquire the command publication before reading its resulting layers.
      final commandsSettled = _engine.commandsSettled;
      final snapshot = _engine.snapshot();
      if ((!snapshot.isRunning || commandsSettled) &&
          snapshot.tracks.every((t) => !t.layerInFlight)) {
        return;
      }
      await Future<void>.delayed(_clearPollInterval);
    }
    throw StateError(
      'engine commands or an overdub layer never settled — '
      'cannot export a stable capture',
    );
  }
}

/// The mean of each frame's two sides of interleaved stereo [pcm].
Float32List _foldToMono(Float32List pcm) {
  final mono = Float32List(pcm.length ~/ 2);
  for (var f = 0; f < mono.length; f++) {
    mono[f] = (pcm[2 * f] + pcm[2 * f + 1]) * 0.5;
  }
  return mono;
}

int _gcd(int a, int b) {
  var x = a;
  var y = b;
  while (y != 0) {
    final t = y;
    y = x % y;
    x = t;
  }
  return x;
}

int _lcm(int a, int b) => (a == 0 || b == 0) ? 0 : (a ~/ _gcd(a, b)) * b;

/// The engine state captured once for a save/export.
class _Capture {
  const new({
    required this.snapshot,
    required this.laneStems,
    required this.tracks,
    required this.trackLevels,
    this.images = const {},
    this.heardStems = const {},
    this.playsHeard = const {},
  });

  final EngineSnapshot snapshot;
  final Map<(int, int), List<Float32List>> laneStems;

  /// As a [SessionBundle]'s `heardStems`.
  final Map<(int, int), List<Float32List>> heardStems;

  /// The lanes playing their heard image (#1713): the mixdown sums that.
  final Set<(int, int)> playsHeard;
  final List<SessionTrack> tracks;
  final Map<int, double> trackLevels;

  /// The key of every image each track holds, saved or not
  /// ([AudioEngine.exportImageKeys]).
  final Map<int, List<int>> images;
}

bool _sameLengths(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
