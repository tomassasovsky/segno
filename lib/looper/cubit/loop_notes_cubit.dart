import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';

/// A loop's notes as the Quantize foot mode draws them (SEG-306).
class LoopNotes extends Equatable {
  /// Creates a [LoopNotes].
  const new(this.notes);

  /// Each note, in the order played.
  final List<LoopNote> notes;

  @override
  List<Object?> get props => [notes];
}

/// Follows where one track's notes were played and are heard. The engine
/// announces neither, so this asks for them a few times a second and emits
/// only a change. While a new layer or an Undo is looked at, the notes before
/// it stay.
class LoopNotesCubit extends Cubit<LoopNotes> {
  /// Creates a [LoopNotesCubit] for track [_channel] of [repository].
  new({required LooperRepository repository, required int channel})
    : _repository = repository,
      _channel = channel,
      super(LoopNotes(repository.readLoopNotes(channel) ?? const [])) {
    _timer = Timer.periodic(interval, (_) => _read());
  }

  /// How often it asks.
  static const Duration interval = Duration(milliseconds: 100);

  final LooperRepository _repository;
  final int _channel;
  late final Timer _timer;

  void _read() {
    final notes = _repository.readLoopNotes(_channel);
    if (notes != null) emit(LoopNotes(notes));
  }

  @override
  Future<void> close() {
    _timer.cancel();
    return super.close();
  }
}
