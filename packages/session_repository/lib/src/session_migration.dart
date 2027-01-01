import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audio_values/audio_values.dart';
import 'package:meta/meta.dart';
import 'package:session_repository/src/models/session.dart';
import 'package:session_repository/src/session_exception.dart';
import 'package:session_repository/src/session_repository.dart';

/// The oldest manifest schema this build converts (#1196): the first one
/// Segno ever wrote. A manifest declaring an older one is refused with
/// [SessionUnconvertible].
const int oldestConvertibleSessionVersion = 1;

/// An audible change a conversion made, which the player is told about.
enum SessionConversionChange {
  /// A schema-7-or-older Master insert now runs on the All tracks stage.
  masterEffectsMoved,

  /// A live input above unity was lowered to unity.
  monitorLevelLowered,

  /// A session that saved no tempo took the one its loop length defines.
  tempoFromLoop,
}

/// What a conversion step may read besides the manifest, and where it records
/// every field it filled in, moved or changed.
class SessionMigrationContext {
  /// Creates a context that fills formerly global settings from [live].
  new({this.live = const SessionSettings()});

  /// The player's settings at the moment of opening. A schema-7 session never
  /// carried the settings that master kept as global preferences (sync, rec
  /// dub, auto record, default length, record timing), and opening one on
  /// master left them as they were; the conversion keeps them the same way.
  final SessionSettings live;

  final List<String> _notes = [];
  final Set<SessionConversionChange> _changes = {};

  /// Every field the conversion filled in, moved or changed, in step order.
  List<String> get notes => List.unmodifiable(_notes);

  /// The audible changes the conversion made.
  Set<SessionConversionChange> get changes => Set.unmodifiable(_changes);

  /// Records that [field] was [what].
  void note(String field, String what) => _notes.add('$field: $what');

  /// Records an audible [change] the player is told about.
  void change(SessionConversionChange change) => _changes.add(change);
}

/// One schema bump: rewrites a decoded `vN` manifest in place into `vN+1`,
/// except for the `version` key, which the driver advances.
typedef SessionMigrationStep = void Function(
  Map<String, dynamic> manifest,
  SessionMigrationContext context,
);

/// One step per schema bump, keyed by the version it reads. Each later bump
/// adds its own entry here; the chain from [oldestConvertibleSessionVersion]
/// to [Session.formatVersion] must be complete, and a test enforces it.
///
/// Schemas 8 and 9 were each written by two parallel histories that the trunk
/// later merged (the September slices and the October 1 reconstruction), so
/// the steps for 7, 8 and 9 also accept the slice spellings.
@visibleForTesting
const Map<int, SessionMigrationStep> sessionMigrationSteps = {
  1: _v1ToV2,
  2: _v2ToV3,
  3: _v3ToV4,
  4: _v4ToV5,
  5: _v5ToV6,
  6: _v6ToV7,
  7: _v7ToV8,
  8: _v8ToV9,
  9: _v9ToV10,
  10: _v10ToV11,
  11: _v11ToV12,
  12: _v12ToV13,
  13: _v13ToV14,
  // #1200's backing setup and click pan; landed after #1168's 14.
  14: _v14ToV15,
  // #1179's Audio & tempo; landed after #1168's 14 and #1200's 15.
  15: _addAudioTempo,
  16: _addAnchors,
  17: _addRecordedInputs,
  18: _addHeardImages,
  19: _addInstruments,
  20: _addDeviceSounds,
  21: _addButtonNotes,
  22: _dropPedalMap,
  23: _addTrackNames,
  24: _addMonitorThrough,
  25: _addSpeedAndTranspose,
  26: _addRhythmTracks,
  27: _addFadePasses,
  28: _addSoundParts,
  29: _addSoundChains,
  30: _addLoopQuantize,
  31: _addNoteEffects,
  32: _addLayers,
  33: _addRecordedRates,
};

/// A manifest written by an older schema, converted in memory: the exact
/// [original] bytes for the backup, the current-schema [manifest] to write
/// back, and the [notes] of every field the conversion filled in or changed.
@immutable
class SessionConversion {
  /// Creates a [SessionConversion].
  const new({
    required this.fromVersion,
    required this.original,
    required this.manifest,
    required this.notes,
    this.changes = const {},
  });

  /// The schema the bundle was written with.
  final int fromVersion;

  /// The original manifest text, byte for byte.
  final String original;

