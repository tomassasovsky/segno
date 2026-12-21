import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';

/// What the stage menu's Instruments tile says is set up to play (SEG-228,
/// `STAGE / Menu open`: `Warm pad on the USB keyboard`).
final class StageInstrumentNote extends Equatable {
  /// Creates a [StageInstrumentNote].
  const new({this.instrument, this.device});

  /// The first instrument a MIDI device plays, else the first instrument;
  /// null when there is none.
  final String? instrument;

  /// The name of the MIDI device that plays [instrument], when it has one.
  final String? device;

  @override
  List<Object?> get props => [instrument, device];
}

/// Follows the instruments and the MIDI devices for the stage menu's
/// Instruments tile. A build without instruments passes none and says
/// nothing.
class StageInstrumentCubit extends Cubit<StageInstrumentNote> {
  /// Creates a [StageInstrumentCubit] reading [instruments] and [midi].
  new({
    required InstrumentRepository? instruments,
    required MidiDeviceRepository midi,
  }) : _instruments = instruments,
       _connection = midi.connection,
       super(const StageInstrumentNote()) {
    if (instruments != null) {
      _subscriptions.add(instruments.states.listen((_) => _update()));
    }
    _subscriptions.add(
      midi.connections.listen((connection) {
        _connection = connection;
        _update();
      }),
    );
    _update();
  }

  final InstrumentRepository? _instruments;
  MidiConnection _connection;
  final _subscriptions = <StreamSubscription<Object?>>[];

  void _update() {
    final all = [...?_instruments?.workingCopy.instruments]
      ..sort((a, b) => a.slot.compareTo(b.slot));
    if (all.isEmpty) return emit(const StageInstrumentNote());
    final played = all
        .where((i) => i.midi.enabled && i.midi.deviceId != null)
        .firstOrNull;
    if (played == null) {
      return emit(StageInstrumentNote(instrument: all.first.name));
    }
    final id = played.midi.deviceId!;
    final names = {
      for (final d in _connection.devices) d.id: d.name,
      ..._connection.names,
    };
    emit(StageInstrumentNote(instrument: played.name, device: names[id] ?? id));
  }

  @override
  Future<void> close() async {
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await super.close();
  }
}
