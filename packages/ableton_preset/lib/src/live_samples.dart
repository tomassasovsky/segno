import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ableton_preset/src/live_sample_markers.dart';
import 'package:path/path.dart' as p;

/// One sample a preset plays, decoded: its frames, channel after channel
/// within each frame. A 16-bit file keeps its integers in [int16]; any
/// other is read into [float32], in -1..1. Exactly one of the two is set.
final class LiveSample {
  /// A decoded sample.
  const new({
    required this.channels,
    required this.sampleRate,
    this.int16,
    this.float32,
    this.markers,
  }) : assert((int16 == null) != (float32 == null), 'one of the two');

  /// 1 or 2.
  final int channels;

  /// Frames a second, as the file states it.
  final double sampleRate;

  /// The frames of a 16-bit file.
  final Int16List? int16;

  /// The frames of any other file, in -1..1.
  final Float32List? float32;

  /// The frames where the sample's transients start, from the analysis
  /// file beside it ([LiveSampleMarkers]), or null when it has none.
  final Int32List? markers;

  /// How many frames the sample holds.
  int get frames => (int16?.length ?? float32!.length) ~/ channels;

  /// This sample with [markers].
  LiveSample withMarkers(Int32List? markers) => LiveSample(
    channels: channels,
    sampleRate: sampleRate,
    int16: int16,
    float32: float32,
    markers: markers,
  );
}

/// The samples Live's presets play, as files: a preset names each by its
/// place in Live's Core Library (`Samples/One Shots/Drums/Kick 1.aif`). A
/// console holds the ones copied from a drive under one folder ([folder]),
/// at those same places; none come with Segno.
final class LiveSamples {
  /// The samples under [folder].
  const new(this.folder);

  /// Where the samples are kept.
  final Directory folder;

  /// The most bytes a sample file may have.
  static const int maxFileBytes = 64 << 20;

