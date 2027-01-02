import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:meta/meta.dart';

/// Decoded contents of a WAV file: interleaved [samples] plus the format.
@immutable
class WavData {
  /// Creates a [WavData].
  const new({
    required this.samples,
    required this.sampleRate,
    required this.channels,
  });

  /// Interleaved PCM samples in `-1..1`.
  final Float32List samples;

  /// Sample rate in Hz.
  final int sampleRate;

  /// Number of interleaved channels.
  final int channels;

  /// Frames (samples per channel).
  int get frames => channels > 0 ? samples.length ~/ channels : 0;
}

/// What a WAV file holds: `frames` of `channels` interleaved samples each, from
/// byte `offset` on.
typedef WavFormat = ({int sampleRate, int channels, int frames, int offset});

/// Minimal 32-bit IEEE-float WAV codec — the lossless format Segno stores its
/// loop stems and mixdowns in. Bytes are written/read little-endian regardless
/// of host endianness, so files are portable across desktop targets.
abstract final class WavCodec {
  /// The bytes [encodeFloat32] writes before the samples.
  static const int headerBytes = 44;

  // Largest data-chunk byte count for which the RIFF chunk-size field
  // (36 + dataBytes) still fits in an unsigned 32-bit int. Beyond this,
  // ByteData.setUint32 would silently wrap instead of throwing.
  static const int _maxDataBytes = 0xFFFFFFFF - 36;

  /// Throws [ArgumentError] if [dataBytes] would overflow the WAV header's
  /// 32-bit chunk-size fields. Exposed (`@visibleForTesting`) so the exact
  /// boundary can be tested without allocating a ~4 GiB sample buffer.
  @visibleForTesting
  static void checkDataSize(int dataBytes) {
    if (dataBytes > _maxDataBytes) {
      throw ArgumentError(
        'WAV data size of $dataBytes bytes (from `samples`) exceeds the '
        '32-bit RIFF/data chunk-size limit of $_maxDataBytes bytes',
      );
    }
  }

  /// Encodes interleaved [samples] as a 32-bit float WAV byte stream.
  ///
  /// Throws [ArgumentError] if [samples] is large enough that the WAV
  /// header's 32-bit chunk-size fields would overflow (see [checkDataSize]).
  static Uint8List encodeFloat32({
    required Float32List samples,
    required int sampleRate,
    required int channels,
  }) {
    final dataBytes = samples.length * 4;
    checkDataSize(dataBytes);
    final out = Uint8List(headerBytes + dataBytes)
      ..setAll(
        0,
        float32Header(
          dataBytes: dataBytes,
          sampleRate: sampleRate,
          channels: channels,
        ),
      );
    final bd = ByteData.view(out.buffer);
    for (var i = 0; i < samples.length; i++) {
      bd.setFloat32(headerBytes + i * 4, samples[i], Endian.little);
    }
    return out;
  }

  /// The [headerBytes] bytes [encodeFloat32] writes before [dataBytes] of
  /// samples.
  static Uint8List float32Header({
    required int dataBytes,
    required int sampleRate,
    required int channels,
  }) {
    final out = Uint8List(headerBytes);
    final bd = ByteData.view(out.buffer);

    _writeTag(out, 0, 'RIFF');
    bd.setUint32(4, 36 + dataBytes, Endian.little);
    _writeTag(out, 8, 'WAVE');

    _writeTag(out, 12, 'fmt ');
    bd
      ..setUint32(16, 16, Endian.little) // PCM fmt chunk size
      ..setUint16(20, 3, Endian.little) // 3 = IEEE float
      ..setUint16(22, channels, Endian.little)
      ..setUint32(24, sampleRate, Endian.little)
      ..setUint32(28, sampleRate * channels * 4, Endian.little) // byte rate
      ..setUint16(32, channels * 4, Endian.little) // block align
      ..setUint16(34, 32, Endian.little); // bits per sample

    _writeTag(out, 36, 'data');
    bd.setUint32(40, dataBytes, Endian.little);
    return out;
  }

  /// Writes the WAV [file] of [frames] frames, flushed to the device: its
  /// header, then the samples, which [fill] writes, so that they never have to
  /// be in memory at once. Returns what [fill] does.
  static Future<T> writeFloat32<T>(
    File file,
    Future<T> Function(RandomAccessFile to) fill, {
    required int frames,
    required int sampleRate,
    required int channels,
  }) async {
    final dataBytes = frames * channels * 4;
    checkDataSize(dataBytes);
    final to = await file.open(mode: FileMode.write);
    try {
      await to.writeFrom(
        float32Header(
          dataBytes: dataBytes,
          sampleRate: sampleRate,
          channels: channels,
        ),
      );
      final result = await fill(to);
      await to.flush();
      return result;
    } finally {
      await to.close();
    }
  }

