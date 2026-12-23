import 'package:meta/meta.dart';

/// One file of the exports root's `Saved audio` folder: selected tracks
/// saved as one WAV (#1202).
@immutable
class SavedAudio {
  /// Creates a [SavedAudio].
  const new({
    required this.path,
    required this.name,
    required this.frames,
    required this.sampleRate,
    required this.savedAt,
  });

  /// The WAV file.
  final String path;

  /// Its name, without `.wav`.
  final String name;

  /// Its length in frames.
  final int frames;

  /// The rate [frames] count at.
  final int sampleRate;

  /// When it was written.
  final DateTime savedAt;

  /// How long it plays.
  Duration get duration => Duration(
    microseconds: frames * Duration.microsecondsPerSecond ~/ sampleRate,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SavedAudio &&
          other.path == path &&
          other.name == name &&
          other.frames == frames &&
          other.sampleRate == sampleRate &&
          other.savedAt == savedAt;

  @override
  int get hashCode => Object.hash(path, name, frames, sampleRate, savedAt);

  @override
  String toString() => 'SavedAudio($path, $frames frames at $sampleRate)';
}
