import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:edit_repository/src/edit_run.dart';
import 'package:edit_repository/src/edit_sound.dart';
import 'package:edit_repository/src/edit_source.dart';
import 'package:edit_repository/src/missing_sound.dart';
import 'package:edit_repository/src/mixdown.dart';
import 'package:edit_repository/src/recording.dart';
import 'package:edit_repository/src/remade_sound.dart';
import 'package:edit_repository/src/take_edit.dart';

/// Files to write of an edit. It works without waiting, so [write] is for an
/// isolate.
class MixdownJob {
  /// The files of [kind] called after [name] in the folder [to]: one for the
  /// song, or one for each track that is heard.
  factory({
    required TakeEdit edit,
    required String to,
    required String name,
    required MixdownKind kind,
  }) {
    final heard = [
      for (final (index, track) in edit.tracks.indexed)
        if (isHeard(edit, index)) (index: index, name: track.name),
    ];
    final song = '$to/${_fileName(name)}';
    if (kind == MixdownKind.song) {
      return MixdownJob._(
        edit: edit,
        files: [
          (
            path: '$song.wav',
            tracks: [for (final track in heard) track.index],
            isPlaced: true,
          ),
        ],
      );
    }
    final names = <String>{};
    return MixdownJob._(
      edit: edit,
      files: [
        for (final track in heard)
          (
            path: '$song - ${_unlike(names, _fileName(track.name))}.wav',
            tracks: [track.index],
            isPlaced: false,
          ),
      ],
    );
  }

  const new _({required this.edit, required this.files});

  /// What is written.
  final TakeEdit edit;

  /// Each file, the tracks in it, and whether they have their places left and
  /// right.
  final List<({String path, List<int> tracks, bool isPlaced})> files;

  /// The paths of [files].
  List<String> get paths => [for (final file in files) file.path];

  /// Where the file for [path] is until it is whole.
  static String unfinished(String path) => '$path.part';

  /// Writes the files of [paths] as [unfinished] ones, and tells [onProgress]
  /// how much is done.
  ///
  /// Throws: a [MissingSoundException] when a track that is heard has changed
  /// pedals whose sound is not whole here, an [EditSourceException] when a file
  /// of the take is not there, and a [MixdownException] when they cannot be
  /// written.
  void write(void Function(double progress) onProgress) {
    final missing = missingSoundsOf(edit)
        .where((sound) => isHeard(edit, sound.track))
        .toList();
    if (missing.isNotEmpty) throw MissingSoundException(missing);
    final length = edit.length;
    final outputs = <_Output>[];
    try {
      for (final (:path, :tracks, :isPlaced) in files) {
        final sounds = [
          for (final track in tracks)
            _TrackSound.open(edit, track, isPlaced: isPlaced),
        ];
        final channels = isPlaced || !sounds.every((sound) => sound.isMono)
            ? 2
            : 1;
        outputs.add(_Output(path, sounds, channels, length: length));
      }
      var peak = 1.0;
      for (var at = 0; at < length; at += _framesAtOnce) {
        final frames = math.min(_framesAtOnce, length - at);
        for (final output in outputs) {
          peak = math.max(peak, output.mix(at, frames));
        }
        onProgress(_mixed * at / length);
      }
      // One level for all of them, or they would not fit together any more.
      for (final (index, output) in outputs.indexed) {
        onProgress(_mixed + (1 - _mixed) * index / outputs.length);
        output.finish(1 / peak, sampleRate: edit.sampleRate);
      }
    } finally {
      for (final output in outputs) {
        output.close();
      }
    }
  }

  static const int _framesAtOnce = 8192;

  /// How much of the work the first of the two passes is, about.
  static const double _mixed = 0.8;
}

/// What a track sounds, and the files it is in.
class _TrackSound {
  const new _(this._lanes);

