import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:cpu_load_repository/cpu_load_repository.dart';

/// The console's CPU load for the stage top bar, in whole percent of the
/// whole machine (all cores = 100), or null before the first reading
/// (#1307).
///
/// Created by the readout itself, so the repository samples `/proc`
/// only while the bar is on screen. Emits only when the displayed figure
/// changes, the way `LiveCubit` does for the meters (#1304): a steady load
/// rebuilds nothing.
class CpuLoadCubit({required CpuLoadRepository repository})
    extends Cubit<int?> {
  /// Creates a [CpuLoadCubit] following [repository].
  ///
  /// A build that cannot measure the load ([CpuLoadRepository.isSupported]
  /// false) is not sampled.
  this : super(null) {
    if (!repository.isSupported) return;
    _subscription = repository.watch().listen((load) {
      if (load != state) emit(load);
    });
  }

  /// Whether this build can measure the load at all.
  final bool supported = repository.isSupported;

  StreamSubscription<int>? _subscription;

  @override
  Future<void> close() {
    unawaited(_subscription?.cancel());
    return super.close();
  }
}
