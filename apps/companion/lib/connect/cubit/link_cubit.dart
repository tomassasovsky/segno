import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'link_state.dart';

/// How the link to the console is, for the whole app and as long as it runs.
class LinkCubit extends Cubit<LinkState> {
  new({required this._console}) : super(LinkState(console: _console.state)) {
    _listeners = [
      _console.states.listen((console) => emit(state._with(console: console))),
      _console.watchValue<RigInfo>(StateKeys.rig).listen(_rigged),
      _console.refusals.listen(_refused),
    ];
  }

  final ConsoleRepository _console;
  late final List<StreamSubscription<void>> _listeners;

  /// Links with the console that this device used last.
  Future<void> start() async {
    await _console.load();
    if (isClosed) return;
    emit(state._with(isReady: true, console: _console.state));
  }

  /// The app is on the screen again.
  Future<void> resumed() => _console.resumed();

  /// Tries the console again that did not take this device.
  Future<void> tryAgain() async {
    if (state.console.console case final console?) {
      await _console.connect(console.address);
    }
  }

  /// Links with the console that this app plays itself.
  Future<void> tryPretend() => _console.connect(ConsoleAddress.pretend);

  void _rigged(RigInfo? rig) => emit(
    state._with(
      hasValues: rig != null,
      isSilent: rig != null && !rig.running && !rig.starting,
    ),
  );

  void _refused(CommandReason reason) => emit(
    state._with(
      refusal: LinkRefusal(
        number: (state.refusal?.number ?? 0) + 1,
        reason: reason,
        wasOnline: _console.state.link == ConsoleLinkStatus.online,
      ),
    ),
  );

  @override
  Future<void> close() async {
    for (final listener in _listeners) {
      unawaited(listener.cancel());
    }
    await super.close();
  }
}
