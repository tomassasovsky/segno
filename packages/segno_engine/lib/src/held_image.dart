import 'dart:io';
import 'dart:typed_data';

import 'package:segno_engine/src/audio_engine.dart';
import 'package:segno_engine/src/storage_io.dart';

/// One block of a held image ([SessionIo.readHeldImage]).
sealed class HeldRead {
  const new();
}

/// [frames] frames were read; 0 past the end, or when the lane has none.
final class HeldFrames extends HeldRead {
  /// Creates a [HeldFrames].
  const new(this.frames, {required this.stamp});

  /// How many frames were written into the buffer.
  final int frames;

  /// Names the content that was read. When it changes between two blocks, a
  /// take's own ending was added and the image is read again from its start.
  final int stamp;
}

/// An overdub is moving the image: ask again in a moment.
final class HeldBusy extends HeldRead {
  /// Creates a [HeldBusy].
  const new();
}

/// The image is gone: a step given up when memory ran short, or a loop whose
/// overdub a Clear cut off.
final class HeldGone extends HeldRead {
  /// Creates a [HeldGone].
  const new();
}

/// Thrown by [HeldImage] when what it reads is gone ([HeldGone]).
class HeldImageGone implements Exception {
  /// Creates a [HeldImageGone].
  const new();

  @override
  String toString() => 'HeldImageGone: the recorded image is gone';
}

/// The clean or the heard image of one lane of a hold
/// ([SessionIo.holdImage]), read a block at a time, so an image of any length
/// takes [blockSamples] samples of memory and holds up no frame.
class HeldImage {
  /// Creates a [HeldImage]. Throws a [HeldImageGone] when it is gone already.
  new(
    this._engine,
    this.hold, {
    required this.lane,
    this.heard = false,
    this.recorded = false,
  }) : frames = switch (_engine.readHeldImage(
         hold,
         lane,
         heard: heard,
         recorded: recorded,
       )) {
         HeldFrames(:final frames) => frames,
         HeldBusy() || HeldGone() => throw const HeldImageGone(),
       };

  final SessionIo _engine;

  /// The hold's id.
  final int hold;

  /// The lane read.
  final int lane;

  /// Whether the heard image is read (interleaved stereo), not the clean one
  /// (mono).
  final bool heard;

  /// Whether it is read as it was recorded, at the rate of its own that
  /// [SessionIo.heldRecording] gives, not at the device's.
  final bool recorded;

  /// Its length, 0 when the lane has no such image.
  final int frames;

  /// Samples per frame.
  int get channels => heard ? 2 : 1;

  /// Bytes in its samples.
  int get bytes => frames * channels * Float32List.bytesPerElement;

  /// The samples read at once: a digest window, a few milliseconds of work.
  static const int blockSamples = 1 << 16;

  static const Duration _busyInterval = Duration(milliseconds: 16);

  /// Reads the image to its end and returns the SHA-256 of its samples. With
  /// [to], the samples are written there from its current position on.
  ///
  /// Throws a [HeldImageGone] when the image goes while it is read, and what
  /// [to] throws.
  Future<String> read(StorageIo io, {RandomAccessFile? to}) async {
    final start = await to?.position() ?? 0;
    var digest = io.beginDigest();
    try {
      await _blocks(
        (bytes) async {
          digest.add(bytes);
          await to?.writeFrom(bytes);
        },
        again: () async {
          digest.dispose();
          digest = io.beginDigest();
          await to?.setPosition(start);
        },
      );
      return digest.finish();
    } finally {
      digest.dispose();
    }
  }

  /// Writes the samples to [to], as [read] does.
  Future<void> writeTo(RandomAccessFile to) async {
    final start = await to.position();
    await _blocks(to.writeFrom, again: () => to.setPosition(start));
  }

  /// Hands the image to [each] block by block, and calls [again] before it
  /// starts over because the content changed.
  Future<void> _blocks(
    Future<void> Function(Uint8List bytes) each, {
    required Future<void> Function() again,
  }) async {
    final block = Float32List(blockSamples);
    final blockFrames = blockSamples ~/ channels;
    int? stamp;
    var at = 0;
    while (at < frames) {
      final left = frames - at;
      final count = left < blockFrames ? left : blockFrames;
      switch (_engine.readHeldImage(
        hold,
        lane,
        heard: heard,
        recorded: recorded,
        offset: at,
        into: Float32List.sublistView(block, 0, count * channels),
      )) {
        case HeldGone() || HeldFrames(frames: 0):
          throw const HeldImageGone();
        case HeldBusy():
          await Future<void>.delayed(_busyInterval);
        case HeldFrames(stamp: final now) when stamp != null && now != stamp:
          stamp = null;
          at = 0;
          await again();
        case HeldFrames(frames: final read, stamp: final now):
          stamp = now;
          at += read;
          await each(Uint8List.sublistView(block, 0, read * channels));
          await Future<void>.delayed(Duration.zero);
      }
    }
  }
}
