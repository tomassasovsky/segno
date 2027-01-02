import 'package:edit_repository/src/edit_source.dart';
import 'package:edit_repository/src/take_edit.dart';
import 'package:edit_repository/src/track_pedals.dart';

/// The version this app writes, and the only one it reads.
const int editDocumentVersion = 2;

/// The document of [edit]. The folder of the take is not in it: it is another
/// one after an update of the app.
Map<String, Object?> editToJson(TakeEdit edit) => {
  'version': editDocumentVersion,
  'sampleRate': edit.sampleRate,
  'frames': edit.frames,
  'bars': edit.bars,
  'beats': edit.beats,
  'beatChecked': edit.beatChecked,
  'tracks': [
    for (final track in edit.tracks)
      {
        'name': track.name,
        'channel': ?track.channel,
        'input': ?track.input,
        'heard': ?track.heard,
        if (track.pedals case final pedals?) 'pedals': _pedalsToJson(pedals),
        'level': track.level,
        'pan': track.pan,
        'remadePan': track.remadePan,
        'late': track.late,
        'muted': track.muted,
        'alone': track.alone,
        'lanes': [
          for (final lane in track.lanes)
            {'files': lane.files, 'dry': ?lane.dry, 'pan': lane.pan},
        ],
      },
  ],
  'columns': [
    for (final column in edit.columns)
      {
        'part': column.part,
        'name': column.name,
        'start': column.start,
        'length': column.length,
        'round': ?column.roundLength,
        'cells': [for (final cell in column.cells) _cellToJson(cell)],
      },
  ],
};

Map<String, Object?> _pedalsToJson(TrackPedals pedals) => {
  'chains': {
    for (final MapEntry(key: chain, :value) in pedals.chains.entries)
      chain: [
        for (final EditPedal(:slot, :look, :on, :values) in value)
          {
            'slot': slot,
            'look': ?look,
            'on': ?on,
            if (values.isNotEmpty)
              'values': {
                for (final MapEntry(key: control, :value) in values.entries)
                  '$control': value,
              },
          },
      ],
  },
  if (pedals.sound case final sound?) 'sound': _soundToJson(sound),
  'before': pedals.before.map(_soundToJson).toList(),
};

Map<String, Object?> _soundToJson(RemadeSound sound) => {
  'played': sound.played,
  'unmuted': sound.unmuted,
};

// A long take has thousands of these, so it says only what is not usual.
Map<String, Object?> _cellToJson(EditCell cell) => {
  'on': cell.on,
  'from': cell.from,
  if (cell.gain != 1) 'gain': cell.gain,
  if (cell.fadeFrom != 1) 'fadeFrom': cell.fadeFrom,
  if (cell.fadeTo != 1) 'fadeTo': cell.fadeTo,
  'bars': ?cell.barMap,
  if (cell.dry) 'dry': true,
  if (cell.ringing) 'ringing': true,
};

/// The edit of [source] in [json].
///
/// Throws: a [FormatException] when it has another version or shape.
TakeEdit editFromJson(Map<String, Object?> json, {required EditSource source}) {
  if (json['version'] != editDocumentVersion) {
    throw const FormatException('Not a version of an edit this app reads');
  }
  final tracks = _list(json['tracks'], _track);
  final columns = _list(json['columns'], _column);
  if (columns.isEmpty ||
      columns.any((column) => column.cells.length != tracks.length)) {
    throw const FormatException('Not a cell for each track');
  }
  return TakeEdit(
    source: source,
    sampleRate: _as(json['sampleRate']),
    frames: _as(json['frames']),
    bars: _as(json['bars']),
    beats: _as(json['beats']),
    beatChecked: _as(json['beatChecked']),
    tracks: tracks,
    columns: columns,
  );
}

EditTrack _track(Object? value) {
  final json = _as<Map<String, Object?>>(value);
  return EditTrack(
    name: _as(json['name']),
    channel: _as(json['channel']),
    input: _as(json['input']),
    heard: _as(json['heard']),
    pedals: json['pedals'] == null ? null : _pedals(json['pedals']),
    level: _number(json['level']),
    pan: _number(json['pan']),
    remadePan: _number(json['remadePan']),
    late: _as(json['late']),
    muted: _as(json['muted']),
    alone: _as(json['alone']),
    lanes: _list(json['lanes'], _lane),
  );
}

TrackPedals _pedals(Object? value) {
  final json = _as<Map<String, Object?>>(value);
  return TrackPedals(
    chains: {
      for (final MapEntry(key: chain, :value) in _as<Map<String, Object?>>(
        json['chains'],
      ).entries)
        chain: _list(value, _pedal),
    },
    sound: json['sound'] == null ? null : _sound(json['sound']),
    before: _list(json['before'], _sound),
  );
}

EditPedal _pedal(Object? value) {
  final json = _as<Map<String, Object?>>(value);
  return EditPedal(
    _as(json['slot']),
    look: _as(json['look']),
    on: _as(json['on']),
    values: {
      for (final MapEntry(key: control, :value) in _as<Map<String, Object?>>(
        json['values'] ?? const <String, Object?>{},
      ).entries)
        int.parse(control): _number(value),
    },
  );
}

RemadeSound _sound(Object? value) {
  final json = _as<Map<String, Object?>>(value);
  return RemadeSound(
    played: _as(json['played']),
    unmuted: _as(json['unmuted']),
  );
}

EditLane _lane(Object? value) {
  final json = _as<Map<String, Object?>>(value);
  return EditLane(
    files: _list(json['files'], _as),
    dry: _as(json['dry']),
    pan: _number(json['pan']),
  );
}

EditColumn _column(Object? value) {
  final json = _as<Map<String, Object?>>(value);
  return EditColumn(
    part: _as(json['part']),
    name: _as(json['name']),
    start: _as(json['start']),
    length: _as(json['length']),
    roundLength: _as(json['round']),
    cells: _list(json['cells'], _cell),
  );
}

EditCell _cell(Object? value) {
  final json = _as<Map<String, Object?>>(value);
  return EditCell(
    on: _as(json['on']),
    from: _as(json['from']),
    gain: _number(json['gain'] ?? 1),
    fadeFrom: _number(json['fadeFrom'] ?? 1),
    fadeTo: _number(json['fadeTo'] ?? 1),
    barMap: json['bars'] == null ? null : _list(json['bars'], _as),
    dry: _as(json['dry'] ?? false),
    ringing: _as(json['ringing'] ?? false),
  );
}

// JSON does not tell 1 from 1.0.
double _number(Object? value) => _as<num>(value).toDouble();

List<T> _list<T>(Object? value, T Function(Object? value) read) =>
    _as<List<Object?>>(value).map(read).toList();

T _as<T>(Object? value) => value is T
    ? value
    : throw FormatException('Expected $T, not ${value.runtimeType}');
