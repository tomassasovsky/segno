import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/model/foot_speed.dart';

/// Stateless Speed semantics over the callback-owned factor.
/// Control owns contacts; this component caches nothing.
class FootSpeedActions {
  /// Connects the shared repository without introducing a new lifetime.
  const new({required this.repository});

  /// Callback-owned factor and its receipts.
  final LooperRepository repository;

  /// Reads the same projection used by the screen, without retaining it.
  FootSpeedProjection project({LooperState? looper}) =>
      projectFootSpeed(looper ?? repository.state);

  /// Plays every recorded track at [factor]. Refuses a rig with no recorded
  /// track as [EngineResult.invalid] without posting (pen 15/04); a busy rig
  /// is the engine's [EngineResult.notReady]. A request for the factor in
  /// force is accepted and changes nothing. Shared by the Speed surface and
  /// the assigned Speed actions.
  Future<EngineResult> set(SpeedFactor factor) {
    if (!project().recorded) return Future.syncValue(EngineResult.invalid);
    return repository.setSpeed(factor);
  }
}
