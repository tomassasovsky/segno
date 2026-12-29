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
///
/// While `sessionBlocked` a session is changing and every command is refused,
/// as the foot's are: it would cut off the file the session is loading, or
/// edit the list it is replacing.
class BackingCubit({
  required BackingPlayer player,
  required bool Function() sessionBlocked,
}) extends Cubit<BackingCubitState> {
  /// Follows [player].
  this : super(BackingCubitState(backing: player.state)) {
    _subscription = player.states.listen(
      (backing) => emit(BackingCubitState(backing: backing)),
    );
  }

  final BackingPlayer _player = player;
  final bool Function() _sessionBlocked = sessionBlocked;
  late final StreamSubscription<BackingState> _subscription;

  void _run(void Function() command) {
    if (!_sessionBlocked()) command();
  }

  /// Selects [digest].
  void select(String digest) => _run(() => _player.select(digest));

  /// Play / Pause on the selection (plan D4).
  void play() => _run(() => unawaited(_player.play()));

  /// Pause.
  void pause() => _run(_player.pause);

  /// Stop and rewind.
  void stop() => _run(_player.stop);

  /// Play the loaded file from its start.
  void restart() => _run(() => unawaited(_player.restart()));

  /// Seek the loaded file.
  void seek(Duration position) => _run(() => _player.seek(position));

  /// Clear backing (the surface asked first).
  void clear() => _run(_player.clear);

  /// Add to prepared.
  void addToPrepared(BackingAsset asset) =>
      _run(() => unawaited(_player.addToPrepared(asset)));

  /// Remove from prepared.
  void remove(String digest) => _run(() => unawaited(_player.remove(digest)));

  /// Moves [digest] to place [to] of the list.
  void move(String digest, int to) =>
      _run(() => unawaited(_player.move(digest, to)));

  @override
  Future<void> close() async {
    await _subscription.cancel();
    return await super.close();
  }
}
