import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:looper_repository/looper_repository.dart';

/// The configured live monitors for the performance Mixer.
///
/// Follows [LooperRepository.monitorChanges] only while the Mixer is on
/// screen, and re-reads [LooperRepository.allMonitors] on each announce.
class FootMixerMonitorsCubit({required LooperRepository repository})
    extends Cubit<Map<int, InputMonitor>> {
  /// Creates a [FootMixerMonitorsCubit] from the monitors [repository] holds
  /// now, then follows later changes.
  this : super(repository.allMonitors()) {
    _subscription = repository.monitorChanges.listen((_) {
      emit(repository.allMonitors());
    });
  }

  late final StreamSubscription<int> _subscription;

  @override
  Future<void> close() {
    unawaited(_subscription.cancel());
    return super.close();
  }
}
