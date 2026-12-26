import 'package:ableton_preset/ableton_preset.dart';
import 'package:instrument_repository/src/models/sound.dart';
import 'package:segno_engine/segno_engine.dart';

const _group = 'SampleWarpProperties/';
const _marker = '${_group}WarpMarkers/WarpMarker.';
const _onset = '${_group}Onsets/UserOnsets/OnsetEvent.';
const _meter = '${_group}TimeSignature/TimeSignatures/RemoteableTimeSignature/';

/// The numbers a warp is read from, but for its markers and onsets.
const _settings = [
  '${_group}WarpMode',
  '${_group}TransientResolution',
  '${_group}TransientLoopMode',
  '${_group}TransientEnvelope',
  '${_group}Onsets/HasUserOnsets',
  '${_meter}Numerator',
  '${_meter}Denominator',
];

/// Whether a sample zone's setting [name] is one of its warp's
/// ([warpSettings]) rather than one the engine takes as a number.
bool isWarpSetting(String name) => name.startsWith(_group);

/// The settings of [part], a zone as a preset stores it, that say how its
/// sample follows the tempo, by their names in the zone. None when it does
/// not; null when it does in a way this build does not play.
Map<String, double>? warpSettings(Map<String, StoredValue> part) {
  if (part['${_group}IsWarped']?.raw != 'true') return const {};
  final values = <String, double>{};
  for (final name in _settings) {
    final value = _number(part[name]);
    if (value == null) return null;
    values[name] = value;
  }
  for (final MapEntry(key: name, value: stored) in part.entries) {
    if (!name.startsWith(_marker) && !name.startsWith(_onset)) continue;
    final value = _number(stored);
    if (value == null) return null;
    values[name] = value;
  }
  final played = _warpOf(values, sampleRate: 48000, frames: 1, onsets: []);
  return played == null ? null : values;
}

/// How [zone] stretches [sample], or null when it plays it as it is.
InstrumentSampleWarp? warpOf(SampleZone zone, LiveSample sample) => _warpOf(
  zone.values,
  sampleRate: sample.sampleRate,
  frames: sample.frames,
  onsets: sample.onsets,
);

InstrumentSampleWarp? _warpOf(
  Map<String, double> values, {
  required double sampleRate,
  required int frames,
  required List<int> onsets,
}) {
  // The other modes are not played.
  final mode = switch (values['${_group}WarpMode']) {
    0 => SampleWarpMode.beats,
    3 => SampleWarpMode.rePitch,
    _ => null,
  };
  if (mode == null) return null;
  final at = <double>[];
  final beats = <double>[];
  for (var i = 0; values['$_marker$i/SecTime'] != null; i++) {
    at.add(values['$_marker$i/SecTime']! * sampleRate);
    beats.add(values['$_marker$i/BeatTime'] ?? double.nan);
  }
  final hits = <int>[];
  if (values['${_group}Onsets/HasUserOnsets'] == 1) {
    for (var i = 0; values['$_onset$i/Time'] != null; i++) {
      final frame = (values['$_onset$i/Time']! * sampleRate).toInt();
      if (frame < 0 || frame > frames) continue;
      if (hits.isEmpty || frame > hits.last) hits.add(frame);
    }
  } else {
    hits.addAll(onsets);
  }
  final repeat = values['${_group}TransientLoopMode'] ?? 0;
  final envelope = (values['${_group}TransientEnvelope'] ?? 100) / 100;
  final warp = InstrumentSampleWarp(
    mode: mode,
    repeat: SampleWarpRepeat
        .values[repeat.toInt().clamp(0, SampleWarpRepeat.values.length - 1)],
    grid: _gridOf(values),
    envelope: envelope.clamp(0, 1),
    frames: at,
    beats: beats,
    onsets: hits,
  );
  return warp.isValidFor(frames) ? warp : null;
}

/// The beats each segment lasts: a bar, a half note down to a 1/32, or 0
/// for one from each onset to the next.
double _gridOf(Map<String, double> values) =>
    switch (values['${_group}TransientResolution']) {
      0 =>
        (values['${_meter}Numerator'] ?? 4) *
            4 /
            (values['${_meter}Denominator'] ?? 4),
      1 => 2,
      2 => 1,
      3 => 0.5,
      4 => 0.25,
      5 => 0.125,
      _ => 0,
    };

double? _number(StoredValue? stored) {
  final value = switch (stored?.raw) {
    'true' => 1.0,
    'false' => 0.0,
    final raw => double.tryParse(raw ?? ''),
  };
  return value == null || !value.isFinite ? null : value;
}
