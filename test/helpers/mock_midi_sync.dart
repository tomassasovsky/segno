import 'package:bloc_test/bloc_test.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/control/cubit/midi_sync_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

class _MockMidiSyncCubit extends MockCubit<MidiSyncState>
    implements MidiSyncCubit;

/// A Clock & sync cubit that stays at [settings].
MidiSyncCubit mockMidiSync([
  MidiSyncSettings settings = const MidiSyncSettings(),
]) {
  final cubit = _MockMidiSyncCubit();
  whenListen(
    cubit,
    const Stream<MidiSyncState>.empty(),
    initialState: MidiSyncState(
      connection: const MidiConnection(),
      outputDevices: const [],
      settings: settings,
      loaded: true,
    ),
  );
  return cubit;
}