  factory open(TakeEdit edit, int track, {required bool isPlaced}) {
    final EditTrack(:lanes, :wet, :pan, :heard) = edit.tracks[track];
    final sounds = soundsOf(edit, track, within: (from: 0, to: edit.length));
    final opened = <_LaneSound>[];
    for (final dry in [false, true]) {
      final runs = sounds.where((run) => run.dry == dry).toList();
      if (runs.isEmpty) continue;
      final remade = remadeLane(edit, track, dry: dry);
      for (final lane in remade != null ? [remade] : (dry ? lanes : wet)) {
        final place = switch (isPlaced) {
          true => (pan + lane.pan).clamp(-1.0, 1.0),
          // The places of the lanes are in what was heard, so they are in what
          // is brought in beside it.
          false => dry && heard != null && remade == null ? lane.pan : 0.0,
        };
        final far = math.cos(place.abs() * math.pi / 2);
        final files = dry && remade == null ? [?lane.dry] : lane.files;
        if (files.isEmpty) throw EditSourceException(edit.source.takeId);
        opened.add((
          recording: Recording.open(edit, files),
          runs: runs,
          left: place > 0 ? far : 1,
          right: place < 0 ? far : 1,
        ));
      }
    }
    return _TrackSound._(opened);
  }

  final List<_LaneSound> _lanes;

  // What was read of one lane.
  static final Float64List _left = Float64List(MixdownJob._framesAtOnce);
  static final Float64List _right = Float64List(MixdownJob._framesAtOnce);

  bool get isMono =>
      _lanes.every((lane) => lane.recording.isMono && lane.left == lane.right);

  /// Adds the frames of the song from [at] on to [left] and [right].
  void addTo(Float64List left, Float64List right, int at, int frames) {
    for (final lane in _lanes) {
      for (final run in lane.runs) {
        final start = math.max(at, run.at);
        final end = math.min(at + frames, run.end);
        if (start >= end) continue;
        final gains = _Gains(run, start - run.at);
        final from = run.from + start - run.at;
        lane.recording.read(from, end - start, _left, _right);
        for (var frame = 0; frame < end - start; frame++) {
          final gain = gains.at(frame);
          left[start - at + frame] += _left[frame] * gain * lane.left;
          right[start - at + frame] += _right[frame] * gain * lane.right;
        }
      }
    }
  }

  void close() {
    for (final lane in _lanes) {
      lane.recording.close();
    }
  }
}

/// A lane, when it sounds, and how much of it is on each side.
typedef _LaneSound = ({
  Recording recording,
  List<EditRun> runs,
  double left,
  double right,
});

/// The levels of a run for frames that only go up, counted from [_start].
class _Gains {
  new(this._run, this._start);

  final EditRun _run;
  final int _start;

  int _next = 0;
  double _gain = 0;
  double _step = 0;
  int _from = 0;

  double at(int frame) {
    final levels = _run.levels;
    final at = _start + frame;
    while (_next < levels.length && levels[_next].at <= at) {
      final level = levels[_next++];
      _from = level.at;
      _gain = level.gain;
      _step = _next < levels.length
          ? (levels[_next].gain - level.gain) / (levels[_next].at - level.at)
          : 0;
    }
    return _gain + _step * (at - _from);
  }
}

/// A file that is written: first as floats, because its loudest sample is known
/// only at the end, and then in the same place as 24 bits, which are shorter.
class _Output {
  factory(
    String path,
    List<_TrackSound> sounds,
    int channels, {
    required int length,
  }) {
    try {
      if (length * channels * _bytes + _header > 0xFFFFFFFF) {
        throw const FileSystemException('Too long for a WAV file');
      }
      final file = File(MixdownJob.unfinished(path));
      file.parent.createSync(recursive: true);
      return _Output._(
        path,
        sounds,
        channels,
        length,
        // It is read again too.
        file.openSync(mode: FileMode.write),
      );
    } on FileSystemException {
      throw MixdownException(path);
    }
  }

  new _(this._path, this._sounds, this._channels, this._length, this._file);

  static const int _header = 44;
  static const int _bytes = 3;

  final String _path;
  final List<_TrackSound> _sounds;
  final int _channels;
  final int _length;
  final RandomAccessFile _file;