  /// The converted manifest, in the current schema.
  final Map<String, dynamic> manifest;

  /// What the conversion filled in, moved or changed, one line per field.
  final List<String> notes;

  /// The audible changes the conversion made.
  final Set<SessionConversionChange> changes;
}

/// Decodes a manifest [source] of any convertible schema.
///
/// The current schema decodes through the strict [Session.fromJson] with no
/// conversion. An older schema is converted step by step and the result must
/// then pass that same strict decode. A newer schema throws
/// [SessionUnsupportedVersion]; one older than
/// [oldestConvertibleSessionVersion], or one a step or the strict decode
/// rejects, throws [SessionUnconvertible]. A converted bundle's own layer
/// corruption still throws [SessionCorruptLayers].
({Session session, SessionConversion? conversion}) decodeSessionManifest(
  String source, {
  SessionSettings live = const SessionSettings(),
}) {
  final json = jsonDecode(source) as Map<String, dynamic>;
  final version = json['version'];
  if (version is! int || version >= Session.formatVersion) {
    return (session: Session.fromJson(json), conversion: null);
  }
  if (version < oldestConvertibleSessionVersion) {
    throw SessionUnconvertible(
      version: version,
      reason: 'older than schema $oldestConvertibleSessionVersion',
    );
  }
  final manifest = jsonDecode(source) as Map<String, dynamic>;
  final context = SessionMigrationContext(live: live);
  for (var from = version; from < Session.formatVersion; from++) {
    final step = sessionMigrationSteps[from];
    if (step == null) {
      throw SessionUnconvertible(version: version, reason: 'no step $from');
    }
    try {
      step(manifest, context);
    } on Object catch (error) {
      throw SessionUnconvertible(
        version: version,
        reason: 'schema $from: $error',
      );
    }
    manifest['version'] = from + 1;
  }
  final Session session;
  try {
    session = Session.fromJson(manifest);
  } on SessionCorruptLayers {
    rethrow;
  } on Object catch (error) {
    throw SessionUnconvertible(version: version, reason: '$error');
  }
  return (
    session: session,
    conversion: SessionConversion(
      fromVersion: version,
      original: source,
      manifest: manifest,
      notes: context.notes,
      changes: context.changes,
    ),
  );
}

// ---- the steps ----

/// 1 → 2: the first schema's transport settings, which it saved and
/// re-applied, take their later names; the lane and monitor chains arrive
/// empty.
void _v1ToV2(Map<String, dynamic> m, SessionMigrationContext c) {
  final bpm = m.remove('tempoBpm');
  if (bpm is num && bpm >= 30 && bpm <= 300) {
    m
      ..['tempoBpm'] = bpm.toDouble()
      ..['tempoSource'] = 'manual'
      ..['tsNum'] = 4
      ..['tsDen'] = 4;
    c.note('tempoBpm', 'kept as a manual tempo in 4/4');
  }
  final sync = m.remove('syncLoopToTempo');
  if (sync is bool) {
    m['syncTempo'] = sync;
    c.note('syncLoopToTempo', 'kept as syncTempo');
  }
  final quantize = m.remove('quantizeMode');
  if (quantize is String) {
    final (timing, division) = switch (quantize) {
      'beat' => ('quarter', 'quarter'),
      'bar' => ('bar', 'bar'),
      _ => ('immediately', 'off'),
    };
    m
      ..['recordTiming'] = timing
      ..['quantizeDiv'] = division;
    c.note('quantizeMode', 'kept as record timing $timing');
  }
  if (m.remove('metronomeOn') == true) {
    m['clickMode'] = 'playRec';
    c.note('metronomeOn', 'kept as a click while playing or recording');
  }
  if (m.remove('countInEnabled') == true) {
    m['countInBars'] = 1;
    c.note('countInEnabled', 'kept as a one-bar count-in');
  }
  _fill(m, c, 'laneChains', <dynamic>[]);
  _fill(m, c, 'monitors', <dynamic>[]);
}

