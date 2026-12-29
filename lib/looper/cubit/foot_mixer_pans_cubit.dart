import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';

/// Each track's and each input's pan, as the Mixer foot mode shows them.
class FootMixerPans extends Equatable {
  /// Creates a [FootMixerPans].
  const new({this.tracks = const {}, this.inputs = const {}});

  /// Each track's pan, `-1` (left) .. `1` (right); a missing track is centre.
  final Map<int, double> tracks;

  /// Each mono input's pan; a missing input is centre.
  final Map<int, double> inputs;

  @override
  List<Object?> get props => [tracks, inputs];
}

/// Follows the pans [LooperRepository] holds for the Mixer foot mode's
/// columns: one read now, and another on each accepted mix edit.
class FootMixerPansCubit({required final LooperRepository _repository})
    extends Cubit<FootMixerPans> {
  /// Creates a [FootMixerPansCubit] from the pans the repository holds now,
  /// then follows later changes.
  this : super(const FootMixerPans()) {
    _read();
    _subscription = _repository.mixChanges.listen((_) => _read());
  }

  late final StreamSubscription<void> _subscription;

  void _read() => emit(
    FootMixerPans(
      tracks: _repository.trackPans,
      inputs: _repository.inputSetup.pan,
    ),
  );

  @override
  Future<void> close() {
    unawaited(_subscription.cancel());
    return super.close();
  }
}
