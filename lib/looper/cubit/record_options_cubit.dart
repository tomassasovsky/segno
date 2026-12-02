import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/model/record_length.dart';
import 'package:segno/looper/model/record_options.dart';
import 'package:segno/looper/model/record_options_view_state.dart';

/// Presents accepted recording options and the latest length edit result.
class RecordOptionsCubit({required RecordSettings settings})
    extends Cubit<RecordOptionsViewState> {
  /// Borrows the application owner without taking over its lifetime.
  this : super(RecordOptionsViewState(options: settings.state)) {
    _subscription = settings.stream.listen(_onSettings);
  }

  final RecordSettings _settings = settings;
  late final StreamSubscription<RecordOptions> _subscription;
  int _nextAttempt = 0;
  RecordLengthLifetime? _attemptLifetime;

  void _onSettings(RecordOptions options) {
    emit(
      RecordOptionsViewState(
        options: options,
        lengthAttempt: _attemptLifetime == _settings.recordLengthLifetime
            ? state.lengthAttempt
            : null,
        looperModeGates: state.looperModeGates,
        modeRequest: state.modeRequest,
      ),
    );
  }

  Future<void> setRecDub({required bool value}) =>
      _settings.setRecDub(value: value);
  Future<void> setDefaultMultiple(int multiple) =>
      _settings.setDefaultMultiple(multiple);
  Future<void> setDefaultLengthBars(int bars) => _setLength(null, bars);

  /// Measures what switching to each looper mode would do right now, into
  /// [RecordOptionsViewState.looperModeGates].
  void measureLooperModes() {
    if (isClosed) return;
    emit(
      RecordOptionsViewState(
        options: state.options,
        lengthAttempt: state.lengthAttempt,
        modeRequest: state.modeRequest,
        looperModeGates: {
          for (final mode in LooperMode.values)
            mode: _settings.looperModeGate(mode),
        },
      ),
    );
  }

  /// Asks to switch the looper to [mode], under the accepted mode-change
  /// contract, and says what it came to in
  /// [RecordOptionsViewState.modeRequest].
  ///
  /// The engine measures what the change would do: a stopped, fitting rig
  /// switches at once; playing loops ask the player to confirm stopping them
  /// first ([LooperModeOutcome.confirm]), and the view asks again with
  /// [confirmed] when they do; a capture, a queued action or unfit spans
  /// refuse with their reason. A confirmed request is measured again: a pedal
  /// may have armed a take while the question was up. No audio is cleared,
  /// trimmed or stretched to make a mode fit.
  void requestLooperMode(LooperMode mode, {bool confirmed = false}) {
    if (isClosed) return;
    final gate = _settings.looperModeGate(mode);
    final outcome = switch (gate) {
      LooperModeGate.playing when !confirmed => LooperModeOutcome.confirm,
      LooperModeGate.open ||
      LooperModeGate.playing => LooperModeOutcome.switched,
      LooperModeGate.capturing ||
      LooperModeGate.queued ||
      LooperModeGate.spans => LooperModeOutcome.refused,
    };
    if (outcome == LooperModeOutcome.switched) {
      unawaited(_settings.setLooperMode(mode));
    }
    emit(
      RecordOptionsViewState(
        options: state.options,
        lengthAttempt: state.lengthAttempt,
        looperModeGates: state.looperModeGates,
        modeRequest: LooperModeRequest(
          serial: (state.modeRequest?.serial ?? 0) + 1,
          mode: mode,
          outcome: outcome,
          gate: gate,
        ),
      ),
    );
  }

  Future<void> setTrackRecordLength({
    required int channel,
    required int? bars,
  }) => _setLength(channel, bars);

  Future<void> _setLength(int? channel, int? bars) async {
    if (isClosed) return;
    final id = ++_nextAttempt;
    final lifetime = _settings.recordLengthLifetime;
    _attemptLifetime = lifetime;
    emit(
      RecordOptionsViewState(
        options: state.options,
        lengthAttempt: LengthEditAttempt(
          id: id,
          channel: channel,
          bars: bars,
          phase: LengthEditPhase.pending,
        ),
        looperModeGates: state.looperModeGates,
        modeRequest: state.modeRequest,
      ),
    );
    final outcome = channel == null
        ? await _settings.setDefaultLengthBars(bars ?? 0)
        : await _settings.setTrackRecordLength(channel: channel, bars: bars);
    if (isClosed || state.lengthAttempt?.id != id) return;
    if (lifetime != _settings.recordLengthLifetime ||
        outcome.status == RecordLengthStatus.superseded) {
      emit(
        RecordOptionsViewState(
          options: state.options,
          looperModeGates: state.looperModeGates,
          modeRequest: state.modeRequest,
        ),
      );
      return;
    }
    emit(
      RecordOptionsViewState(
        options: state.options,
        lengthAttempt: LengthEditAttempt(
          id: id,
          channel: channel,
          bars: bars,
          phase: outcome.isOk
              ? LengthEditPhase.applied
              : LengthEditPhase.refused,
          capacityFailure: outcome.engineResult == EngineResult.capacity,
        ),
        looperModeGates: state.looperModeGates,
        modeRequest: state.modeRequest,
      ),
    );
  }

  @override
  Future<void> close() async {
    await _subscription.cancel();
    await super.close();
  }
}
