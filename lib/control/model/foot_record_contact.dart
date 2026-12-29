import 'package:looper_repository/looper_repository.dart';

/// Whether Record / Play starts or closes a take on the [cursor] track, so in
/// a foot mode it acts as the foot lands, like in every mode, and offers no
/// Hold: a take's ends are where the player steps. On a recorded track the
/// pedal's Hold has a job of its own (Transpose's bypass, Quantize's As
/// played), so the tap waits for the release.
bool recordsOnContact(LooperState looper, int cursor) {
  final track = looper.tracks
      .where((track) => track.channel == cursor)
      .firstOrNull;
  return track == null || !track.hasContent || track.isCapturing;
}