/// 2 → 3: a track's single stem becomes lane 0 holding one live layer, the
/// way master read these tracks: its level and mute, both outputs, no input.
void _v2ToV3(Map<String, dynamic> m, SessionMigrationContext c) {
  for (final track in _list(m, 'tracks').cast<Map<String, dynamic>>()) {
    if (track.containsKey('lanes')) continue;
    track['lanes'] = [
      {
        'lane': 0,
        'volume': track.remove('volume'),
        'muted': track.remove('muted'),
        'outputMask': 0x3,
        'inputChannel': -1,
        'layers': [
          {'file': track.remove('stem')},
        ],
        'undoCount': 0,
        'redoCount': 0,
      },
    ];
    c.note('tracks[${track['channel']}].stem', 'became lane 0');
  }
}

/// 3 → 4: the tempo grid. A session that saved no tempo takes the one its
/// loop defines, as a recording with loop sync does: whole bars of 4/4 at
/// the tempo nearest 120 between 30 and 300. With no loop there is none.
/// Everything else on the grid starts off, as master read these sessions.
void _v3ToV4(Map<String, dynamic> m, SessionMigrationContext c) {
  if (!m.containsKey('tempoSource')) {
    final frames = m['baseLengthFrames'];
    final rate = m['sampleRate'];
    final derived =
        frames is int && rate is int && _list(m, 'tracks').isNotEmpty
        ? _deriveTempo(frames, 4, rate)
        : null;
    if (derived != null) {
      m
        ..['tempoBpm'] = derived.bpm
        ..['tempoSource'] = 'derived'
        ..['loopBars'] = derived.bars;
      c
        ..note('tempoBpm', 'derived from the loop: ${derived.bars} bars')
        ..change(SessionConversionChange.tempoFromLoop);
    } else {
      m
        ..['tempoBpm'] = 0.0
        ..['tempoSource'] = 'none';
      c.note('tempoBpm', 'defaulted to none');
    }
  }
  _fill(m, c, 'tsNum', 4);
  _fill(m, c, 'tsDen', 4);
  _fill(m, c, 'quantizeDiv', 'off');
  _fill(m, c, 'clickMode', 'off');
  _fill(m, c, 'clickOutputMask', 0);
  _fill(m, c, 'clickVolume', 1.0);
  _fill(m, c, 'countInBars', 0);
  _fill(m, c, 'looperMode', 'multi');
  _fill(m, c, 'primaryTrack', -1);
}

/// 4 → 5: the Track and Master FX stages arrive empty.
void _v4ToV5(Map<String, dynamic> m, SessionMigrationContext c) {
  _fill(m, c, 'trackChains', <dynamic>[]);
  _fill(m, c, 'masterChain', '');
}

/// 5 → 6: no session pedal remap; the global bindings apply. From 23 on a
/// session carries none at all.
void _v5ToV6(Map<String, dynamic> m, SessionMigrationContext c) {
  _fill(m, c, 'pedalBindings', '');
}

/// 6 → 7: the monitor gate gains its name. A monitor without one keeps its
/// `enabled` flag, which the 7 → 8 step reads, so nothing changes here.
void _v6ToV7(Map<String, dynamic> m, SessionMigrationContext c) {}

/// 7 → 8: track settings leave the audio tracks for session-level maps, the
/// monitor gate is stored by name only, and the settings master kept as
/// global preferences become session settings.
void _v7ToV8(Map<String, dynamic> m, SessionMigrationContext c) {
  _adoptSliceSpellings(m, c);
  final presets = <String, dynamic>{};
  final once = <String, dynamic>{};
  for (final track in _list(m, 'tracks').cast<Map<String, dynamic>>()) {
    final channel = '${track['channel'] as int}';
    final preset = track.remove('lengthPresetBars');
    if (preset is int && preset > 0) presets[channel] = preset;
    if (track.remove('oneShot') == true) once[channel] = true;
  }
  for (final channel in m.remove('oneShotChannels') as List<dynamic>? ?? []) {
    once['${channel as int}'] = true;
  }
  if (presets.isNotEmpty) {
    _map(m, 'trackLengthPresetOverrides').addAll(presets);
    c.note('trackLengthPresetOverrides', 'moved from the tracks');
  }
  if (once.isNotEmpty) {
    _map(m, 'trackOneShotOverrides').addAll(once);
    c.note('trackOneShotOverrides', 'moved from the One Shot channels');
  }
  // Master's Master insert ran on the summed tracks before live monitoring
  // joined the mix: the stage the current schema calls All tracks.
  final master = m.remove('masterChain');
  if (master is String && master.isNotEmpty) {
    m['allTracksChain'] = master;
    c
      ..note('masterChain', 'moved to allTracksChain')
      ..change(SessionConversionChange.masterEffectsMoved);
  }
  _fillSessionSettings(m, c);
}

