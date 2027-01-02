import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'transport_state.dart';

/// Starts and stops the console, sets its tempo and its time signature and
/// takes back what was changed, for the playing pages.
class TransportCubit extends Cubit<TransportState> {
  new({required this._console}) : super(const TransportState()) {
    _hear(
      _console.watchValue<TransportInfo>(StateKeys.transport),
      (transport) => _transport = transport,
    );
    _hear(_console.watchValue<RigInfo>(StateKeys.rig), (rig) => _rig = rig);
    _hear(_console.undoDepth, (depth) => _depth = depth);
    _hear(_console.states, (_) {});
    _hear(_console.clock.changes, (_) {});
    _show();
  }

  /// The steps of one go at the tempo are one step to undo: after this long
  /// without another, the go is over.
  static const Duration _stepsRest = Duration(milliseconds: 300);
  static const Duration _tapsRest = Duration(seconds: 1);

  /// A tap this long after the last one, in µs, starts a new count.
  static const int _tapsApart = 2 * Duration.microsecondsPerSecond;
  static const int _minTaps = 3;
  static const int _maxTaps = 5;

  /// Where the steps start when there is no tempo.
  static const double _firstTempo = 120;

  final ConsoleRepository _console;
  final List<StreamSubscription<void>> _hearing = [];

  TransportInfo? _transport;
  RigInfo? _rig;
  int _depth = 0;

  ControlHold? _hold;
  Timer? _rest;
  final List<int> _taps = [];

  void _hear<T>(Stream<T> stream, void Function(T value) keep) => _hearing.add(
    stream.listen((value) {
      keep(value);
      _show();
    }),
  );

  void _show() {
    if (isClosed) return;
    emit(
      TransportState(
        transport: _transport,
        rig: _rig,
        loop: _console.clock.loop,
        isThere: switch (_console.state.link) {
          // A command that does not go out then is answered with a reason.
          ConsoleLinkStatus.online ||
          ConsoleLinkStatus.quiet ||
          ConsoleLinkStatus.connecting => true,
          _ => false,
        },
        canUndo: _depth > 0,
      ),
    );
  }

  /// Starts the music, or stops it.
  void playOrStop() {
    if (state.hindrance != null) return;
    unawaited(_console.send(state.isPlaying ? const Stop() : const Play()));
  }

  /// One beat a minute less.
  void slower() => _stepTempo(-1);

  /// One beat a minute more.
  void faster() => _stepTempo(1);

  void _stepTempo(int by) {
    final tempo = state.tempo;
    _setTempo(tempo == null ? _firstTempo : (tempo + by).toDouble());
    _restAfter(_stepsRest);
  }

  /// The player taps along. The third tap sets the tempo.
  void tapTempo() {
    final at = _console.clock.now;
    if (_taps.isNotEmpty && at - _taps.last > _tapsApart) _taps.clear();
    _taps.add(at);
    if (_taps.length > _maxTaps) _taps.removeAt(0);
    if (_taps.length < _minTaps) return;
    final gap = (_taps.last - _taps.first) / (_taps.length - 1);
    if (gap <= 0) return;
    _setTempo((Duration.microsecondsPerMinute / gap).roundToDouble());
    _restAfter(_tapsRest);
  }

  void _setTempo(double bpm) {
    final old = _transport?.bpm;
    if (old == null || state.tempoLock != null) return;
    final to = SetTempo(
      bpm.clamp(TransportState.minTempo, TransportState.maxTempo),
    );
    if (_hold?.ended ?? false) unawaited(_endHold());
    (_hold ??= _console.hold(back: SetTempo(old))).turn(to);
  }

  /// Sets the tempo that the player typed.
  Future<void> setTempo(double bpm) async {
    // What was tapped before is a step of its own.
    await _endHold();
    final old = _transport?.bpm;
    if (old == null || old == bpm || state.tempoLock != null) return;
    await _console.edit(SetTempo(bpm), back: SetTempo(old));
  }

  /// Forgets the tempo, so that the next first loop sets it, and says so with
  /// [onCleared].
  Future<void> clearTempo({void Function()? onCleared}) async {
    await _endHold();
    final old = _transport?.bpm;
    if (old == null || !state.canClearTempo) return;
    final answer = await _console.edit(const SetTempo(0), back: SetTempo(old));
    if (answer.status == ResultStatus.ok) onCleared?.call();
  }

  /// Reads the loop as [twice] its bars, or as half of them, and the tempo with
  /// it.
  Future<void> scaleBars({required bool twice}) async {
    await _endHold();
    await _console.edit(
      ScaleLoopBars(twice: twice),
      back: ScaleLoopBars(twice: !twice),
    );
  }

  /// Sets the beats in a bar, and the note that a beat is.
  void setSignature((int, int) signature) {
    final old = state.signature;
    if (old == null || old == signature || state.signatureLocked) return;
    unawaited(
      _console.edit(
        SetSignature(numerator: signature.$1, denominator: signature.$2),
        back: SetSignature(numerator: old.$1, denominator: old.$2),
      ),
    );
  }

  void _restAfter(Duration rest) {
    _rest?.cancel();
    _rest = Timer(rest, () => unawaited(_endHold()));
  }

  Future<void> _endHold() async {
    _rest?.cancel();
    final hold = _hold;
    _hold = null;
    await hold?.release();
  }

  /// Takes the last change back.
  void undo() => unawaited(_undo());

  Future<void> _undo() async {
    // The tempo that was just set is the last change, once it is over.
    await _endHold();
    await _console.undo();
  }

  @override
  Future<void> close() async {
    unawaited(_endHold());
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
