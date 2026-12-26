import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';

/// The control's own state, taking the two changes the page makes to it.
class FakeSoundControl extends Cubit<ControlState> implements ControlCubit {
  new() : super(const ControlState());

  bool _full = false;

  /// Has every change from now on refused for room.
  void fill() => _full = true;

  void _admit() {
    if (_full) throw const FxReachOverBudget();
  }

  /// Puts [next] in force, as another page would.
  void put(ControlState next) => emit(next);

  @override
  Future<void> setGlobalBindings(PedalBindingSet next) async {
    if (next == state.globalBindings) return;
    _admit();
    emit(state.copyWith(globalBindings: next));
  }

  @override
  Future<void> changePedalSetup(
    PedalSetup Function(PedalSetup current) change,
  ) async {
    _admit();
    emit(state.copyWith(pedalSetup: change(state.pedalSetup)));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