/// 8 → 9: the All tracks chain becomes required, and a Master insert (which
/// by schema 8 was output bus 0's chain) becomes that destination's chain.
void _v8ToV9(Map<String, dynamic> m, SessionMigrationContext c) {
  _adoptSliceSpellings(m, c);
  _fillSessionSettings(m, c);
  _settleBusChains(m, c);
}

/// 9 → 10: Fade durations become session settings, and a live-input level
/// above unity, which schema 9 stopped accepting, is lowered to unity.
void _v9ToV10(Map<String, dynamic> m, SessionMigrationContext c) {
  _adoptSliceSpellings(m, c);
  _fillSessionSettings(m, c);
  _settleBusChains(m, c);
  for (final monitor in _list(m, 'monitors').cast<Map<String, dynamic>>()) {
    final volume = monitor['volume'];
    if (volume is num && volume > 1) {
      monitor['volume'] = 1.0;
      c
        ..note(
          'monitors[${monitor['input']}].volume',
          '$volume lowered to the live-input ceiling of 1',
        )
        ..change(SessionConversionChange.monitorLevelLowered);
    }
  }
  _fill(m, c, 'defaultFadeDurationMs', 4000);
  _fill(m, c, 'trackFadeDurationOverrides', <String, dynamic>{});
}

/// 10 → 11: each recorded track carries its stationary Fade level; a session
/// from before Fade levels were saved plays its tracks unfaded.
void _v10ToV11(Map<String, dynamic> m, SessionMigrationContext c) {
  for (final track in _list(m, 'tracks').cast<Map<String, dynamic>>()) {
    if (!track.containsKey('fadeAmount')) {
      track['fadeAmount'] = 1.0;
      c.note('tracks[${track['channel']}].fadeAmount', 'defaulted to 1');
    }
  }
}

/// 11 → 12: each lane names the kind of every history entry. Before Peel
/// every entry was a plain overdub layer: schema 11's recall filed them all
/// as `LE_HIST_LAYER`, so the images and counts are unchanged.
void _v11ToV12(Map<String, dynamic> m, SessionMigrationContext c) {
  for (final track in _list(m, 'tracks').cast<Map<String, dynamic>>()) {
    for (final lane in _list(track, 'lanes').cast<Map<String, dynamic>>()) {
      if (lane.containsKey('history')) continue;
      final entries = (lane['undoCount'] as int) + (lane['redoCount'] as int);
      lane['history'] = [
        for (var i = 0; i < entries; i++) {'kind': 'layer', 'skipped': 0},
      ];
      c.note(
        'tracks[${track['channel']}].lanes[${lane['lane']}].history',
        '$entries layer entries',
      );
    }
  }
}

/// 12 → 13: each track carries its playback direction (#1162). No earlier
/// schema saved one, and every earlier session recalled its tracks forward,
/// so every track is forward.
void _v12ToV13(Map<String, dynamic> m, SessionMigrationContext c) {
  for (final track in _list(m, 'tracks').cast<Map<String, dynamic>>()) {
    track['reversed'] = false;
    c.note('tracks[${track['channel']}].reversed', 'defaulted to forward');
  }
}

/// Schema 14 (#1168) counts the grid in beats beside the bars, so a Divide
/// of a sole loop can keep the tempo with a sub-bar loop. Every older
/// manifest's grid was whole bars: its beats are the bars times the saved
/// numerator. Length edits and their playhead maps are new in 14 and absent
/// before it, so nothing else changes.
void _v13ToV14(Map<String, dynamic> m, SessionMigrationContext c) {
  final bars = (m['loopBars'] as num).toInt();
  final beatsPerBar = (m['tsNum'] as num).toInt();
  m['loopBeats'] = bars * beatsPerBar;
  c.note('loopBeats', 'counted from $bars bars of $beatsPerBar beats');
}

/// 14 → 15: the backing player's setup and the click's pan (#1200). A session
/// written before them said nothing about either, and opening it on the build
/// that had no backing changed nothing there; so the conversion keeps the
/// player's live setup (its prepared list, loaded file, End, level, pan,
/// outputs and the click pan) the way schema 8 kept the former global
/// preferences. Without a live player they are an empty, silent backing and
/// a centred click.
void _v14ToV15(Map<String, dynamic> m, SessionMigrationContext c) {
  _fill(m, c, 'backing', c.live.backing.toJson(), live: true);
  _fill(m, c, 'clickPan', c.live.clickPan, live: true);
}

