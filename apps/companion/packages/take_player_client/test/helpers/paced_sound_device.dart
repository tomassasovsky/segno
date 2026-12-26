import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// A sound device for this process that takes sound as fast as a real one: an
/// ALSA device that writes to a pipe, which an isolate reads at that speed.
///
/// ALSA's own `null` device takes it a thousand times faster, and then nothing
/// is where it was planned.
class PacedSoundDevice {
  new _(this._pipe);

  static const int _bytesPerSecond = 48000 * 2 * 2;

  final File _pipe;

  /// Makes the device the one of this process, with its files in [folder].
  static Future<PacedSoundDevice> open(Directory folder) async {
    final pipe = File('${folder.path}/sound');
    await Process.run('mkfifo', [pipe.path]);
    final config = File('${folder.path}/asound.conf')
      ..writeAsStringSync('''
</usr/share/alsa/alsa.conf>
pcm.!default {
  type plug
  slave {
    format S16_LE
    rate 48000
    channels 2
    pcm { type file slave.pcm null file "${pipe.path}" format raw }
  }
}
''');
    _setEnvironment('ALSA_CONFIG_PATH', config.path);
    await Isolate.spawn(_read, pipe.path);
    return PacedSoundDevice._(pipe);
  }

  /// Ends the reader, once it has read what was written.
  void close() => _pipe.openSync(mode: FileMode.write)
    ..writeByteSync(0)
    ..closeSync();

  static void _read(String path) {
    // For both, so that it never sees an end.
    final pipe = File(path).openSync(mode: FileMode.write);
    final watch = Stopwatch()..start();
    var due = Duration.zero;
    while (true) {
      final bytes = pipe.readSync(1920).length;
      // Only what ends it is no whole frame.
      if (bytes.isOdd) return pipe.closeSync();
      // It does not hurry after a pause.
      if (due < watch.elapsed) due = watch.elapsed;
      due += Duration(
        microseconds: bytes * Duration.microsecondsPerSecond ~/ _bytesPerSecond,
      );
      sleep(due - watch.elapsed);
    }
  }
}

typedef _SetEnv = int Function(Pointer<Uint8>, Pointer<Uint8>, int);

// Dart cannot change the environment of its own process, where ALSA looks.
void _setEnvironment(String name, String value) {
  final process = DynamicLibrary.process();
  final allocate = process
      .lookupFunction<
        Pointer<Uint8> Function(Size),
        Pointer<Uint8> Function(int)
      >('malloc');
  Pointer<Uint8> textOf(String text) {
    final units = text.codeUnits;
    final pointer = allocate(units.length + 1);
    pointer.asTypedList(units.length + 1).setAll(0, [...units, 0]);
    return pointer;
  }

  process.lookupFunction<
    Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Int32),
    _SetEnv
  >('setenv')(textOf(name), textOf(value), 1);
}

/// The left and the right of each frame in the [bytes] of a mix.
List<(double, double)> framesOf(Uint8List bytes) {
  final samples = bytes.buffer.asFloat32List(0, bytes.length ~/ 4);
  return [
    for (var i = 0; i + 1 < samples.length; i += 2)
      (samples[i], samples[i + 1]),
  ];
}
