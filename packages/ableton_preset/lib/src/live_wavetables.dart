// cspell:words Wavetable Wavetables

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// The samples in one frame of a Live wavetable.
const int liveWavetableFrame = 1024;

/// The most frames a Live wavetable holds.
const int liveWavetableFramesMax = 256;

/// Live's own wavetables, as files: Live keeps each as
/// `Vector_Sprite_` and its category, a space and its name, `.wav`
/// (`Vector_Sprite_Basics Basic Shapes.wav`), and its presets name one by
/// its name alone. A console holds
/// the ones copied from a drive in one folder ([folder]); none come with
/// Segno.
final class LiveWavetables {
  /// The wavetables in [folder].
  const new(this.folder);

  /// Where the wavetables are kept.
  final Directory folder;

  /// The name a preset gives the wavetable in file [fileName], or null when
  /// the file is not one of Live's wavetables.
  static String? nameOf(String fileName) {
    final match = _file.firstMatch(fileName);
    return match?.group(1);
  }

  static final RegExp _file = RegExp(r'^Vector_Sprite_[^ ]+ (.+)\.wav$');

  /// Copies [file], one of Live's wavetables ([nameOf]), into [folder]
  /// unless a copy of its name and size, no older than it, is already
  /// there. Returns whether
  /// the folder holds it afterwards.
  Future<bool> keep(File file) async {
    final name = p.basename(file.path);
    if (nameOf(name) == null) return false;
    try {
      final target = File(p.join(folder.path, name));
      final length = await file.length();
      // Kept already when the copy has its size and is not older.
      if (target.existsSync() &&
          target.lengthSync() == length &&
          !target.lastModifiedSync().isBefore(file.lastModifiedSync())) {
        return true;
      }
      if (length > _maxFileBytes) return false;
      await folder.create(recursive: true);
      // Written beside it and renamed, so a cut-short copy never stands in
      // for the wavetable.
      final partial = File('${target.path}.part');
      await file.copy(partial.path);
      await partial.rename(target.path);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// The wavetable a preset names [name]: its frames, one after the other,
  /// as samples in -1..1, or null when [folder] does not hold it or it is
  /// not a wavetable this reads (16-bit or 32-bit float PCM, whole frames,
  /// at most [liveWavetableFramesMax]; channels are averaged).
  Future<Float32List?> read(String name) async {
    final List<FileSystemEntity> files;
    try {
      files = await folder.list().toList();
    } on FileSystemException {
      return null;
    }
    for (final file in files.whereType<File>()) {
      if (nameOf(p.basename(file.path)) != name) continue;
      // Another category may hold a readable one of the same name.
      try {
        if (await file.length() > _maxFileBytes) continue;
        final frames = decode(await file.readAsBytes());
        if (frames != null) return frames;
      } on FileSystemException {
        continue;
      }
    }
    return null;
  }

  /// The frames of a wavetable file's [bytes], or null when they are not a
  /// wavetable this reads ([read]).
  static Float32List? decode(Uint8List bytes) {
    if (bytes.length < 12 ||
        _tag(bytes, 0) != 'RIFF' ||
        _tag(bytes, 8) != 'WAVE') {
      return null;
    }
    final data = ByteData.sublistView(bytes);
    int? format;
    int? channels;
    int? bits;
    ByteData? samples;
    var at = 12;
    while (at + 8 <= bytes.length) {
      final id = _tag(bytes, at);
      final size = data.getUint32(at + 4, Endian.little);
      final body = at + 8;
      if (body + size > bytes.length) break;
      if (id == 'fmt ' && size >= 16) {
        format = data.getUint16(body, Endian.little);
        channels = data.getUint16(body + 2, Endian.little);
        bits = data.getUint16(body + 14, Endian.little);
        if (format == 0xFFFE && size >= 40) {
          // WAVE_FORMAT_EXTENSIBLE: the sub-format's first two bytes.
          format = data.getUint16(body + 24, Endian.little);
        }
      } else if (id == 'data') {
        samples = ByteData.sublistView(bytes, body, body + size);
      }
      at = body + size + (size & 1);
    }
    if (format == null || channels == null || channels < 1 || samples == null) {
      return null;
    }
    final int width;
    if (format == 1 && bits == 16) {
      width = 2;
    } else if (format == 3 && bits == 32) {
      width = 4;
    } else {
      return null;
    }
    final count = samples.lengthInBytes ~/ (width * channels);
    if (count == 0 ||
        count % liveWavetableFrame != 0 ||
        count > liveWavetableFrame * liveWavetableFramesMax) {
      return null;
    }
    final out = Float32List(count);
    for (var i = 0; i < count; i++) {
      var sum = 0.0;
      for (var c = 0; c < channels; c++) {
        final offset = (i * channels + c) * width;
        sum += width == 2
            ? samples.getInt16(offset, Endian.little) / 32768.0
            : samples.getFloat32(offset, Endian.little);
      }
      out[i] = sum / channels;
    }
    return out;
  }

  static String _tag(Uint8List bytes, int at) =>
      String.fromCharCodes(bytes, at, at + 4);

  /// Larger than any wavetable: 256 frames of 32-bit stereo, and headers.
  static const int _maxFileBytes =
      liveWavetableFrame * liveWavetableFramesMax * 8 + 4096;
}