/// 15 → 16: the Audio & tempo settings and the recorded
/// tempo (#1179). Follow tempo and Pitch were the player's global
/// preferences before (rule 1, the schema-8 precedent), so a session that
/// never carried them keeps the live values, as opening it did. Nothing
/// could retime a rig before this schema, so its takes are at its own tempo
/// on its own master: no recorded pair, no spans.
void _addAudioTempo(Map<String, dynamic> m, SessionMigrationContext c) {
  final live = c.live;
  _fill(m, c, 'defaultFollowTempo', live.defaultFollowTempo, live: true);
  _fill(m, c, 'trackFollowTempoOverrides', <String, dynamic>{
    for (final entry in live.trackFollowTempoOverrides.entries)
      '${entry.key}': entry.value,
  }, live: true);
  _fill(m, c, 'defaultPitchMode', live.defaultPitchMode.name, live: true);
  _fill(m, c, 'trackPitchModeOverrides', <String, dynamic>{
    for (final entry in live.trackPitchModeOverrides.entries)
      '${entry.key}': entry.value.name,
  }, live: true);
  _fill(m, c, 'recordedTempoBpm', 0.0);
  _fill(m, c, 'recordedLengthFrames', 0);
  for (final track in _list(m, 'tracks').cast<Map<String, dynamic>>()) {
    if (track.containsKey('spanFrames')) continue;
    track['spanFrames'] = 0;
    c.note('tracks[${track['channel']}].spanFrames', 'its own master');
  }
}

/// 16 → 17: the lap each take was played on (#854). Every earlier schema
/// recalled its takes from lap 0, so every take keeps that.
void _addAnchors(Map<String, dynamic> m, SessionMigrationContext c) {
  for (final track in _list(m, 'tracks').cast<Map<String, dynamic>>()) {
    track['anchorLap'] = 0;
    c.note('tracks[${track['channel']}].anchorLap', 'played from lap 0');
  }
}

/// 17 → 18: the input each lane's take was captured from (#1678). Earlier
/// schemas never stored it; the lane's input setting at save time is the
/// closest record of it, so the take takes that.
void _addRecordedInputs(Map<String, dynamic> m, SessionMigrationContext c) {
  for (final track in _list(m, 'tracks').cast<Map<String, dynamic>>()) {
    for (final lane in _list(track, 'lanes').cast<Map<String, dynamic>>()) {
      lane['recordedInput'] = lane['inputChannel'];
      c.note(
        'tracks[${track['channel']}].lanes[${lane['lane']}].recordedInput',
        'taken from inputChannel',
      );
    }
  }
}

/// 18 → 19: each layer's heard image (#1713). Earlier schemas recorded none,
/// and a layer without one plays its clean take through its lane's chain, as
/// every take played before, so there is nothing to fill in.
void _addHeardImages(Map<String, dynamic> m, SessionMigrationContext c) {}

/// 19 → 20: the instruments (#1197). No schema-19 session had any. A build
/// with instrument sources but no instruments in its sessions (#1197 Part
/// 3c) could still write a live monitor, a pan or a lane route on an
/// instrument source; with no instrument behind it, each is dropped.
void _addInstruments(Map<String, dynamic> m, SessionMigrationContext c) {
  _fill(m, c, 'instruments', <String, dynamic>{
    'definitions': <dynamic>[],
    'tombstones': <dynamic>[],
  });
  // The first instrument source as schema 19 numbered them.
  const firstInstrumentSource = 32;
  bool instrumentSource(Object? source) =>
      source is num && source >= firstInstrumentSource;
  final monitors = m['monitors'];
  if (monitors is List) {
    final kept = [
      for (final monitor in monitors)
        if (!(monitor is Map && instrumentSource(monitor['input']))) monitor,
    ];
    if (kept.length != monitors.length) {
      m['monitors'] = kept;
      c.note('monitors', 'dropped those on an instrument source');
    }
  }
  final pan = switch (m['inputSetup']) {
    final Map<String, dynamic> setup => setup['pan'],
    _ => null,
  };
  if (pan is Map<String, dynamic>) {
    final dropped = pan.keys
        .where((k) => instrumentSource(int.tryParse(k)))
        .toList();
    if (dropped.isNotEmpty) {
      dropped.forEach(pan.remove);
      // An empty map, and then an empty setup, is left out, as written.
      final setup = m['inputSetup'] as Map<String, dynamic>;
      if (pan.isEmpty) setup.remove('pan');
      if (setup.isEmpty) m.remove('inputSetup');
      c.note('inputSetup.pan', 'dropped those on an instrument source');
    }
  }
  final lanes = m['laneInputs'];
  if (lanes is Map<String, dynamic>) {
    final dropped = [
      for (final e in lanes.entries)
        if (instrumentSource(e.value)) e.key,
    ];
    if (dropped.isNotEmpty) {
      dropped.forEach(lanes.remove);
      c.note('laneInputs', 'dropped routes from an instrument source');
    }
  }
}

