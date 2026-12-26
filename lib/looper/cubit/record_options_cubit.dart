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

  /// Whether a mode switch is with the engine: [measureLooperModes] does not
  /// start it a second time.
  bool _switching = false;

  void _onSettings(RecordOptions options) {
    emit(
      state.withOptions(
        options,
        lengthAttempt: _attemptLifetime == _settings.recordLengthLifetime
            ? state.lengthAttempt
            : null,
      ),
    );
  }

  Future<void> setRecDub({required bool value}) =>
      _settings.setRecDub(value: value);
  Future<void> setAutoLoopDetection({required bool value}) =>
      _settings.setAutoLoopDetection(value: value);

  /// Marks [channel] as a Band rhythm track, or as a section.
  Future<void> setRhythmTrack(int channel, {required bool rhythm}) =>
      _settings.setRhythmTrack(channel, rhythm: rhythm);
  Future<void> setDefaultLengthBars(int bars) => _setLength(null, bars);

  /// Measures what switching to each looper mode would do right now, into
  /// [RecordOptionsViewState.looperModeBlocks].
  ///
  /// A switch [resolveLooperMode] holds goes through here: once its gate
  /// opens the mode switches. When the gate reads another cause, or the same
  /// cause on a track the action did not reach (a take that started behind
  /// a count-in), the hold is dropped and the panel shows that cause.
  void measureLooperModes() {
    if (isClosed) return;
    final blocks = _measure();
    final choice = state.modeChoice;
    final held = choice?.resolving;
    if (choice == null || held == null || _switching) {
      // The mode change itself moves the gates: the result line stays
      // through the measure it causes.
      _emitMode(blocks, choice, switched: state.modeSwitched);
      return;
    }
    final block = blocks[choice.mode]!;
    final gate = block.gate;
    if (gate == LooperModeGate.open || gate == LooperModeGate.playing) {
      _emitMode(blocks, choice);
      unawaited(_switch(choice.mode, held));
    } else {
      final ending =
          gate == held.gate && block.channels.every(held.channels.contains);
      _emitMode(blocks, ending ? choice : LooperModeChoice(choice.mode));
    }
  }

  /// The player picked [mode]'s card on the Loop mode page.
  ///
  /// A mode nothing stands in the way of switches at once. Any other opens
  /// its panel ([RecordOptionsViewState.modeChoice]): the cause, and
  /// [resolveLooperMode] or [dismissLooperModeChoice] to answer it. Picking
  /// the card whose panel is open closes the panel.
  void chooseLooperMode(LooperMode mode) {
    if (isClosed) return;
    if (state.modeChoice?.mode == mode) {
      dismissLooperModeChoice();
      return;
    }
    final blocks = _measure();
    final block = blocks[mode]!;
    if (block.gate == LooperModeGate.open) {
      _emitMode(blocks, null);
      unawaited(_switch(mode, block));
      return;
    }
    _emitMode(blocks, LooperModeChoice(mode));
  }

  /// Keeps the current mode: closes the panel, drops a held switch and
  /// forgets the last result. What the panel's action already did stays
  /// done.
  void dismissLooperModeChoice() {
    if (isClosed) return;
    _emitMode(state.looperModeBlocks, null);
  }

  /// Runs the open panel's action, then switches to its mode.
  ///
  /// The action is the repository's: the tracks whose lengths do not fit
  /// are cleared, the take is ended as the record control's Stop ends it,
  /// or the armed action is withdrawn; playing loops are stopped by the
  /// switch itself. A clear is measured at once. A take may end at the next
  /// bar or loop end and an arm is withdrawn on the audio thread, so that
  /// switch is held ([LooperModeChoice.resolving]) until
  /// [measureLooperModes] finds the gate open.
  void resolveLooperMode() {
    final choice = state.modeChoice;
    if (isClosed || choice == null || choice.resolving != null) return;
    final mode = choice.mode;
    final block = _settings.clearLooperModeBlock(mode);
    final blocks = _measure();
    final gate = blocks[mode]!.gate;
    if (gate == LooperModeGate.open || gate == LooperModeGate.playing) {
      _emitMode(blocks, LooperModeChoice(mode, resolving: block));
      unawaited(_switch(mode, block));
    } else if (gate != block.gate) {
      _emitMode(blocks, choice);
    } else if (gate == LooperModeGate.spans) {
      // The clear was refused: the lengths are what they were.
      _emitMode(blocks, choice, refused: mode);
    } else {
      _emitMode(blocks, LooperModeChoice(mode, resolving: block));
    }
  }

  Map<LooperMode, LooperModeBlock> _measure() => {
    for (final mode in LooperMode.values) mode: _settings.looperModeBlock(mode),
  };

  void _emitMode(
    Map<LooperMode, LooperModeBlock> blocks,
    LooperModeChoice? choice, {
    LooperModeSwitched? switched,
    LooperMode? refused,
  }) => emit(
    state.withLooperMode(
      blocks: blocks,
      choice: choice,
      switched: switched,
      refusal: refused == null
          ? null
          : LooperModeRefusal(
              serial: (state.modeRefusal?.serial ?? 0) + 1,
              mode: refused,
              gate: blocks[refused]?.gate ?? LooperModeGate.open,
            ),
    ),
  );

  /// Switches to [mode] and says what it came to: the result with the
  /// [block] cleared for it, or a refusal when the engine turns the switch
  /// down after the gate passed it. No audio is trimmed or stretched to make
  /// a mode fit.
  Future<void> _switch(LooperMode mode, LooperModeBlock block) async {
    _switching = true;
    final RecordLengthOutcome outcome;
    try {
      outcome = await _settings.setLooperMode(mode);
    } finally {
      _switching = false;
    }
    if (isClosed) return;
    final blocks = _measure();
    // The player may have picked another card meanwhile: that panel stays.
    final other = state.modeChoice?.mode != mode ? state.modeChoice : null;
    if (outcome.isOk) {
      _emitMode(
        blocks,
        other,
        switched: LooperModeSwitched(mode: mode, block: block),
      );
    } else {
      _emitMode(
        blocks,
        other ?? (state.modeChoice == null ? null : LooperModeChoice(mode)),
        refused: outcome.status == RecordLengthStatus.superseded ? null : mode,
      );
    }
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
      state.withOptions(
        state.options,
        lengthAttempt: LengthEditAttempt(
          id: id,
          channel: channel,
          bars: bars,
          phase: LengthEditPhase.pending,
        ),
      ),
    );
    final outcome = channel == null
        ? await _settings.setDefaultLengthBars(bars ?? 0)
        : await _settings.setTrackRecordLength(channel: channel, bars: bars);
    if (isClosed || state.lengthAttempt?.id != id) return;
    if (lifetime != _settings.recordLengthLifetime ||
        outcome.status == RecordLengthStatus.superseded) {
      emit(state.withOptions(state.options, lengthAttempt: null));
      return;
    }
    emit(
      state.withOptions(
        state.options,
        lengthAttempt: LengthEditAttempt(
          id: id,
          channel: channel,
          bars: bars,
          phase: outcome.isOk
              ? LengthEditPhase.applied
              : LengthEditPhase.refused,
          capacityFailure: outcome.engineResult == EngineResult.capacity,
        ),
      ),
    );
  }

  @override
  Future<void> close() async {
    await _subscription.cancel();
    await super.close();
  }
}
