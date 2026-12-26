import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:segno/control/control.dart';

/// Publishes its state as the real cubit does: at once, before its listeners
/// hear of it.
class LiveControlCubit extends Cubit<ControlState> implements ControlCubit {
  /// Creates a cubit in the initial control state.
  new() : super(const ControlState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
