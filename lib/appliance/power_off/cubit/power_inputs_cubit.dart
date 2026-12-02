import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:console_services_repository/console_services_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:pedal_repository/pedal_repository.dart';

/// The presses the power host answers, counted so each one is a new state.
class PowerInputsState extends Equatable {
  /// Creates a [PowerInputsState].
  const new({this.powerKeyPresses = 0, this.pedalPresses = 0});

  /// Short presses of the rear power button: each opens Power options.
  final int powerKeyPresses;

  /// Pedal button presses: each dismisses the power UI.
  final int pedalPresses;

  @override
  List<Object?> get props => [powerKeyPresses, pedalPresses];
}

/// The presses the power host answers.
///
/// Pedal presses, when a pedal repository is given, and presses of the rear
/// power button, when the console's services are given, are counted in the
/// state for the host.
class PowerInputsCubit({
  PedalRepository? pedal,
  ConsoleServicesRepository? console,
}) extends Cubit<PowerInputsState> {
  /// Creates a [PowerInputsCubit]. [pedal] and [console] are omitted where
  /// nothing answers a press.
  this : super(const PowerInputsState()) {
    _pedal = pedal?.events.listen((event) {
      if (event is! ButtonPressed) return;
      emit(
        PowerInputsState(
          powerKeyPresses: state.powerKeyPresses,
          pedalPresses: state.pedalPresses + 1,
        ),
      );
    });
    _powerKey = console?.powerKeyPresses.listen(
      (_) => emit(
        PowerInputsState(
          powerKeyPresses: state.powerKeyPresses + 1,
          pedalPresses: state.pedalPresses,
        ),
      ),
    );
  }

  StreamSubscription<PedalEvent>? _pedal;
  StreamSubscription<void>? _powerKey;

  @override
  Future<void> close() async {
    await _pedal?.cancel();
    await _powerKey?.cancel();
    return await super.close();
  }
}
