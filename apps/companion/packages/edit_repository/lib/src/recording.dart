import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:edit_repository/src/edit_source.dart';
import 'package:edit_repository/src/take_edit.dart';

/// Files of a take that follow each other in time, read a little at a time: a
/// take can be longer than the memory of a phone. Only the files that it reads
/// from are open: a remade sound has many, and an app cannot have hundreds
/// open. It reads without waiting, so it is for an isolate.
class Recording {
  const new _(this._files, this._takeId);

  /// Opens [names] in the folder of the take of [edit].
  ///
  /// Throws: an [EditSourceException] when one is not there, or is not what a
  /// take has: 32-bit floats, or 24-bit numbers.
  factory open(TakeEdit edit, List<String> names) {
    final EditSource(:folder, :takeId) = edit.source;
    final files = <_WavFile>[];
    try {
      var start = 0;
      for (final name in names) {
        final file = _WavFile.open('$folder/$name', start: start);
        files.add(file);
        start += file.frames;
      }
      return Recording._(files, takeId);
    } on FileSystemException {
      throw EditSourceException(takeId);
    } on FormatException {
      throw EditSourceException(takeId);
    }
  }

  final List<_WavFile> _files;
  final String _takeId;

  /// Whether left and right are the same in all of it.
  bool get isMono => _files.every((file) => file.channels == 1);

  /// Puts [length] frames from [from] on at the start of [left] and [right].
  /// Those that are not there are silence.
  ///
  /// Throws: an [EditSourceException] when a file cannot be read any more.
  void read(int from, int length, Float64List left, Float64List right) {
    left.fillRange(0, length, 0);
    right.fillRange(0, length, 0);
    for (final file in _files) {
      final start = math.max(from, file.start);
      final end = math.min(from + length, file.start + file.frames);
      if (start >= end) {
        file.close();
        continue;
      }
      final Float32List samples;
      try {
        samples = file.read(start - file.start, end - start);
      } on FileSystemException {
        throw EditSourceException(_takeId);
      }
      final channels = file.channels;
      final second = channels > 1 ? 1 : 0;
      for (var frame = 0; frame < end - start; frame++) {
        left[start - from + frame] = samples[frame * channels];
        right[start - from + frame] = samples[frame * channels + second];
      }
    }
  }

  /// Closes its files.
  void close() {
    for (final file in _files) {
      file.close();
    }
  }
}

/// A WAV file of 32-bit floats, or of 24-bit numbers as the console's finished
/// mix is (SEG-350). The parts of a take have a chunk of their own before the
/// samples, and its stems do not.
class _WavFile {
  new _(
    this._path, {
    required this.start,
    required this.channels,
    required this.frames,
    required this._sampleBytes,
    required this._data,
  });

  factory open(String path, {required int start}) {
    final file = File(path).openSync();
    try {
      return _WavFile._read(path, file, start: start);
    } finally {
      file.closeSync();
    }
  }

  factory _read(String path, RandomAccessFile file, {required int start}) {
    final length = file.lengthSync();
    if (_text(file.readSync(12)) case final riff
        when !riff.startsWith('RIFF') || !riff.endsWith('WAVE')) {
      throw const FormatException('Not a WAV file');
    }
    int? channels;
    var sampleBytes = 0;
    while (true) {
      final chunk = file.readSync(8);
      if (chunk.length < 8) throw const FormatException('No samples');
      final body = file.positionSync();
      final size = ByteData.sublistView(chunk).getUint32(4, Endian.little);
      switch (_text(chunk).substring(0, 4)) {
        case 'fmt ':
          final format = ByteData.sublistView(file.readSync(16));
          channels = format.getUint16(2, Endian.little);
          sampleBytes = switch ((
            format.getUint16(0, Endian.little),
            format.getUint16(14, Endian.little),
          )) {
            (3, 32) => 4,
            (1, 24) => 3,
            _ => throw const FormatException('Not a format of a take'),
          };
          if (channels == 0) throw const FormatException('No channels');
        case 'data' when channels != null:
          // A recording that was cut short did not write its size.
          final there = length - body;
          final bytes = size == 0 || size > there ? there : size;
          return _WavFile._(
            path,
            start: start,
            channels: channels,
            frames: bytes ~/ (channels * sampleBytes),
            sampleBytes: sampleBytes,
            data: body,
          );
      }
      file.setPositionSync(body + size + size % 2);
    }
  }

  final String _path;

  /// The file while it is read from.
  RandomAccessFile? _file;

  /// Its first frame, counted from the start of the first file.
  final int start;

  final int channels;
  final int frames;
  final int _sampleBytes;
  final int _data;

  Float32List _samples = Float32List(0);
  Uint8List _packed = Uint8List(0);

  /// The samples of [length] frames from [from] on. The next call writes over
  /// them.
  Float32List read(int from, int length) {
    final count = length * channels;
    if (_samples.length < count) _samples = Float32List(count);
    if (_sampleBytes == 3) {
      if (_packed.length < count * 3) _packed = Uint8List(count * 3);
      _fill(Uint8List.sublistView(_packed, 0, count * 3), from);
      for (var index = 0; index < count; index++) {
        final at = index * 3;
        final value =
            _packed[at] | _packed[at + 1] << 8 | _packed[at + 2] << 16;
        _samples[index] = value.toSigned(24) / 0x800000;
      }
    } else {
      // Phones are little endian, as the file is.
      _fill(Uint8List.sublistView(_samples, 0, count), from);
    }
    return _samples;
  }

  /// Fills [bytes] with what the file has from the frame [from] on.
  void _fill(Uint8List bytes, int from) {
    final file = (_file ??= File(_path).openSync())
      ..setPositionSync(_data + from * channels * _sampleBytes);
    for (var at = 0; at < bytes.length;) {
      final read = file.readIntoSync(bytes, at);
      if (read == 0) throw const FileSystemException('The file got shorter');
      at += read;
    }
  }

  void close() {
    _file?.closeSync();
    _file = null;
  }
}

String _text(Uint8List bytes) => String.fromCharCodes(bytes);
