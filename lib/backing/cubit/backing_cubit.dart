import 'dart:async';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:segno/backing/application/backing_player.dart';
import 'package:segno/backing/model/backing_state.dart';

part 'backing_cubit_state.dart';

/// Presents the [BackingPlayer] to the backing surfaces (#1200 Part 5): the
/// prepared list, the selection, the transport and the latest refusal. It
/// holds no state of its own; the player is the one owner.
class BackingCubit({required BackingPlayer player})
    extends Cubit<BackingCubitState> {
  /// Follows [player].
  this : super(BackingCubitState(backing: player.state)) {
    _subscription = player.states.listen(
      (backing) => emit(BackingCubitState(backing: backing)),
    );
  }

  final BackingPlayer _player = player;
  late final StreamSubscription<BackingState> _subscription;

  /// Selects [digest].
  void select(String digest) => _player.select(digest);

  /// Play / Pause on the selection (plan D4).
  void play() => unawaited(_player.play());

  /// Pause.
  void pause() => _player.pause();

  /// Stop and rewind.
  void stop() => _player.stop();

  /// Play the loaded file from its start.
  void restart() => unawaited(_player.restart());

  /// Seek the loaded file.
  void seek(Duration position) => _player.seek(position);

  /// Clear backing (the surface asked first).
  void clear() => _player.clear();

  /// Add to prepared.
  void addToPrepared(BackingAsset asset) =>
      unawaited(_player.addToPrepared(asset));

  /// Remove from prepared.
  void remove(String digest) => unawaited(_player.remove(digest));

  /// Moves [digest] to place [to] of the list.
  void move(String digest, int to) => unawaited(_player.move(digest, to));

  @override
  Future<void> close() async {
    await _subscription.cancel();
    return await super.close();
  }
}
