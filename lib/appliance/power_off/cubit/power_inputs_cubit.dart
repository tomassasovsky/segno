import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:storage_repository/storage_repository.dart';

/// What the power gate asks of repositories at the moment of a press, and
/// the presses the power host answers.
///
/// The transfer flag is read from the repository when it is asked, not
/// cached: a lease can be taken between two of the Storage page's reads.
/// Pedal presses, when a pedal repository is given, are reported for the
/// host to dismiss the power UI. Presses of the rear power button, when the
/// composition root opened it, are reported for the host to open Power
/// options.
class PowerInputsCubit({
  final StorageRepository? _storage,
  PedalRepository? pedal,
  final Stream<void>? _powerKey,
}) extends Cubit<int> {
  /// Creates a [PowerInputsCubit]. [_storage] may be missing in a test that
  /// does not mount it; the transfer flag is then false. [pedal] is omitted
  /// where nothing dismisses on a press, and [_powerKey] where there is no
  /// rear power button.
  this : super(0) {
    if (pedal == null) return;
    _pedal = pedal.events.listen((event) {
      if (event is! ButtonPressed || _presses.isClosed) return;
      _presses.add(null);
    });
  }

  StreamSubscription<PedalEvent>? _pedal;
  final _presses = StreamController<void>.broadcast();

  /// Whether a storage write or a USB eject holds a lease right now.
  // ignore: prefer_void_public_cubit_methods
  bool get transferInFlight => _storage?.transferInFlight ?? false;

  /// A pedal button press. A stream, not state: the press dismisses, and
  /// nothing on screen rebuilds from it.
  // ignore: prefer_void_public_cubit_methods
  Stream<void> get pedalPresses => _presses.stream;

  /// A short press of the rear power button, as the power key source
  /// reports it. A stream, not state, for the same reason as
  /// [pedalPresses]; empty where there is no power button.
  // ignore: prefer_void_public_cubit_methods
  Stream<void> get powerKeyPresses => _powerKey ?? const Stream<void>.empty();

  @override
  Future<void> close() async {
    await _pedal?.cancel();
    await _presses.close();
    return await super.close();
  }
}
