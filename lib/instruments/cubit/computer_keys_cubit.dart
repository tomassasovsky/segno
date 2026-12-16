import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno/instruments/application/instrument_settings.dart';

/// The instrument a computer key plays: its id, and the name Tracks says.
typedef KeyClaim = ({String id, String name});

/// Which computer keys play an instrument now, and which of them Tracks
/// has already said so for.
class ComputerKeysState extends Equatable {
  /// Creates a [ComputerKeysState].
  const new({this.claims = const {}, this.told = const {}});

  /// Whether Tracks should say that [label] plays its instrument: it has
  /// not said so for that instrument yet.
  bool untold(String label) {
    final owner = claims[label];
    return owner != null && told[label] != owner.id;
  }

  /// Each key label an instrument with its computer keys on maps, with the
  /// first such instrument.
  final Map<String, KeyClaim> claims;

  /// Each claimed key Tracks has told of this run, with the id of the
  /// instrument it named: a key that comes to play another instrument is
  /// told again, and a key no longer claimed is forgotten.
  final Map<String, String> told;

  /// A copy with the given fields replaced.
  ComputerKeysState copyWith({
    Map<String, KeyClaim>? claims,
    Map<String, String>? told,
  }) =>
      ComputerKeysState(claims: claims ?? this.claims, told: told ?? this.told);

  @override
  List<Object?> get props => [claims, told];
}

/// Plays instruments from the computer keyboard (#1197 D9, desktop builds
/// only): a key down plays every instrument whose computer keys are on and
/// map it, a key up ends what that key started whatever the mappings say
/// by then, and [releaseAll] lets go of every key.
///
/// The keys it claims are not Tracks shortcuts while claimed: Tracks reads
/// [ComputerKeysState.claims] and tells the player once per key
/// ([markTold]).
class ComputerKeysCubit extends Cubit<ComputerKeysState> {
  /// Creates a [ComputerKeysCubit] over [settings]' instruments.
  new({required InstrumentSettings settings})
    : _notes = settings.repository.notes,
      super(ComputerKeysState(claims: _claims(settings.repository.state))) {
    _subscription = settings.repository.states.listen((runtime) {
      if (isClosed) return;
      final claims = _claims(runtime);
      emit(
        state.copyWith(
          claims: claims,
          told: {
            for (final MapEntry(:key, :value) in state.told.entries)
              if (claims.containsKey(key)) key: value,
          },
        ),
      );
    });
  }

  static Map<String, KeyClaim> _claims(InstrumentsState runtime) {
    final claims = <String, KeyClaim>{};
    for (final instrument in runtime.workingCopy.instruments) {
      if (!instrument.keys.enabled) continue;
      for (final mapping in instrument.keys.mappings) {
        claims.putIfAbsent(
          mapping.key.toUpperCase(),
          () => (id: instrument.id, name: instrument.name),
        );
      }
    }
    return claims;
  }

  final NoteDispatcher _notes;
  late final StreamSubscription<InstrumentsState> _subscription;

  /// The key labelled [label] went down: what maps it plays. A repeat of a
  /// held key plays nothing more.
  void keyDown(String label) => _notes.keyDown(label);

  /// The key labelled [label] went up: what it started ends.
  void keyUp(String label) => _notes.keyUp(label);

  /// Focus left the app, the window deactivated or the app paused: every
  /// key lets go.
  void releaseAll() => _notes.releaseAllKeys();

  /// Tracks told the player which instrument [label] plays now.
  void markTold(String label) {
    final key = label.toUpperCase();
    final owner = state.claims[key];
    if (owner == null) return;
    emit(state.copyWith(told: {...state.told, key: owner.id}));
  }

  @override
  Future<void> close() async {
    releaseAll();
    await _subscription.cancel();
    await super.close();
  }
}
