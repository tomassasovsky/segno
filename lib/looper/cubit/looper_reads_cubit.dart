import 'package:bloc/bloc.dart';
import 'package:looper_repository/looper_repository.dart';

/// Synchronous [LooperRepository] reads the stage takes at the moment of a
/// gesture or a projection.
///
/// The polled [LooperState] lags these by a poll. A chain toggle, a mix
/// reset, and the FX pedals all have to read the repository's own copy,
/// which is what the bloc writes against.
class LooperReadsCubit({required LooperRepository repository})
    extends Cubit<int> {
  /// Creates a [LooperReadsCubit] over [repository].
  this : super(0);

  final LooperRepository _repository = repository;

  /// The chain power the repository will flip, not the polled snapshot.
  // ignore: prefer_void_public_cubit_methods
  bool trackChainEnabled(int channel) => _repository.trackChainEnabled(channel);

  /// The engine life the repository is in, including a change the polled
  /// state has not published yet.
  // ignore: prefer_void_public_cubit_methods
  int get mixGeneration => _repository.mixGeneration;

  /// The chain entries at [address], or null when that chain does not exist.
  // ignore: prefer_void_public_cubit_methods
  List<TrackEffect>? chainEntriesAt(FxAddress address) =>
      _repository.chainEntriesAt(address);
}
