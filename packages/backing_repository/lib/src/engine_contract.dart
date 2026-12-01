import 'package:audio_values/audio_values.dart';
import 'package:backing_repository/src/models/backing_transport.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

// Maps the backing repository's values to the engine's and back. Not
// exported.

/// The backing engine result for an engine value.
extension EngineResultFromEngine on engine.EngineResult {
  /// The backing value.
  EngineResult get toRepo => switch (this) {
    engine.EngineResult.ok => EngineResult.ok,
    engine.EngineResult.invalid => EngineResult.invalid,
    engine.EngineResult.alreadyRunning => EngineResult.alreadyRunning,
    engine.EngineResult.notRunning => EngineResult.notRunning,
    engine.EngineResult.device => EngineResult.device,
    engine.EngineResult.unsupported => EngineResult.unsupported,
    engine.EngineResult.capacity => EngineResult.capacity,
    engine.EngineResult.modeMismatch => EngineResult.modeMismatch,
    engine.EngineResult.notReady => EngineResult.notReady,
    engine.EngineResult.reversed => EngineResult.reversed,
    engine.EngineResult.transformed => EngineResult.transformed,
    engine.EngineResult.tooLong => EngineResult.tooLong,
    engine.EngineResult.noCommonCycle => EngineResult.noCommonCycle,
    engine.EngineResult.tracksChanged => EngineResult.tracksChanged,
    engine.EngineResult.noInstrument => EngineResult.noInstrument,
    engine.EngineResult.unknownPatch => EngineResult.unknownPatch,
    engine.EngineResult.wouldClear => EngineResult.wouldClear,
  };
}

/// The engine's backing end for this value.
extension BackingEndEngine on BackingEnd {
  /// The engine value.
  engine.BackingEnd get toEngine => switch (this) {
    BackingEnd.stop => engine.BackingEnd.stop,
    BackingEnd.repeat => engine.BackingEnd.repeat,
    BackingEnd.next => engine.BackingEnd.next,
  };
}

/// The backing backing end for an engine value.
extension BackingEndFromEngine on engine.BackingEnd {
  /// The backing value.
  BackingEnd get toRepo => switch (this) {
    engine.BackingEnd.stop => BackingEnd.stop,
    engine.BackingEnd.repeat => BackingEnd.repeat,
    engine.BackingEnd.next => BackingEnd.next,
  };
}

/// The backing backing transport for an engine value.
extension BackingTransportFromEngine on engine.BackingTransport {
  /// The backing value.
  BackingTransport get toRepo => switch (this) {
    engine.BackingTransport.stopped => BackingTransport.stopped,
    engine.BackingTransport.playing => BackingTransport.playing,
    engine.BackingTransport.paused => BackingTransport.paused,
  };
}

/// The backing backing end event for an engine value.
extension BackingEndEventFromEngine on engine.BackingEndEvent {
  /// The backing value.
  BackingEndEvent get toRepo => switch (this) {
    engine.BackingEndEvent.none => BackingEndEvent.none,
    engine.BackingEndEvent.stopped => BackingEndEvent.stopped,
    engine.BackingEndEvent.repeated => BackingEndEvent.repeated,
    engine.BackingEndEvent.advanced => BackingEndEvent.advanced,
    engine.BackingEndEvent.nextMissing => BackingEndEvent.nextMissing,
  };
}
