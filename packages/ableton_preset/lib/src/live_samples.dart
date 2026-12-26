import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ableton_preset/src/sample_analysis.dart';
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
    this.markers = const [],
    this.onsets = const [],
  }) : assert((int16 == null) != (float32 == null), 'one of the two');

  /// 1 or 2.
  final int channels;

  /// Frames a second, as the file states it.
  final double sampleRate;

  /// The frames of a 16-bit file.
  final Int16List? int16;

  /// The frames of any other file, in -1..1.
  final Float32List? float32;

  /// The sample's transient markers, frames in ascending order within
  /// 0..[frames], from the analysis file Live keeps beside it; empty when
  /// there is none.
  final List<int> markers;

  /// Where the sample's notes and hits start, frames in ascending order
  /// within 0..[frames], from the same file: a sample stretched to the
  /// tempo is cut there. Empty when there is none.
  final List<int> onsets;

  /// How many frames the sample holds.
  int get frames => (int16?.length ?? float32!.length) ~/ channels;
}

/// The samples Live's presets play, as files: a preset names each by its
/// place in Live's Core Library (`Samples/One Shots/Drums/Kick 1.aif`). A
/// console holds the ones copied from a drive under one folder ([folder]),
/// at those same places, each with the analysis file Live keeps beside it
/// (the sample's name and `.asd`) when there is one; none come with Segno.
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

  /// The analysis file Live keeps beside [sample].
  static File analysisOf(File sample) => File('${sample.path}.asd');

  /// Copies [file] into [folder] as the sample a preset names
  /// [relativePath] ([partsOf]), with its analysis file ([analysisOf]) when
  /// it has one, unless copies of their size, no older than them, are
  /// already there. Returns whether the folder holds the sample afterwards.
  Future<bool> keep(File file, String relativePath) async {
    final parts = partsOf(relativePath);
    if (parts == null) return false;
    try {
      final target = _fileOf(parts);
      if (!await _copy(file, target)) return false;
      final analysis = analysisOf(file);
      if (analysis.existsSync()) await _copy(analysis, analysisOf(target));
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// Copies [file] to [target] unless a copy of its size, no older than it,
  /// is there. Returns whether [target] holds it afterwards.
  static Future<bool> _copy(File file, File target) async {
    final length = await file.length();
    // Kept already when the copy has its size and is not older.
    if (target.existsSync() &&
        target.lengthSync() == length &&
        !target.lastModifiedSync().isBefore(file.lastModifiedSync())) {
      return true;
    }
    if (length > maxFileBytes) return false;
    await target.parent.create(recursive: true);
    // Written beside it and renamed, so a cut-short copy never stands in
    // for the file.
    final partial = File('${target.path}.part');
    try {
      await file.copy(partial.path);
      await partial.rename(target.path);
    } on FileSystemException {
      if (partial.existsSync()) await partial.delete();
      rethrow;
    }
    return true;
  }

  /// The sample a preset names [relativePath], with the markers of its
  /// analysis file ([markersOf]) and its onsets, or null when [folder] does
  /// not hold it or it is not a file [decode] reads.
  Future<LiveSample?> read(String relativePath) async {
    final parts = partsOf(relativePath);
    if (parts == null) return null;
    final file = _fileOf(parts);
    try {
      if (await file.length() > maxFileBytes) return null;
      final sample = decode(await file.readAsBytes());
      if (sample == null) return null;
      final analysis = await _analysisBeside(file);
      if (analysis == null) return sample;
      return LiveSample(
        channels: sample.channels,
        sampleRate: sample.sampleRate,
        int16: sample.int16,
        float32: sample.float32,
        markers: markersOf(analysis, sample.frames),
        onsets: readOnsets(analysis, sample.frames),
      );
    } on FileSystemException {
      return null;
    }
  }

  static Future<Uint8List?> _analysisBeside(File file) async {
    final analysis = analysisOf(file);
    try {
      if (await analysis.length() > maxFileBytes) return null;
      return await analysis.readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

  /// The transient markers in an analysis file's [bytes] for a sample of
  /// [frames] frames, or none when they are not ones this reads. The file
  /// opens with a version byte and a byte order (`I` little-endian, `M`
  /// big-endian), then a 32-bit count and that many 32-bit frames: in
  /// ascending order, within 0..[frames], the last the sample's end.
  static List<int> markersOf(Uint8List bytes, int frames) {
    if (bytes.length < 6) return const [];
    final endian = switch (bytes[1]) {
      0x49 => Endian.little,
      0x4d => Endian.big,
      _ => null,
    };
    if (endian == null) return const [];
    final data = ByteData.sublistView(bytes);
    final count = data.getUint32(2, endian);
    if (count < 2 || count > (bytes.length - 6) ~/ 4) return const [];
    final markers = List<int>.filled(count, 0);
    var last = 0;
    for (var i = 0; i < count; i++) {
      final m = data.getInt32(6 + 4 * i, endian);
      if (m < last || m > frames) return const [];
      markers[i] = last = m;
    }
    return markers[count - 1] == frames ? markers : const [];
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
