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
      _askCode(console.address);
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

  /// What the camera read last while this was busy with another code.
  String? _readMeanwhile;

  /// Links with the console at [address], or asks for its code first.
  Future<void> choose(ConsoleAddress address) async {
    final question = ++_question;
    emit(state._at(isBusy: true, isScanning: state.isScanning));
    final FromConsole<HelloReply> met;
    try {
      met = await _console.hello(address);
    } on LinkException catch (exception) {
      if (question != _question) return;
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
    if (question != _question) return;
    final (:consoleId, :reply) = met;
    if (_troubleWith(reply) case final trouble?) {
      return emit(state._at(trouble: trouble));
    }
    if (state.console.known.any((known) => known.id == consoleId)) {
      await _connect(address);
    } else {
      _askCode(address);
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

  /// Looks for the code of a console with the camera.
  void scan() {
    _leave();
    emit(state._at(isScanning: true));
  }

  /// The camera read [text]. If that is the code of a console, this pairs with
  /// it, as [deviceName]; whatever else the camera sees is none of our concern.
  Future<void> scanned(String text, {required String deviceName}) async {
    if (!state.isScanning) return;
    if (state.isBusy) {
      // The camera says it only once, and the code may have just changed.
      _readMeanwhile = text;
      return;
    }
    _readMeanwhile = null;
    final link = PairingLink.tryParse(text);
    if (link == null) {
      if (!PairingLink.isNewer(text)) return;
      return emit(
        state._at(isScanning: true, trouble: ConnectTrouble.appTooOld),
      );
    }
    final question = ++_question;
    emit(state._at(isScanning: true, isBusy: true));
    final trouble = await _pairByLink(link, deviceName, question);
    if (question != _question) return;
    if (trouble == null) return _paired();
    _chosen = null;
    emit(
      state._at(
        isScanning: true,
        trouble: switch (trouble) {
          // It changes every two minutes, and a picture of it stays.
          ConnectTrouble.wrongCode ||
          ConnectTrouble.noCodeShown => ConnectTrouble.oldCode,
          _ => trouble,
        },
      ),
    );
    if (_readMeanwhile case final next? when next != text) {
      await scanned(next, deviceName: deviceName);
    }
  }

  Future<ConnectTrouble?> _pairByLink(
    PairingLink link,
    String deviceName,
    int question,
  ) async {
    try {
      final (:address, :reply) = await _console.find(link);
      if (question != _question) return null;
      return _troubleWith(reply) ??
          await _pairWith(address, code: link.code, deviceName: deviceName);
    } on AnotherConsole {
      return ConnectTrouble.anotherConsole;
    } on LinkException {
      return ConnectTrouble.noAnswer;
    }
  }

  /// Asks for the digits in place of the camera: of the console on the network,
  /// or of the one the player picks when there is not just one.
  Future<void> typeInstead() async {
    if (state.found case [final only]) {
      await choose(ConsoleAddress(only.host, only.port));
    } else {
      back();
    }
  }

  /// Pairs with the console that shows [code], as [deviceName].
  Future<void> pair({required String code, required String deviceName}) async {
    final pairing = state.pairing;
    if (pairing == null || state.isBusy) return;
    final question = ++_question;
    emit(state._at(pairing: pairing, isBusy: true));
    final trouble = await _pairWith(
      pairing,
      code: code,
      deviceName: deviceName,
    );
    if (question != _question) return;
    if (trouble == null) return _paired();
    _chosen = null;
    emit(state._at(pairing: pairing, trouble: trouble));
  }

  /// Null when it is paired.
  Future<ConnectTrouble?> _pairWith(
    ConsoleAddress address, {
    required String code,
    required String deviceName,
  }) async {
    _chosen = address;
    try {
      await _console.pair(address, code: code, deviceName: deviceName);
      return null;
    } on LinkException catch (exception) {
      return switch (exception) {
        WrongCode() => ConnectTrouble.wrongCode,
        PairingClosed() => ConnectTrouble.noCodeShown,
        SlowDown() => ConnectTrouble.tooFast,
        BadReply() => ConnectTrouble.notSegno,
        _ => ConnectTrouble.noAnswer,
      };
    } on TokenStoreException {
      return ConnectTrouble.notKept;
    }
  }

  /// The link may be open already.
  void _paired() => emit(state._at()._with(isDone: state.isDone));

  /// Null when this app and the console understand each other.
  static ConnectTrouble? _troubleWith(HelloReply console) =>
      switch (console.protocol) {
        > kCompanionProtocolVersion => ConnectTrouble.appTooOld,
        < kCompanionProtocolVersion => ConnectTrouble.consoleTooOld,
        _ => null,
      };

  /// Back from the camera or the code to the consoles.
  void back() {
    _leave();
    emit(state._at());
  }

  /// What was asked does not matter any more.
  void _leave() {
    _question++;
    _chosen = null;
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
      _askCode(console.address);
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

  void _askCode(ConsoleAddress address) => emit(state._at(pairing: address));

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
    // No answer that comes now pairs with a console.
    _leave();
    _patience.cancel();
    _measuring.cancel();
    unawaited(_states.cancel());
    // The search ends when nobody listens. The system takes its time.
    unawaited(_found.cancel());
    await super.close();
  }
}