  /// Decodes a 32-bit float WAV byte stream. Throws [FormatException] for a
  /// malformed or cut-short file or an unsupported (non 32-bit-float) format.
  static WavData decodeFloat32(Uint8List bytes) {
    final parser = _FormatParser();
    var offset = 0;
    while (offset + 8 <= bytes.length) {
      final end = offset + _FormatParser.chunkBytes;
      offset = parser.chunk(
        offset,
        Uint8List.sublistView(bytes, offset, min(end, bytes.length)),
      );
    }
    final format = parser.format(fileBytes: bytes.length);
    final bd = ByteData.sublistView(bytes, format.offset);
    final samples = Float32List(format.frames * format.channels);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = bd.getFloat32(i * 4, Endian.little);
    }
    return WavData(
      samples: samples,
      sampleRate: format.sampleRate,
      channels: format.channels,
    );
  }

  /// What the 32-bit float WAV [file] holds and where, without reading its
  /// samples. Throws a [FormatException] as [decodeFloat32] does.
  static Future<WavFormat> readFloat32Format(File file) async {
    final from = await file.open();
    try {
      final bytes = await from.length();
      final parser = _FormatParser();
      var offset = 0;
      while (offset + 8 <= bytes) {
        await from.setPosition(offset);
        offset = parser.chunk(
          offset,
          await from.read(_FormatParser.chunkBytes),
        );
      }
      return parser.format(fileBytes: bytes);
    } finally {
      await from.close();
    }
  }

  static void _writeTag(Uint8List out, int offset, String tag) {
    for (var i = 0; i < 4; i++) {
      out[offset + i] = tag.codeUnitAt(i);
    }
  }

  static String _readTag(Uint8List bytes, int offset) {
    return String.fromCharCodes(bytes, offset, offset + 4);
  }
}

/// Finds the format and the samples of a WAV file, chunk by chunk.
class _FormatParser {
  /// As much of a chunk as [chunk] looks at: its tag and size, and the format's
  /// fields.
  static const int chunkBytes = 24;

  int? _format;
  int? _channels;
  int? _sampleRate;
  int? _bits;
  int? _dataOffset;
  int? _dataBytes;

  /// Takes the chunk at [offset], of which [bytes] are the first bytes, and
  /// returns where the next one starts. At offset 0 that is the file's own.
  int chunk(int offset, Uint8List bytes) {
    final tag = WavCodec._readTag(bytes, 0);
    if (offset == 0) {
      if (bytes.length < 12 ||
          tag != 'RIFF' ||
          WavCodec._readTag(bytes, 8) != 'WAVE') {
        throw const FormatException('not a WAVE file');
      }
      return 12;
    }
    final bd = ByteData.sublistView(bytes);
    final size = bd.getUint32(4, Endian.little);
    final body = offset + 8;
    if (tag == 'fmt ' && bytes.length >= chunkBytes) {
      _format = bd.getUint16(8, Endian.little);
      _channels = bd.getUint16(10, Endian.little);
      _sampleRate = bd.getUint32(12, Endian.little);
      _bits = bd.getUint16(22, Endian.little);
    } else if (tag == 'data') {
      _dataOffset = body;
      _dataBytes = size;
    }
    return body + size + (size.isOdd ? 1 : 0); // chunks are word-aligned
  }

  /// What the chunks of a file of [fileBytes] said.
  WavFormat format({required int fileBytes}) {
    final channels = _channels;
    final sampleRate = _sampleRate;
    final offset = _dataOffset;
    final bytes = _dataBytes;
    if (fileBytes < 12) throw const FormatException('not a WAVE file');
    if (_format != 3 ||
        _bits != 32 ||
        channels == null ||
        channels == 0 ||
        sampleRate == null ||
        offset == null ||
        bytes == null) {
      throw const FormatException('unsupported WAV (expected 32-bit float)');
    }
    if (offset + bytes ~/ 4 * 4 > fileBytes) {
      throw const FormatException('WAV shorter than its data chunk');
    }
    return (
      sampleRate: sampleRate,
      channels: channels,
      frames: bytes ~/ 4 ~/ channels,
      offset: offset,
    );
  }
}
