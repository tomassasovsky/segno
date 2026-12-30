import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/model/tempo_state.dart';

/// Presents the application-owned tempo, Click, and recording-start settings.
class TempoCubit({required TempoSettings settings}) extends Cubit<TempoState> {
  /// Borrows [settings]; closing the view never closes the transaction owner.
  this : super(settings.state) {
    _subscription = settings.stream.listen(emit);
  }

  final TempoSettings _settings = settings;
  late final StreamSubscription<TempoState> _subscription;

  /// Sets the tempo; the engine's answer, so a refusal can say why.
  // ignore: prefer_void_public_cubit_methods
  Future<EngineResult> setTempo(double bpm) => _settings.setTempo(bpm);

  /// Clears the tempo; the engine's answer, so a refusal can say why.
  // ignore: prefer_void_public_cubit_methods
  Future<EngineResult> clearTempo() => _settings.clearTempo();
  Future<void> setTimeSignature(int num, int den) =>
      _settings.setTimeSignature(num, den);
  Future<void> setClickOutput(int mask) => _settings.setClickOutput(mask);
  Future<void> setClickVolume(double volume) async {
    await _settings.clickVolumeOwner.set(volume);
  }

  Future<void> setClickMode(ClickMode mode) async {
    await _settings.clickModeOwner.set(mode);
  }

  Future<void> setCountInBars(int bars) async {
    await _settings.recordStartControl.setCountInBars(bars);
  }

  Future<void> setSoundStart({required bool enabled}) async {
    await _settings.recordStartControl.setSoundStart(enabled: enabled);
  }

  void tapTempo() {
    _settings.tapTempo();
  }

  /// Reads the loop as half its bars, at half the tempo (#1936).
  void halveLoopBars() {
    _settings.scaleLoopBars(double: false);
  }

  /// Reads the loop as twice its bars, at twice the tempo (#1936).
  void doubleLoopBars() {
    _settings.scaleLoopBars(double: true);
  }

  @override
  Future<void> close() async {
    await _subscription.cancel();
    await super.close();
  }
}
