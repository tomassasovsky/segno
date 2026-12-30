import 'dart:async';

import 'package:instrument_repository/instrument_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';

class _MockInstrumentRepository extends Mock implements InstrumentRepository;

class _MockMidiDeviceRepository extends Mock implements MidiDeviceRepository;

/// An [InstrumentRepository] holding [instruments], whose keyboard changes
/// with `choose`, for the stage's band and menu.
InstrumentRepository stageMenuInstruments([
  List<Instrument> instruments = const [],
]) {
  final repository = _MockInstrumentRepository();
  final states = StreamController<InstrumentsState>.broadcast();
  var state = InstrumentsState(
    workingCopy: InstrumentsWorkingCopy(instruments: instruments),
  );
  when(() => repository.state).thenAnswer((_) => state);
  when(() => repository.workingCopy).thenReturn(state.workingCopy);
  when(() => repository.states).thenAnswer((_) => states.stream);
  when(() => repository.choose(any())).thenAnswer((call) {
    final id = call.positionalArguments.single as String;
    states.add(state = state.copyWith(chosenId: () => id));
    return true;
  });
  return repository;
}

/// A [MidiDeviceRepository] with [connection] and never changing.
MidiDeviceRepository stageMenuMidi([
  MidiConnection connection = const MidiConnection(),
]) {
  final repository = _MockMidiDeviceRepository();
  when(() => repository.connection).thenReturn(connection);
  when(() => repository.connections)
      .thenAnswer((_) => Stream.value(connection));
  return repository;
}
