import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:operation_guards/operation_guards.dart';

/// The drives a recording, a backup or another transfer is using, or that are
/// being ejected, as volume generations. A page that says a drive can come
/// out reads it while it is open, and does not say so for one of these.
class DrivesInUseCubit({
  required final GuardRegistry _guards,

  /// How often the guard table is read; it reports no changes.
  final Duration _interval = const Duration(seconds: 1),
}) extends Cubit<Set<int>> {
  /// Creates a [DrivesInUseCubit] and starts reading [_guards].
  this : super(_read(_guards)) {
    _timer = Timer.periodic(_interval, (_) => _refresh());
  }

  late final Timer _timer;

  static Set<int> _read(GuardRegistry guards) => {
    for (final operation in guards.active) ?operation.scope.generation,
  };

  void _refresh() {
    final next = _read(_guards);
    if (next.length == state.length && next.containsAll(state)) return;
    emit(next);
  }

  @override
  Future<void> close() {
    _timer.cancel();
    return super.close();
  }
}
