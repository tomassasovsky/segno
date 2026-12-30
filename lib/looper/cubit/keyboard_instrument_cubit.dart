import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:instrument_repository/instrument_repository.dart';

/// An instrument the keyboard can play.
typedef KeyboardChoice = ({String id, String name});

/// Which instrument the keyboard plays (SEG-308).
final class KeyboardInstrumentState extends Equatable {
  /// Creates a [KeyboardInstrumentState].
  const new({this.choices = const [], this.chosenId, this.layers = const []});

  /// The instruments the keyboard changes between, in order.
  final List<KeyboardChoice> choices;

  /// The one of [choices] it plays; null with none.
  final String? chosenId;

  /// The names of the instruments it always plays.
  final List<String> layers;

  /// Where the one it plays is among [choices], from 0; -1 with none.
  int get index => choices.indexWhere((c) => c.id == chosenId);

  /// The one it plays; null with none.
  KeyboardChoice? get chosen => index < 0 ? null : choices[index];

  /// The one Next instrument changes to; null with nothing to change to.
  KeyboardChoice? get next =>
      choices.length < 2 ? null : choices[(index + 1) % choices.length];

  @override
  List<Object?> get props => [choices, chosenId, layers];
}

/// Follows and changes the instrument the keyboard plays, for the stage's
/// band. A build without instruments passes none and offers nothing.
class KeyboardInstrumentCubit extends Cubit<KeyboardInstrumentState> {
  /// Creates a [KeyboardInstrumentCubit] over [instruments].
  new({required InstrumentRepository? instruments})
    : _instruments = instruments,
      super(
        instruments == null
            ? const KeyboardInstrumentState()
            : _read(instruments.state),
      ) {
    _subscription = instruments?.states.listen((state) => emit(_read(state)));
  }

  final InstrumentRepository? _instruments;
  StreamSubscription<InstrumentsState>? _subscription;

  static KeyboardInstrumentState _read(InstrumentsState state) =>
      KeyboardInstrumentState(
        choices: [for (final i in state.choices) (id: i.id, name: i.name)],
        chosenId: state.chosen?.id,
        layers: [for (final i in state.layers) i.name],
      );

  /// Has the keyboard play instrument [id].
  void choose(String id) => _instruments?.choose(id);

  @override
  Future<void> close() async {
    await _subscription?.cancel();
    await super.close();
  }
}