  /// [relativePath] as the parts of a place under [folder], or null when it
  /// is not one a preset may name: a relative `/`-separated path under
  /// `Samples/` that never leaves it, naming a `.wav`, `.aif` or `.aiff`.
  static List<String>? partsOf(String relativePath) {
    final parts = relativePath.split('/');
    if (parts.length < 2 || parts.first != 'Samples') return null;
    for (final part in parts) {
      if (part.isEmpty ||
          part == '.' ||
          part == '..' ||
          part.contains(r'\') ||
          part.contains('\x00')) {
        return null;
      }
    }
    const kinds = {'.wav', '.aif', '.aiff'};
    if (!kinds.contains(p.extension(parts.last).toLowerCase())) return null;
    return parts;
  }

  File _fileOf(List<String> parts) => File(p.joinAll([folder.path, ...parts]));

  /// Copies [file] into [folder] as the sample a preset names
  /// [relativePath] ([partsOf]), unless a copy of its size, no older than
  /// it, is already there. Returns whether the folder holds it afterwards.
  /// The analysis file beside it ([LiveSampleMarkers]), when there is one,
  /// is copied beside the copy the same way.
  Future<bool> keep(File file, String relativePath) async {
    final parts = partsOf(relativePath);
    if (parts == null) return false;
    final target = _fileOf(parts);
    if (!await _copy(file, target, maxFileBytes)) return false;
    final analysis = File('${file.path}${LiveSampleMarkers.extension}');
    if (analysis.existsSync()) {
      await _copy(
        analysis,
        File('${target.path}${LiveSampleMarkers.extension}'),
        LiveSampleMarkers.maxFileBytes,
      );
    }
    return true;
  }

  /// Copies [file] to [target] unless a copy of its size, no older than it,
  /// is already there, and when it has at most [maxBytes]. Returns whether
  /// [target] holds it afterwards.
  static Future<bool> _copy(File file, File target, int maxBytes) async {
    try {
      final length = await file.length();
      // Kept already when the copy has its size and is not older.
      if (target.existsSync() &&
          target.lengthSync() == length &&
          !target.lastModifiedSync().isBefore(file.lastModifiedSync())) {
        return true;
      }
      if (length > maxBytes) return false;
      await target.parent.create(recursive: true);
      // Written beside it and renamed, so a cut-short copy never stands in
      // for the file.
      final partial = File('${target.path}.part');
      await file.copy(partial.path);
      await partial.rename(target.path);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// The sample a preset names [relativePath], or null when [folder] does
  /// not hold it or it is not a file [decode] reads. Its markers come from
  /// the analysis file beside it, when there is one [LiveSampleMarkers]
  /// reads.
  Future<LiveSample?> read(String relativePath) async {
    final parts = partsOf(relativePath);
    if (parts == null) return null;
    final file = _fileOf(parts);
    final LiveSample? sample;
    try {
      if (await file.length() > maxFileBytes) return null;
      sample = decode(await file.readAsBytes());
    } on FileSystemException {
      return null;
    }
    if (sample == null) return null;
    return sample.withMarkers(await _markers(file));
  }

  static Future<Int32List?> _markers(File sample) async {
    final file = File('${sample.path}${LiveSampleMarkers.extension}');
    try {
      if (await file.length() > LiveSampleMarkers.maxFileBytes) return null;
      return LiveSampleMarkers.decode(await file.readAsBytes());
    } on FileSystemException {
      return null;
    }
  }

  /// The sample in a file's [bytes], or null when they are not one this
  /// reads: WAV (PCM of 16 or 24 bits, or 32-bit float; plain or
  /// extensible) or AIFF and AIFF-C (16 or 24 bits, either byte order, or
  /// 32-bit float), of one or two channels and at least one frame.
  static LiveSample? decode(Uint8List bytes) {
    if (bytes.length < 12) return null;
    final head = _tag(bytes, 0);
    final form = _tag(bytes, 8);
    if (head == 'RIFF' && form == 'WAVE') return _wav(bytes);
    if (head == 'FORM' && (form == 'AIFF' || form == 'AIFC')) {
      return _aiff(bytes, compressed: form == 'AIFC');
    }
    return null;
  }

  static LiveSample? _wav(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    int? format;
    int? channels;
    int? bits;
    int? rate;
    ({int at, int size})? samples;
    var at = 12;
    while (at + 8 <= bytes.length) {
      final id = _tag(bytes, at);
      final size = data.getUint32(at + 4, Endian.little);
      final body = at + 8;
      if (body + size > bytes.length) break;
      if (id == 'fmt ' && size >= 16) {
        format = data.getUint16(body, Endian.little);
        channels = data.getUint16(body + 2, Endian.little);
        rate = data.getUint32(body + 4, Endian.little);
        bits = data.getUint16(body + 14, Endian.little);
        if (format == 0xFFFE && size >= 40) {
          // WAVE_FORMAT_EXTENSIBLE: the sub-format's first two bytes.
          format = data.getUint16(body + 24, Endian.little);
        }
      } else if (id == 'data') {
        samples = (at: body, size: size);
      }
      at = body + size + (size & 1);
    }
    if (format == null || rate == null || samples == null) return null;
    final encoding = switch ((format, bits)) {
      (1, 16) => _Encoding.int16,
      (1, 24) => _Encoding.int24,
      (3, 32) => _Encoding.float32,
      _ => null,
    };
    if (encoding == null) return null;
    return _pcm(
      data,
      samples.at,
      samples.size,
      channels!,
      rate.toDouble(),
      encoding,
      Endian.little,
    );
  }

  static LiveSample? _aiff(Uint8List bytes, {required bool compressed}) {
    final data = ByteData.sublistView(bytes);
    int? channels;
    int? frames;
    int? bits;
    double? rate;
    var compression = 'NONE';
    ({int at, int size})? samples;
    var at = 12;
    while (at + 8 <= bytes.length) {
      final id = _tag(bytes, at);
      final size = data.getUint32(at + 4);
      final body = at + 8;
      if (body + size > bytes.length) break;
      if (id == 'COMM' && size >= 18) {
        channels = data.getUint16(body);
        frames = data.getUint32(body + 2);
        bits = data.getUint16(body + 6);
        rate = _extended(data, body + 8);
        if (compressed && size >= 22) compression = _tag(bytes, body + 18);
      } else if (id == 'SSND' && size >= 8) {
        // The offset to the first frame, then the block size.
        final offset = data.getUint32(body);
        if (offset <= size - 8) {
          samples = (at: body + 8 + offset, size: size - 8 - offset);
        }
      }
      at = body + size + (size & 1);
    }
    if (channels == null || rate == null || samples == null) return null;
    final kind = switch ((compression, bits)) {
      ('NONE', 16) => (_Encoding.int16, Endian.big),
      ('NONE', 24) => (_Encoding.int24, Endian.big),
      ('sowt', 16) => (_Encoding.int16, Endian.little),
      ('sowt', 24) => (_Encoding.int24, Endian.little),
      ('fl32' || 'FL32', 32) => (_Encoding.float32, Endian.big),
      _ => (null, Endian.big),
    };
    final encoding = kind.$1;
    if (encoding == null) return null;
    final size = math.min(samples.size, frames! * channels * encoding.width);
    return _pcm(data, samples.at, size, channels, rate, encoding, kind.$2);
  }

  static LiveSample? _pcm(
    ByteData data,
    int at,
    int size,
    int channels,
    double rate,
    _Encoding encoding,
    Endian endian,
  ) {
    if (channels < 1 || channels > 2 || !(rate > 0) || !rate.isFinite) {
      return null;
    }
    final count = size ~/ (encoding.width * channels) * channels;
    if (count == 0) return null;
    switch (encoding) {
      case _Encoding.int16:
        final out = Int16List(count);
        for (var i = 0; i < count; i++) {
          out[i] = data.getInt16(at + 2 * i, endian);
        }
        return LiveSample(channels: channels, sampleRate: rate, int16: out);
      case _Encoding.int24:
        final out = Float32List(count);
        for (var i = 0; i < count; i++) {
          final b = at + 3 * i;
          final lo = endian == Endian.little ? b : b + 2;
          final hi = endian == Endian.little ? b + 2 : b;
          final v =
              data.getUint8(lo) |
              data.getUint8(b + 1) << 8 |
              data.getInt8(hi) << 16;
          out[i] = v / 8388608;
        }
        return LiveSample(channels: channels, sampleRate: rate, float32: out);
      case _Encoding.float32:
        final out = Float32List(count);
        for (var i = 0; i < count; i++) {
          out[i] = data.getFloat32(at + 4 * i, endian);
        }
        return LiveSample(channels: channels, sampleRate: rate, float32: out);
    }
  }

  /// The 80-bit IEEE extended number at [at], as AIFF states its rate.
  static double _extended(ByteData data, int at) {
    final exponent = data.getUint16(at) & 0x7fff;
    final sign = data.getUint16(at) & 0x8000 == 0 ? 1 : -1;
    final hi = data.getUint32(at + 2);
    final lo = data.getUint32(at + 6);
    if (exponent == 0 && hi == 0 && lo == 0) return 0;
    final mantissa = hi * 4294967296.0 + lo;
    return sign * mantissa * math.pow(2, exponent - 16383 - 63);
  }

  static String _tag(Uint8List bytes, int at) =>
      String.fromCharCodes(bytes, at, at + 4);
}

enum _Encoding {
  int16(2),
  int24(3),
  float32(4);

  new(this.width);

  /// Bytes a sample takes.
  final int width;
}
