/// Controller-source contract shared by the MIDI device repository and the
/// controller repository.
///
/// `MidiControllerSource` implements `ControllerSource`. Mapping policy stays
/// in `controller_repository`, which depends on this package rather than the
/// other way around.
library;

export 'src/controller_input.dart';
export 'src/controller_source.dart';
