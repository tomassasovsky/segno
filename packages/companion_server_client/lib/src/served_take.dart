import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:equatable/equatable.dart';

/// The files of a take that a device may download.
class ServedTake extends Equatable {
  /// Creates a [ServedTake].
  const new({required this.files, required this.sampleRate});

  /// The files. A request can reach these and nothing else.
  final List<ServedFile> files;

  /// The sample rate of its audio, in Hz.
  final int sampleRate;

  /// What the route that lists them answers.
  TakeFilesReply toReply() => TakeFilesReply(
    files: [
      for (final file in files)
        TakeFileInfo(
          name: file.name,
          bytes: file.bytes,
          etag: file.etag,
          frames: file.frames,
        ),
    ],
    sampleRate: sampleRate,
  );

  @override
  List<Object?> get props => [files, sampleRate];
}

/// One file that a device may download.
class ServedFile extends Equatable {
  /// Creates a [ServedFile].
  const new({
    required this.name,
    required this.path,
    required this.bytes,
    required this.etag,
    this.frames,
  });

  /// What a request calls it, with `/` between folders.
  final String name;

  /// Where it is on the console: [name] below the take's folder. This never
  /// leaves the console.
  final String path;

  /// Its size.
  final int bytes;

  /// Another one when the file changes, in the quotes HTTP wants.
  final String etag;

  /// The length of an audio file, in frames.
  final int? frames;

  @override
  List<Object?> get props => [name, path, bytes, etag, frames];
}

/// The frames of one piece of a remade sound, as they are in its file.
class RemadePiece extends Equatable {
  /// Creates a [RemadePiece].
  const new({required this.path, required this.start, required this.bytes});

  /// The file on the console. This never leaves the console.
  ///
  /// It may still grow and may get another name while it is sent.
  final String path;

  /// Where the piece begins in it, in bytes.
  final int start;

  /// How long the piece is, in bytes.
  final int bytes;

  @override
  List<Object?> get props => [path, start, bytes];
}

/// The picture of a take, or why there is none now.
sealed class PeaksReply extends Equatable {
  /// Creates a [PeaksReply].
  const new();
}

/// The picture.
final class PeaksReady extends PeaksReply {
  /// Creates a [PeaksReady].
  const new(this.bytes);

  /// [kPeakCount] peaks over the take, each 0 to 255.
  final Uint8List bytes;

  @override
  List<Object?> get props => [bytes];
}

/// No picture now, because of [reason].
final class PeaksRefused extends PeaksReply {
  /// Creates a [PeaksRefused].
  const new(this.reason);

  /// Why: [RouteReason.notFound], [RouteReason.takeRunning] or
  /// [RouteReason.playing].
  final RouteReason reason;

  @override
  List<Object?> get props => [reason];
}
