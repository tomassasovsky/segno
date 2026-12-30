import 'package:bloc_test/bloc_test.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/backing/model/backing_state.dart';

class _MockBackingCubit extends MockCubit<BackingCubitState>
    implements BackingCubit;

class _MockBackingMixCubit extends MockCubit<BackingMixState>
    implements BackingMixCubit;

/// A [BackingCubit] holding [state] and never changing, for the band's
/// backing pill and the backing panel.
BackingCubit stageBacking([
  BackingCubitState state = const BackingCubitState(backing: BackingState()),
]) {
  final cubit = _MockBackingCubit();
  whenListen(
    cubit,
    const Stream<BackingCubitState>.empty(),
    initialState: state,
  );
  return cubit;
}

/// A [BackingMixCubit] holding [state] and never changing.
BackingMixCubit stageBackingMix([
  BackingMixState state = const BackingMixState(
    mixReady: true,
    clickPanReady: true,
  ),
]) {
  final cubit = _MockBackingMixCubit();
  whenListen(cubit, const Stream<BackingMixState>.empty(), initialState: state);
  return cubit;
}
