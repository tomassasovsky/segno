import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:storage_repository/storage_repository.dart';

/// The plugged-in drives that no recording, backup, other transfer or eject
/// is using, as volume generations. A page that says a drive can come out
/// reads it while it is open, and says so only for one of these.
class FreeDrivesCubit({
  required final StorageRepository _storage,
  required final GuardRegistry _guards,

  /// How often the drives and the guard table are read; the table reports no
  /// changes.
  final Duration _interval = const Duration(seconds: 1),
}) extends Cubit<Set<int>> {
  /// Creates a [FreeDrivesCubit] and starts reading [_storage] and [_guards].
  this : super(_read(_storage, _guards)) {
    _timer = Timer.periodic(_interval, (_) => _refresh());
  }

  late final Timer _timer;

  static Set<int> _read(StorageRepository storage, GuardRegistry guards) {
    final used = {for (final operation in guards.active) operation.scope};
    return {
      for (final volume in storage.current)
        if (!used.any((scope) => scope.generation == volume.generation))
          volume.generation,
    };
  }

  void _refresh() {
    final next = _read(_storage, _guards);
    if (next.length == state.length && next.containsAll(state)) return;
    emit(next);
  }

  @override
  Future<void> close() {
    _timer.cancel();
    return super.close();
  }
}
