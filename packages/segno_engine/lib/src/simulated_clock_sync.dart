import 'package:segno_engine/src/audio_engine.dart';
import 'package:segno_engine/src/clock_sync.dart';

/// The engine's clock settings without a clock, shared by `MockAudioEngine`
/// and the test fakes: a request is applied at once and a selected source
/// reads as waiting. No pulse ever arrives.
mixin SimulatedClockSync implements ClockSync {
  /// What the snapshot reports for the clock. A test sets another state.
  ClockSyncSnapshot simulatedClock = ClockSyncSnapshot.initial;

  /// What [setClockSync] answers instead of applying the request, when set.
  EngineResult? clockSyncRefusal;

  /// Whether requests are answered. An engine whose audio device is away takes
  /// one and does not.
  bool clockSyncAnswers = true;

  /// The output attached to each slot.
  final Map<int, MidiOutputHandle> simulatedOutputs = {};

  /// What each slot was last told to send.
  final Map<int, ClockOutputConfig> simulatedOutputConfigs = {};

  @override
  RequestAdmission setClockSync(ClockSyncVector settings) {
    final refusal = clockSyncRefusal;
    if (refusal != null) return (result: refusal, request: 0);
    final receipt = simulatedClock.receipt + 1;
    if (!clockSyncAnswers) return (result: EngineResult.ok, request: receipt);
    simulatedClock = ClockSyncSnapshot(
      state: settings.sourcePort == null
          ? ClockState.internal
          : settings.sourcePort == simulatedClock.applied.sourcePort
          ? simulatedClock.state
          : ClockState.waiting,
      applied: settings,
      receipt: receipt,
    );
    return (result: EngineResult.ok, request: receipt);
  }

  @override
  EngineResult attachMidiOutput(MidiOutputHandle output, {required int slot}) {
    if (!_valid(slot)) return EngineResult.invalid;
    simulatedOutputs
      ..removeWhere((_, o) => o == output)
      ..[slot] = output;
    return EngineResult.ok;
  }

  @override
  EngineResult detachMidiOutput(int slot) {
    if (!_valid(slot)) return EngineResult.invalid;
    simulatedOutputs.remove(slot);
    return EngineResult.ok;
  }

  @override
  EngineResult setClockOutput(int slot, ClockOutputConfig config) {
    if (!_valid(slot) || config.offsetMs.abs() > kMaxClockOffsetMs) {
      return EngineResult.invalid;
    }
    simulatedOutputConfigs[slot] = config;
    return EngineResult.ok;
  }

  bool _valid(int slot) => slot >= 0 && slot < kMaxMidiOutputs;
}
