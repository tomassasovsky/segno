import 'package:segno_engine/segno_engine.dart' as engine;
import 'package:session_repository/src/models/audition_state.dart';

// The mappers more than one audio repository shares.
export 'package:audio_values_engine/audio_values_engine.dart';

// Maps the session repository's values to the engine's and back. Not
// exported.

/// The session's audition state for an engine one.
extension AuditionStateFromEngine on engine.AuditionState {
  /// The session value.
  AuditionState get toRepo =>
      AuditionState(frames: frames, position: position, outputs: outputs);
}