  final Float64List _left = Float64List(MixdownJob._framesAtOnce);
  final Float64List _right = Float64List(MixdownJob._framesAtOnce);
  late final Float32List _samples = Float32List(_left.length * _channels);

  /// Writes [frames] frames of the song from [at] on, and says how loud the
  /// loudest is.
  double mix(int at, int frames) {
    _left.fillRange(0, frames, 0);
    _right.fillRange(0, frames, 0);
    for (final sound in _sounds) {
      sound.addTo(_left, _right, at, frames);
    }
    var peak = 0.0;
    for (var frame = 0; frame < frames; frame++) {
      _samples[frame * _channels] = _left[frame];
      if (_channels == 2) _samples[frame * 2 + 1] = _right[frame];
      peak = math.max(peak, math.max(_left[frame].abs(), _right[frame].abs()));
    }
    _onDisk(() {
      final bytes = Uint8List.sublistView(_samples, 0, frames * _channels);
      _file
        ..setPositionSync(
          _header + at * _channels * _samples.elementSizeInBytes,
        )
        ..writeFromSync(bytes);
    });
    return peak;
  }

  /// Makes the samples 24 bits, each times [gain], and writes the header.
  void finish(double gain, {required int sampleRate}) {
    final count = _length * _channels;
    final bytes = Uint8List.sublistView(_samples);
    final packed = Uint8List(_samples.length * _bytes);
    _onDisk(() {
      for (var at = 0; at < count; at += _samples.length) {
        final samples = math.min(_samples.length, count - at);
        _file.setPositionSync(_header + at * _samples.elementSizeInBytes);
        final wanted = samples * _samples.elementSizeInBytes;
        for (var read = 0; read < wanted;) {
          read += _file.readIntoSync(bytes, read, wanted);
        }
        for (var index = 0; index < samples; index++) {
          final value = (_samples[index] * gain * _full).round().clamp(
            -_full,
            _full - 1,
          );
          packed[index * _bytes] = value;
          packed[index * _bytes + 1] = value >> 8;
          packed[index * _bytes + 2] = value >> 16;
        }
        _file
          ..setPositionSync(_header + at * _bytes)
          ..writeFromSync(packed, 0, samples * _bytes);
      }
      final data = count * _bytes;
      _file
        // A chunk has an even length.
        ..truncateSync(_header + data + data % 2)
        ..setPositionSync(0)
        ..writeFromSync(_headerOf(data, sampleRate: sampleRate))
        ..flushSync();
    });
  }

  void close() {
    _file.closeSync();
    for (final sound in _sounds) {
      sound.close();
    }
  }

  /// What 1.0 is in 24 bits.
  static const int _full = 1 << 23;

  void _onDisk(void Function() work) {
    try {
      work();
    } on FileSystemException {
      throw MixdownException(_path);
    }
  }

  Uint8List _headerOf(int data, {required int sampleRate}) {
    final header = Uint8List(_header)
      ..setAll(0, 'RIFF'.codeUnits)
      ..setAll(8, 'WAVEfmt '.codeUnits)
      ..setAll(36, 'data'.codeUnits);
    ByteData.sublistView(header)
      ..setUint32(4, _header - 8 + data + data % 2, Endian.little)
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little)
      ..setUint16(22, _channels, Endian.little)
      ..setUint32(24, sampleRate, Endian.little)
      ..setUint32(28, sampleRate * _channels * _bytes, Endian.little)
      ..setUint16(32, _channels * _bytes, Endian.little)
      ..setUint16(34, _bytes * 8, Endian.little)
      ..setUint32(40, data, Endian.little);
    return header;
  }
}

/// [name] without what a file cannot be called.
String _fileName(String name) =>
    name.replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1f]'), '-').trim();

/// [name], with a number when one like it is in [names] already.
String _unlike(Set<String> names, String name) {
  var unlike = name;
  for (var number = 2; !names.add(unlike.toLowerCase()); number++) {
    unlike = '$name $number';
  }
  return unlike;
}
