import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:segno_engine/segno_engine.dart' show HeldImage;
import 'package:wav_codec/wav_codec.dart';

/// A loop in a bundle's audio file, read a block at a time to be mixed: a
/// mixdown takes one block of memory per lane, however long the loops are.
class LoopFile {
  new _(this._file, this.frames, this._channels, this._window);

  /// Opens the WAV a save wrote at [path], [frames] frames of [channels].
  static Future<LoopFile> open(
    String path, {
    required int frames,
    required int channels,
  }) async => LoopFile._(
    await File(path).open(),
    frames,
    channels,
    Float32List(math.min(HeldImage.blockSamples, frames * channels)),
  );

  final RandomAccessFile _file;

  /// The loop's length.
  final int frames;
  final int _channels;

  /// The [_held] frames of the loop from [_from] on.
  final Float32List _window;
  int _from = 0;
  int _held = 0;

  /// Adds the loop, repeated for ever, to [mix] at [volume]: the frames from
  /// [at] on. Of a stereo one the mean of its two sides.
  Future<void> addTo(Float32List mix, int at, double volume) async {
    // Rounded to 32 bits before the volume, as a mono recording is.
    final mean = Float32List(1);
    for (var done = 0; done < mix.length;) {
      final frame = (at + done) % frames;
      if (frame < _from || frame >= _from + _held) await _read(frame);
      final offset = frame - _from;
      final count = math.min(_held - offset, mix.length - done);
      if (_channels == 1) {
        for (var i = 0; i < count; i++) {
          mix[done + i] += _window[offset + i] * volume;
        }
      } else {
        for (var i = 0; i < count; i++) {
          final left = 2 * (offset + i);
          mean[0] = (_window[left] + _window[left + 1]) * 0.5;
          mix[done + i] += mean[0] * volume;
        }
      }
      done += count;
    }
  }

  Future<void> _read(int frame) async {
    final count = math.min(_window.length ~/ _channels, frames - frame);
    final bytes = Uint8List.sublistView(_window, 0, count * _channels);
    await _file.setPosition(
      WavCodec.headerBytes + frame * _channels * Float32List.bytesPerElement,
    );
    for (var at = 0; at < bytes.length;) {
      final read = await _file.readInto(bytes, at);
      if (read <= 0) {
        throw FileSystemException('the recording is cut short', _file.path);
      }
      at += read;
    }
    _from = frame;
    _held = count;
  }

  /// Closes the file.
  Future<void> close() => _file.close();
}
