import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:edit_repository/src/edit_source.dart';
import 'package:edit_repository/src/take_edit.dart';

/// Files of a take that follow each other in time, read a little at a time: a
/// take can be longer than the memory of a phone. It reads without waiting, so
/// it is for an isolate.
class Recording {
  const new _(this._files, this._takeId);

  /// Opens [names] in the folder of the take of [edit].
  ///
  /// Throws: an [EditSourceException] when one is not there, or is not what a
  /// take has: 32-bit floats.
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
      if (start >= end) continue;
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

/// A WAV file of 32-bit floats. The parts of a take have a chunk of their own
/// before the samples, and its stems do not.
class _WavFile {
  new _(
    this._file, {
    required this.start,
    required this.channels,
    required this.frames,
    required this._data,
  });

  factory open(String path, {required int start}) {
    final file = File(path).openSync();
    final length = file.lengthSync();
    if (_text(file.readSync(12)) case final riff
        when !riff.startsWith('RIFF') || !riff.endsWith('WAVE')) {
      throw const FormatException('Not a WAV file');
    }
    int? channels;
    while (true) {
      final chunk = file.readSync(8);
      if (chunk.length < 8) throw const FormatException('No samples');
      final body = file.positionSync();
      final size = ByteData.sublistView(chunk).getUint32(4, Endian.little);
      switch (_text(chunk).substring(0, 4)) {
        case 'fmt ':
          final format = ByteData.sublistView(file.readSync(16));
          channels = format.getUint16(2, Endian.little);
          if (format.getUint16(0, Endian.little) != 3 ||
              format.getUint16(14, Endian.little) != 32 ||
              channels == 0) {
            throw const FormatException('Not 32-bit floats');
          }
        case 'data' when channels != null:
          // A recording that was cut short did not write its size.
          final there = length - body;
          final bytes = size == 0 || size > there ? there : size;
          return _WavFile._(
            file,
            start: start,
            channels: channels,
            frames: bytes ~/ (channels * Float32List.bytesPerElement),
            data: body,
          );
      }
      file.setPositionSync(body + size + size % 2);
    }
  }

  final RandomAccessFile _file;

  /// Its first frame, counted from the start of the first file.
  final int start;

  final int channels;
  final int frames;
  final int _data;

  Float32List _samples = Float32List(0);

  /// The samples of [length] frames from [from] on. The next call writes over
  /// them.
  Float32List read(int from, int length) {
    final count = length * channels;
    if (_samples.length < count) _samples = Float32List(count);
    // Phones are little endian, as the file is.
    final bytes = Uint8List.sublistView(_samples, 0, count);
    _file.setPositionSync(
      _data + from * channels * _samples.elementSizeInBytes,
    );
    for (var at = 0; at < bytes.length;) {
      final read = _file.readIntoSync(bytes, at);
      if (read == 0) throw const FileSystemException('The file got shorter');
      at += read;
    }
    return _samples;
  }

  void close() => _file.closeSync();
}

String _text(Uint8List bytes) => String.fromCharCodes(bytes);
