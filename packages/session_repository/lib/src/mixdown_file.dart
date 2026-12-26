import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:wav_codec/wav_codec.dart';

/// A loop to be mixed: the WAV a save wrote for it, its format, and its gain.
typedef MixedLoop = ({String path, int frames, int channels, double gain});

/// Writes the mix of [loops], each repeated over [frames], as the mono WAV
/// [path], flushed to the device. Of a stereo loop it takes the mean of the
/// two sides.
///
/// Off the UI isolate, a block at a time: it takes one block of memory per
/// loop, however long they are.
Future<void> writeMixdown(
  String path,
  List<MixedLoop> loops, {
  required int frames,
  required int sampleRate,
}) => Isolate.run(() async {
  final open = <_LoopReader>[];
  try {
    for (final loop in loops) {
      open.add(_LoopReader(loop));
    }
    await WavCodec.writeFloat32(
      File(path),
      (to) async {
        final block = Float32List(math.min(_blockSamples, frames));
        for (var at = 0; at < frames; at += block.length) {
          final mix = Float32List.sublistView(
            block,
            0,
            math.min(block.length, frames - at),
          )..fillRange(0, math.min(block.length, frames - at), 0);
          for (final loop in open) {
            loop.addTo(mix, at);
          }
          to.writeFromSync(Uint8List.sublistView(mix));
        }
      },
      frames: frames,
      sampleRate: sampleRate,
      channels: 1,
    );
  } finally {
    for (final loop in open) {
      loop.close();
    }
  }
});

const int _blockSamples = 1 << 16;

class _LoopReader {
  new(this._loop)
    : _file = File(_loop.path).openSync(),
      _window = Float32List(
        math.min(_blockSamples, _loop.frames * _loop.channels),
      );

  final MixedLoop _loop;
  final RandomAccessFile _file;

  /// The [_held] frames of the loop from [_from] on.
  final Float32List _window;
  int _from = 0;
  int _held = 0;

  /// One sample, to round a mean to 32 bits before the gain, as a mono
  /// recording is.
  final Float32List _mean = Float32List(1);

  /// Adds the loop, repeated for ever, to [mix]: the frames from [at] on.
  void addTo(Float32List mix, int at) {
    final gain = _loop.gain;
    for (var done = 0; done < mix.length;) {
      final frame = (at + done) % _loop.frames;
      if (frame < _from || frame >= _from + _held) _read(frame);
      final offset = frame - _from;
      final count = math.min(_held - offset, mix.length - done);
      if (_loop.channels == 1) {
        for (var i = 0; i < count; i++) {
          mix[done + i] += _window[offset + i] * gain;
        }
      } else {
        for (var i = 0; i < count; i++) {
          final left = 2 * (offset + i);
          _mean[0] = (_window[left] + _window[left + 1]) * 0.5;
          mix[done + i] += _mean[0] * gain;
        }
      }
      done += count;
    }
  }

  void _read(int frame) {
    final channels = _loop.channels;
    final count = math.min(_window.length ~/ channels, _loop.frames - frame);
    final bytes = Uint8List.sublistView(_window, 0, count * channels);
    _file.setPositionSync(
      WavCodec.headerBytes + frame * channels * Float32List.bytesPerElement,
    );
    for (var at = 0; at < bytes.length;) {
      final read = _file.readIntoSync(bytes, at);
      if (read <= 0) {
        throw FileSystemException('the recording is cut short', _loop.path);
      }
      at += read;
    }
    _from = frame;
    _held = count;
  }

  void close() => _file.closeSync();
}