/// 20 → 21: an instrument may play a Live device's sound (SEG-109), stored
/// as `ableton` in place of `soundId` and `params`. Every schema-20
/// instrument played a patch, which keeps its keys, so nothing changes.
void _addDeviceSounds(Map<String, dynamic> m, SessionMigrationContext c) {}

/// 21 → 22: the notes each instrument's buttons play (#1197). No earlier
/// schema had them, so every instrument takes the C3 a new one starts with.
void _addButtonNotes(Map<String, dynamic> m, SessionMigrationContext c) {
  final instruments = m['instruments'];
  if (instruments is! Map<String, dynamic>) return;
  for (final definition in _list(
    instruments,
    'definitions',
  ).cast<Map<String, dynamic>>()) {
    definition['buttonNotes'] = [60];
    c.note('instruments[${definition['slot']}].buttonNotes', 'defaulted');
  }
}

/// 22 → 23: a session no longer carries its own pedal map (SEG-197): the
/// console's map is the only one. A saved map is dropped, not applied.
void _dropPedalMap(Map<String, dynamic> m, SessionMigrationContext c) {
  final map = m.remove('pedalBindings');
  if (map is String && map.isNotEmpty) {
    c.note('pedalBindings', "dropped; the console's pedal map applies");
  }
}

/// 23 → 24: a session carries its tracks' names (SEG-252). Before, the names
/// were the console's, so a session opens with those.
void _addTrackNames(Map<String, dynamic> m, SessionMigrationContext c) =>
    _fill(m, c, 'trackNames', {
      for (final MapEntry(:key, :value) in c.live.trackNames.entries)
        '$key': value,
    }, live: true);

/// 24 → 25: when each track's effects are heard on the inputs it records
/// (SEG-125). They never were before, so every track is off.
void _addMonitorThrough(Map<String, dynamic> m, SessionMigrationContext c) =>
    _fill(m, c, 'trackMonitorThrough', <String, dynamic>{});

/// 25 → 26: Speed, each track's Transpose and its bypass (#1179). No earlier
/// schema saved them, and every earlier session opened at its recorded speed
/// and pitch, so it keeps that.
void _addSpeedAndTranspose(Map<String, dynamic> m, SessionMigrationContext c) {
  _fill(m, c, 'speed', SpeedFactor.normal.name);
  _fill(m, c, 'transposeBypass', false);
  for (final track in _list(m, 'tracks').cast<Map<String, dynamic>>()) {
    track['transposeSemitones'] = 0;
    c.note('tracks[${track['channel']}].transposeSemitones', 'defaulted to 0');
  }
}

/// 26 → 27: Band's rhythm tracks (SEG-203), as the older engine played the
/// session: the crowned track (or the one it would crown, the lowest
/// recorded) went on under the others, which took turns. In Band, when that
/// track held no take of exactly one loop, every take played together. A
/// take's loop is the one it was laid down on: a tempo change after it moves
/// the session's loop and leaves the take's length.
void _addRhythmTracks(Map<String, dynamic> m, SessionMigrationContext c) {
  final recorded = m['recordedLengthFrames'] as int;
  final loop = recorded > 0 ? recorded : m['baseLengthFrames'] as int;
  final oneLoop = {
    for (final track in _list(m, 'tracks').cast<Map<String, dynamic>>())
      track['channel'] as int:
          track['lengthFrames'] ==
          switch (track['spanFrames'] as int) {
            0 => loop,
            final span => span,
          },
  };
  final saved = m['primaryTrack'] as int;
  final crown = saved >= 0
      ? saved
      : oneLoop.isEmpty
      ? 0
      : oneLoop.keys.reduce(math.min);
  final together = m['looperMode'] == 'band' && oneLoop[crown] != true;
  m['rhythmTracks'] = <int>{crown, if (together) ...oneLoop.keys}.toList()
    ..sort();
  c.note('rhythmTracks', 'the tracks that played under the others');
}

