import 'package:take_player_client/src/take_player.dart';
import 'package:take_player_client/src/voice_plan.dart';

/// The [TakePlayer] of Android and iOS, over flutter_soloud.
class SoLoudTakePlayer implements TakePlayer {
  /// Creates a [SoLoudTakePlayer].
  new();

  // The engine comes with a later part of SEG-295. Until then no file can be
  // played.
  @override
  Future<PlayerSource> load(String path) =>
      Future.error(TakePlayerException(path));

  @override
  void schedule(PlayerSource source, VoicePlan plan) {}

  @override
  void endAt(Duration at) {}

  @override
  Future<void> stopAll() async {}

  @override
  Future<void> close(PlayerSource source) async {}

  @override
  Stream<Duration> get position => const Stream.empty();
}
