import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'footswitch_state.dart';

/// Which footswitch turns a pedal, or a whole board, on and off in FX mode.
class FootswitchCubit extends Cubit<FootswitchState> {
  /// Creates a [FootswitchCubit] for the pedal at [_slot] in [_chain], or for
  /// the whole board of [_chain] without one.
  new({required this._console, required this._chain, this._slot})
    : super(const FootswitchState()) {
    _hearing = _console
        .watchValue<FootswitchesInfo>(StateKeys.footswitches)
        .listen((_) => _show());
    _show();
  }

  final ConsoleRepository _console;
  final BoardPlace _chain;
  final String? _slot;
  late final StreamSubscription<void> _hearing;

  void _show() {
    if (isClosed) return;
    final info = _console.value<FootswitchesInfo>(StateKeys.footswitches);
    if (info == null) return emit(const FootswitchState());
    final turning = {
      for (final each in info.turning(_chain.text, slot: _slot)) each.id,
    };
    emit(
      FootswitchState(
        switches: {
          for (final each in info.switches)
            // One that was pulled out still turns it.
            if (each.plugged || turning.contains(each.id)) each.id: each.name,
        },
        turning: turning,
        // A whole track always has its own to go back to.
        canBeNone: _slot != null || _chain.stage != BoardStage.track,
      ),
    );
  }

  /// Has the footswitch [id] alone turn it, or none without one.
  void choose(String? id) => unawaited(
    _console.send(SetFootswitch(chain: _chain.text, slot: _slot, to: id)),
  );

  @override
  Future<void> close() async {
    await _hearing.cancel();
    await super.close();
  }
}