/// 27 → 28: Fade times in loop passes (SEG-192), beside the ones in seconds,
/// which stay. An older session never set any: one pass on every track.
void _addFadePasses(Map<String, dynamic> m, SessionMigrationContext c) {
  _fill(m, c, 'defaultFadePasses', 1.0);
  _fill(m, c, 'trackFadePassOverrides', <String, dynamic>{});
}

/// 28 → 29: a Live device's sound may carry its wavetables, samples and
/// effects (SEG-109). An older session never held them, so nothing changes.
void _addSoundParts(Map<String, dynamic> m, SessionMigrationContext c) {}

/// 29 → 30: a Live device's sound may carry the chains and returns of a rack
/// that plays several side by side, and its effects' samples (SEG-109). An
/// older session never held them, so nothing changes.
void _addSoundChains(Map<String, dynamic> m, SessionMigrationContext c) {}

/// 30 → 31: Quantize (SEG-306). An older session was heard as it was
/// recorded, so it opens with Quantize off on every track, whatever the live
/// setting is.
void _addLoopQuantize(Map<String, dynamic> m, SessionMigrationContext c) {
  _fill(m, c, 'defaultLoopQuantize', <String, dynamic>{
    'note': LoopQuantizeNote.off.name,
    'amount': 100,
  });
  _fill(m, c, 'trackLoopQuantizeOverrides', <String, dynamic>{});
  _fill(m, c, 'loopQuantizeBypass', false);
}

/// 31 → 32: a rack's chain may carry what its notes pass before its
/// instrument, and where that instrument's expression rests (SEG-109). An
/// older session never held them, so nothing changes.
void _addNoteEffects(Map<String, dynamic> m, SessionMigrationContext c) {}

/// 32 → 33: an instrument says whether the keyboard always plays it
/// (SEG-308). None of an older session's does.
void _addLayers(Map<String, dynamic> m, SessionMigrationContext c) {
  final instruments = m['instruments'];
  if (instruments is! Map<String, dynamic>) return;
  for (final definition in _list(
    instruments,
    'definitions',
  ).cast<Map<String, dynamic>>()) {
    final midi = definition['midi'];
    if (midi is! Map<String, dynamic>) continue;
    midi['layer'] = false;
    c.note('instruments[${definition['slot']}].midi.layer', 'defaulted');
  }
}

/// 33 → 34: a layer may have been recorded at another rate than the session's
/// (SEG-288). An older session had one rate for everything, so nothing changes.
void _addRecordedRates(Map<String, dynamic> m, SessionMigrationContext c) {}

// ---- shared pieces ----

/// The settings schema 8 made session-owned. Those master kept as global
/// preferences come from the player's live values; those master never had
/// take the value that reproduces master's behaviour. Present values stay.
void _fillSessionSettings(Map<String, dynamic> m, SessionMigrationContext c) {
  final live = c.live;
  _fill(m, c, 'syncTempo', live.syncTempo, live: true);
  _fill(m, c, 'recDub', live.recDub, live: true);
  _fill(m, c, 'autoRecord', live.autoRecord, live: true);
  _fill(m, c, 'recordTiming', live.recordTiming.name, live: true);
  // Per-track timing did not exist before schema 8 (slices aside): every
  // track followed the global setting, which an empty map reproduces.
  _fill(m, c, 'trackRecordTimingOverrides', <String, dynamic>{});
  _fill(m, c, 'loopBars', 0);
  _fill(m, c, 'overdubDecay', 0);
  _fill(m, c, 'defaultOneShot', false);
  _fill(m, c, 'defaultLengthPresetBars', 0);
  _fill(m, c, 'trackOverdubDecayOverrides', <String, dynamic>{});
  _fill(m, c, 'trackOneShotOverrides', <String, dynamic>{});
  _fill(m, c, 'trackLengthPresetOverrides', <String, dynamic>{});
  for (final monitor in _list(m, 'monitors').cast<Map<String, dynamic>>()) {
    final enabled = monitor.remove('enabled');
    final mode = monitor['mode'];
    if (mode is! String || mode.isEmpty) {
      monitor['mode'] = enabled == true ? 'on' : 'off';
      c.note('monitors[${monitor['input']}].mode', 'taken from enabled');
    }
  }
  for (final track in _list(m, 'tracks').cast<Map<String, dynamic>>()) {
    for (final lane in _list(track, 'lanes').cast<Map<String, dynamic>>()) {
      lane
        ..putIfAbsent('undoCount', () => 0)
        ..putIfAbsent('redoCount', () => 0);
    }
  }
}

