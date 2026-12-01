import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';

/// The pedal and MIDI side of idle dimming.
///
/// Activity is every console-board event and every MIDI message. The dim
/// flag goes to the console's ring and pills ([setDimmed]). The panels'
/// brightness is a different cubit; this one does not call it.
class IdleDimHardwareCubit({
  required final PedalRepository _pedal,
  required MidiDeviceRepository midi,
}) extends Cubit<int> {
  /// Creates an [IdleDimHardwareCubit] that follows [_pedal] and [midi].
  this : super(0) {
    _subscriptions
      ..add(_pedal.events.listen((_) => _ping()))
      ..add(midi.messages.listen((_) => _ping()));
  }

  final _activities = StreamController<void>.broadcast();
  final _subscriptions = <StreamSubscription<Object?>>[];

  /// Every pedal event and MIDI message. A stream, not state: an expression
  /// pedal reports many times a second, and nothing rebuilds from it.
  // ignore: prefer_void_public_cubit_methods
  Stream<void> get activities => _activities.stream;

  /// Dims the console's ring and pills with the screens, or brings them back.
  void setDimmed({required bool dimmed}) => _pedal.setDimmed(dimmed: dimmed);

  void _ping() {
    if (!_activities.isClosed) _activities.add(null);
  }

  @override
  Future<void> close() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    await _activities.close();
    return await super.close();
  }
}
