import 'package:audio_values/audio_values.dart';
import 'package:backing_repository/src/models/backing_transport.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

// The mappers more than one audio repository shares.
export 'package:audio_values_engine/audio_values_engine.dart';

// Maps the backing repository's values to the engine's and back. Not
// exported.

/// The engine's backing end for this value.
extension BackingEndEngine on BackingEnd {
  /// The engine value.
  engine.BackingEnd get toEngine => engine.BackingEnd.values.byName(name);
}

/// The backing backing end for an engine value.
extension BackingEndFromEngine on engine.BackingEnd {
  /// The backing value.
  BackingEnd get toRepo => BackingEnd.values.byName(name);
}

/// The backing backing transport for an engine value.
extension BackingTransportFromEngine on engine.BackingTransport {
  /// The backing value.
  BackingTransport get toRepo => BackingTransport.values.byName(name);
}

/// The backing backing end event for an engine value.
extension BackingEndEventFromEngine on engine.BackingEndEvent {
  /// The backing value.
  BackingEndEvent get toRepo => BackingEndEvent.values.byName(name);
}