/// Requires the All tracks chain and the output-chain list. A remaining
/// `masterChain` was written when the Master insert was output bus 0's
/// chain, so it becomes that destination's chain.
void _settleBusChains(Map<String, dynamic> m, SessionMigrationContext c) {
  _fill(m, c, 'allTracksChain', '');
  final outputs = m.putIfAbsent('outputChains', () => <dynamic>[]) as List;
  final master = m.remove('masterChain');
  if (master is String && master.isNotEmpty) {
    if (outputs.any((chain) => (chain as Map)['bus'] == 0)) {
      throw const FormatException('masterChain and an output bus 0 chain');
    }
    outputs.insert(0, {'bus': 0, 'encoded': master});
    c.note('masterChain', 'moved to output bus 0');
  }
}

/// The engine's tempo for a loop of [frames] defining the grid
/// (`le_grid_derive_bpm`): whole bars of [beats] beats, the tempo nearest
/// 120 within 30..300, ties to the slower one. Null for a degenerate loop.
({double bpm, int bars})? _deriveTempo(int frames, int beats, int rate) {
  if (frames <= 0 || beats <= 0 || rate <= 0) return null;
  final perBar = 60.0 * rate * beats / frames;
  var low = (30 / perBar - 1e-9).ceil();
  if (low < 1) low = 1;
  final high = (300 / perBar + 1e-9).floor();
  if (high < low) return (bpm: 300, bars: 1);
  final near = (120 / perBar).round();
  var best = 0;
  var bestDistance = 0.0;
  for (var k = near - 1; k <= near + 1; k++) {
    final bars = math.min(math.max(k, low), high);
    final distance = (perBar * bars - 120).abs();
    if (best == 0 ||
        distance < bestDistance ||
        (distance == bestDistance && bars < best)) {
      best = bars;
      bestDistance = distance;
    }
  }
  // The engine keeps the tempo as a 32-bit float.
  return (bpm: (Float32List(1)..[0] = perBar * best)[0], bars: best);
}

/// Rewrites the September slices' spellings of schemas 7–9 into the trunk's.
/// Idempotent, and a no-op for a manifest that never used them.
void _adoptSliceSpellings(Map<String, dynamic> m, SessionMigrationContext c) {
  if (m.containsKey('defaultOnce')) {
    m.putIfAbsent('defaultOneShot', () => m['defaultOnce']);
    m.remove('defaultOnce');
  }
  for (final (from, to) in const [
    ('onceOverrides', 'trackOneShotOverrides'),
    ('lengthPresetOverrides', 'trackLengthPresetOverrides'),
  ]) {
    final values = m.remove(from) as Map<String, dynamic>?;
    if (values != null) _map(m, to).addAll(values);
  }
  for (final track in _list(m, 'tracks').cast<Map<String, dynamic>>()) {
    final channel = '${track['channel'] as int}';
    for (final (from, to) in const [
      ('pan', 'trackPans'),
      ('recordTiming', 'trackRecordTimingOverrides'),
      ('overdubDecay', 'trackOverdubDecayOverrides'),
    ]) {
      if (track.containsKey(from)) _map(m, to)[channel] = track.remove(from);
    }
  }
}

void _fill(
  Map<String, dynamic> m,
  SessionMigrationContext c,
  String key,
  Object value, {
  bool live = false,
}) {
  if (m.containsKey(key)) return;
  m[key] = value;
  c.note(key, live ? 'taken from the live setting' : 'defaulted');
}

List<dynamic> _list(Map<String, dynamic> m, String key) =>
    m[key] as List<dynamic>? ?? const [];

Map<String, dynamic> _map(Map<String, dynamic> m, String key) =>
    m.putIfAbsent(key, () => <String, dynamic>{}) as Map<String, dynamic>;
