import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:pedal_repository/pedal_repository.dart';

/// One turn or press of the console encoder.
///
/// [serial] counts gestures, so two equal turns in a row are two states.
class EncoderGesture extends Equatable {
  /// Creates an [EncoderGesture]. A null [delta] is a press.
  const new({required this.serial, this.delta});

  /// This gesture's place in the run since the cubit started.
  final int serial;

  /// Detents turned, positive clockwise, or null for a press.
  final int? delta;

  @override
  List<Object?> get props => [serial, delta];
}

/// The console encoder's turns and presses, for focus navigation.
///
/// Null until the first gesture. Kept apart from `PedalCubit`, so a page
/// that draws the pedal's link and readings does not rebuild per detent.
class EncoderCubit extends Cubit<EncoderGesture?> {
  /// Follows [pedal]'s encoder events.
  new({required PedalRepository pedal}) : super(null) {
    _events = pedal.events.listen(_onEvent);
  }

  late final StreamSubscription<PedalEvent> _events;

  void _onEvent(PedalEvent event) {
    switch (event) {
      case EncoderDelta(:final delta) when delta != 0:
        _emit(delta);
      case EncoderPressed():
        _emit(null);
      case EncoderDelta() ||
          ButtonPressed() ||
          ButtonReleased() ||
          EncoderReleased() ||
          CtrlChanged():
        break;
    }
  }

  void _emit(int? delta) =>
      emit(EncoderGesture(serial: (state?.serial ?? 0) + 1, delta: delta));

  @override
  Future<void> close() async {
    await _events.cancel();
    return await super.close();
  }
}
