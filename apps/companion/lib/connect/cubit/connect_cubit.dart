import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion/connect/address_text.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'connect_state.dart';

/// Finds a console, pairs with it and links with it.
class ConnectCubit extends Cubit<ConnectState> {
  /// Creates a [ConnectCubit].
  new({required this._console})
    : super(
        ConnectState(console: _console.state, delay: _console.clock.delay),
      ) {
    _states = _console.states.listen(_became);
    _found = _console.found.listen(_saw);
    _patience = Timer(
      _enoughLooking,
      () => emit(state._with(lookedLong: true)),
    );
    // As often as the console is asked.
    _measuring = Timer.periodic(
      const Duration(seconds: 1),
      (_) => emit(state._with(delay: _delay)),
    );
    if (_console.state case ConsoleState(
      refusal: ConsoleRefusal.forgotten || ConsoleRefusal.unreadable,
      :final console?,
    )) {
      _askCode(console.address, console.name);
    }
  }

  /// A console on the network says so within a second or two.
  static const Duration _enoughLooking = Duration(seconds: 10);

  final ConsoleRepository _console;
  late final StreamSubscription<void> _states;
  late final StreamSubscription<void> _found;
  late final Timer _patience;
  late final Timer _measuring;

  /// The console that the player chose here.
  ConsoleAddress? _chosen;

  /// Counts the questions, so that the answer to an older one is dropped.
  int _question = 0;

  /// Links with the console at [address], or asks for its code first.
  Future<void> choose(ConsoleAddress address) async {
    final question = ++_question;
    emit(state._at(isBusy: true));
    final FromConsole<HelloReply> met;
    try {
      met = await _console.hello(address);
    } on LinkException catch (exception) {
      if (question != _question || isClosed) return;
      final announces = state.found.any(
        (console) => ConsoleAddress(console.host, console.port) == address,
      );
      return emit(
        state._at(
          trouble: exception is BadReply
              ? ConnectTrouble.notSegno
              : announces
              ? ConnectTrouble.turnedOff
              : ConnectTrouble.noAnswer,
        ),
      );
    }
    if (question != _question || isClosed) return;
    final (:consoleId, reply: hello) = met;
    if (hello.protocol != kCompanionProtocolVersion) {
      return emit(
        state._at(
          trouble: hello.protocol > kCompanionProtocolVersion
              ? ConnectTrouble.appTooOld
              : ConnectTrouble.consoleTooOld,
        ),
      );
    }
    if (state.console.known.any((known) => known.id == consoleId)) {
      await _connect(address);
    } else {
      _askCode(address, hello.consoleName);
    }
  }

  /// Links with the console at the address that was typed as [text].
  Future<void> chooseTyped(String text) async {
    final address = consoleAddressOf(text);
    if (address == null) {
      return emit(state._at(trouble: ConnectTrouble.badAddress));
    }
    await choose(address);
  }

  /// Pairs with the console that shows [code], as [deviceName].
  Future<void> pair({required String code, required String deviceName}) async {
    final pairing = state.pairing;
    if (pairing == null || state.isBusy) return;
    final question = ++_question;
    emit(state._at(pairing: pairing, isBusy: true));
    _chosen = pairing.address;
    try {
      await _console.pair(pairing.address, code: code, deviceName: deviceName);
      if (question != _question || isClosed) return;
      emit(state._at()._with(isDone: state.isDone));
    } on LinkException catch (exception) {
      _notPaired(question, switch (exception) {
        WrongCode() => ConnectTrouble.wrongCode,
        PairingClosed() => ConnectTrouble.noCodeShown,
        SlowDown() => ConnectTrouble.tooFast,
        BadReply() => ConnectTrouble.notSegno,
        _ => ConnectTrouble.noAnswer,
      });
    } on TokenStoreException {
      _notPaired(question, ConnectTrouble.notKept);
    }
  }

  void _notPaired(int question, ConnectTrouble trouble) {
    if (question != _question || isClosed) return;
    _chosen = null;
    emit(state._at(pairing: state.pairing, trouble: trouble));
  }

  /// Back from the code to the consoles.
  void back() {
    _question++;
    _chosen = null;
    emit(state._at());
  }

  /// Links with the console that this app plays itself.
  Future<void> tryPretend() => _connect(ConsoleAddress.pretend);

  /// Tries the chosen console again, which did not take this device.
  Future<void> tryAgain() async {
    if (state.chosen case final console?) await _connect(console.address);
  }

  /// Asks for the code of the chosen console, whose pairing is lost.
  void pairAgain() {
    if (state.chosen case final console?) {
      _askCode(console.address, console.name);
    }
  }

  /// Ends the pairing with the console [id].
  Future<void> forget(String id) => _console.forget(id);

  Future<void> _connect(ConsoleAddress address) async {
    _question++;
    _chosen = address;
    emit(state._at());
    await _console.connect(address);
  }

  void _askCode(ConsoleAddress address, String name) => emit(
    state._at(
      pairing: ConsoleToPair(address: address, name: name),
    ),
  );

  LinkDelay? _delay() => _console.clock.delay;

  void _became(ConsoleState console) => emit(
    state._with(
      console: console,
      delay: _delay,
      isDone:
          _chosen != null &&
          console.link == ConsoleLinkStatus.online &&
          console.console?.address == _chosen,
    ),
  );

  void _saw(List<FoundConsole> found) => emit(state._with(found: found));

  @override
  Future<void> close() async {
    _patience.cancel();
    _measuring.cancel();
    unawaited(_states.cancel());
    // The search ends when nobody listens. The system takes its time.
    unawaited(_found.cancel());
    await super.close();
  }
}
