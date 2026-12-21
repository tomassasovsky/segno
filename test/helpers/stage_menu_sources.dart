import 'package:instrument_repository/instrument_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';

class _MockInstrumentRepository extends Mock implements InstrumentRepository;

class _MockMidiDeviceRepository extends Mock implements MidiDeviceRepository;

/// An [InstrumentRepository] holding [instruments] and never changing, for
/// the stage menu's Instruments tile.
InstrumentRepository stageMenuInstruments([
  List<Instrument> instruments = const [],
]) {
  final repository = _MockInstrumentRepository();
  when(
    () => repository.workingCopy,
  ).thenReturn(InstrumentsWorkingCopy(instruments: instruments));
  when(() => repository.states).thenAnswer((_) => const Stream.empty());
  return repository;
}

/// A [MidiDeviceRepository] with [connection] and never changing.
MidiDeviceRepository stageMenuMidi([
  MidiConnection connection = const MidiConnection(),
]) {
  final repository = _MockMidiDeviceRepository();
  when(() => repository.connection).thenReturn(connection);
  when(
    () => repository.connections,
  ).thenAnswer((_) => Stream.value(connection));
  return repository;
}
