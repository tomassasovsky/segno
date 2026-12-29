import 'package:meta/meta.dart';

/// One note of a recorded loop (SEG-306): where it was played and where it is
/// heard now, both `0..1` of the loop. The two differ only while a version
/// corrected by Quantize sounds.
@immutable
class LoopNote {
  /// Creates a [LoopNote].
  const new({required this.played, required this.heard});

  /// Where it was played.
  final double played;

  /// Where it is heard.
  final double heard;

  @override
  bool operator ==(Object other) =>
      other is LoopNote && played == other.played && heard == other.heard;

  @override
  int get hashCode => Object.hash(played, heard);

  @override
  String toString() => 'LoopNote(played: $played, heard: $heard)';
}
