import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'loop_state.dart';

/// Sets the click that loops are recorded to, and what is counted before them.
class LoopCubit extends Cubit<LoopState> {
  new({required this._console}) : super(const LoopState()) {
    _hear(
      _console.watchValue<RecordingInfo>(StateKeys.recording),
      (recording) => _recording = recording,
    );
    _hear(
      _console.watchValue<ClickInfo>(StateKeys.click),
      (click) => _click = click,
    );
    _hear(
      _console.watchValue<ClickPanInfo>(StateKeys.clickPan),
      (info) => _clickPan = info?.pan,
    );
    _show();
  }

  final ConsoleRepository _console;
  final List<StreamSubscription<void>> _hearing = [];
  RecordingInfo? _recording;
  ClickInfo? _click;
  double? _clickPan;

  /// The finger on a control, and which control that is.
  ControlHold? _hold;
  Object? _held;

  void _hear<T>(Stream<T> stream, void Function(T value) keep) => _hearing.add(
    stream.listen((value) {
      keep(value);
      _show();
    }),
  );

  void _show() {
    if (isClosed) return;
    emit(LoopState(recording: _recording, click: _click, clickPan: _clickPan));
  }

  /// Counts [bars] before a recording, which then starts after them.
  void setCountIn(int bars) {
    final old = _recording;
    if (old == null || old.countIn == bars) return;
    _edit(
      SetTakeStart(countIn: bars, onSound: false),
      back: SetTakeStart(countIn: old.countIn, onSound: old.onSound),
    );
  }

  /// Sets when the click is heard.
  void setClickMode(ClickMode mode) {
    final old = _click?.mode;
    if (old == null || old == mode) return;
    _edit(SetClickMode(mode), back: SetClickMode(old));
  }

  /// The finger turns the level of the click to [gain].
  void turnClickLevel(double gain) {
    if (_click case ClickInfo(gain: final old)) {
      _turn(SetClickLevel(gain), back: SetClickLevel(old));
    }
  }

  /// The finger turns the click to [pan].
  void turnClickPan(double pan) {
    if (_clickPan case final old?) {
      _turn(SetClickPan(pan), back: SetClickPan(old));
    }
  }

  void _edit(Command command, {required Command back}) =>
      unawaited(_console.edit(command, back: back));

  void _turn(Command to, {required Command back}) {
    if (_held != to.control) released();
    _held = to.control;
    (_hold ??= _console.hold(back: back)).turn(to);
  }

  /// The finger leaves what it turned.
  void released() {
    unawaited(_hold?.release());
    _hold = null;
    _held = null;
  }

  @override
  Future<void> close() async {
    released();
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
