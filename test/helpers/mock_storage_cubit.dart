import 'package:bloc_test/bloc_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';

class _MockStorageCubit extends MockCubit<StorageState> implements StorageCubit;

/// The app-wide storage cubit as a view reads it: at [state], then at each of
/// [states]. Its refresh and its ejects do nothing.
StorageCubit mockStorageCubit({
  StorageState state = const StorageState(),
  Stream<StorageState> states = const Stream.empty(),
}) {
  final cubit = _MockStorageCubit();
  whenListen(cubit, states, initialState: state);
  when(cubit.refresh).thenAnswer((_) async {});
  when(() => cubit.eject(any())).thenAnswer((_) async {});
  when(cubit.cancelEject).thenAnswer((_) async {});
  return cubit;
}
