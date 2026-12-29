import 'dart:async';

import 'package:looper_repository/looper_repository.dart';
import 'package:meta/meta.dart';
import 'package:segno/control/binding/control_value_resolver.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/logging/log_sink.dart';

/// What the console keeps for one audio interface: its input trims, pans and
/// pairs, its output mix, and the outputs switched off.
typedef InterfaceSetup = ({
  InputSetup inputs,
  OutputSetup outputs,
  Set<int> disabledOutputs,
});

/// One atomic durable mix value, with exact rollback of the previous value.
abstract interface class MixSettingsPersistence {
  /// Reads what is saved for [device]; the defaults when nothing is.
  Future<InterfaceSetup> loadInterface(String device);

  /// Saves whether an output of [device] is on, apart from the mix value.
  Future<void> saveOutputEnabled(
    String device, {
    required int output,
    required bool enabled,
  });

  /// Reads the opaque previous durable value, including absence.
  Future<String?> read(String device);

  /// Atomically writes this candidate, preserving other devices' setups.
  Future<void> write(String device, MixSettingsSnapshot candidate);

  /// Atomically restores the exact value returned by [read].
  Future<void> restore(String device, String? checkpoint);
}

/// The complete outcome of one coalesced set of edits.
enum MixSettingsStatus {
  /// Storage and callback both accepted the controls.
  applied,

  /// Validation, admission or callback refused; durable rollback succeeded.
  rejected,

  /// Storage refused before audio changed.
  storageFailed,

  /// Session or device lifetime changed before completion.
  superseded,

  /// Durable rollback failed. Audio is stopped and recovery is required.
  recoveryRequired,
}

/// Carries failures to callers and the shared UI error stream.
class MixSettingsOutcome {
  /// Creates an outcome.
  const new(this.status, {this.engineResult, this.error});

  /// Transaction outcome, including persistence failures.
  final MixSettingsStatus status;

  /// Native refusal reason when available.
  final EngineResult? engineResult;

  /// Storage or recovery failure when available.
  final Object? error;

  /// Whether both owners accepted the candidate.
  bool get isOk => status == MixSettingsStatus.applied;
}

/// Session work cannot proceed until the failed durable rollback is retried.
class MixSettingsRecoveryException implements Exception {
  /// Creates the typed error consumed by session/app error handling.
  const new(this.outcome);

  /// The original failure that requires [MixSettingsCoordinator.recover].
  final MixSettingsOutcome outcome;

  @override
  String toString() => 'Mix settings recovery required: ${outcome.error}';
}

enum _Control {
  trackLevel,
  laneLevel,
  pan,
  trim,
  inputPan,
  pair,
  recordingInput,
  trackOutput,
  balance,
  monitor,
  outputLevel,
  outputMute,
  outputMono,
  outputBalance,
  reset,
  soloOn,
  soloOff,
  soloToggle,
  clearSolo,
  retire,
  wholePairs,
}

typedef _Target = (_Control, int, int);
typedef _Edit = MixSettingsSnapshot? Function(MixSettingsSnapshot);

/// Constant-size composition of saturated physical gain steps.
class _GainEdit {
  new(this.target, {this.absolute, this.pair = false, int direction = 0})
    : high = target.$1 == _Control.trackLevel ? 40 : 20 {
    if (direction != 0) step(direction);
  }

  final _Target target;
  final double? absolute;

  /// Whether a live input's level is also that of the other one of the pair
  /// it is in when this is applied.
  final bool pair;
  int net = 0;
  int low = 0;
  int high;
  int offLow = 0;
  late int offHigh = ceiling - 1;
  bool positive = false;
  bool negative = false;

  int get ceiling => target.$1 == _Control.trackLevel ? 40 : 20;

  void step(int direction) {
    net += direction;
    low = (low + direction).clamp(0, ceiling);
    high = (high + direction).clamp(0, ceiling);
    offLow = (offLow + direction).clamp(0, ceiling - 1);
    offHigh = (offHigh + direction).clamp(0, ceiling - 1);
    positive = positive || direction > 0;
    negative = negative || direction < 0;
    // A constant result no longer depends on the original gain. Bounding
    // net also keeps an arbitrarily long outward gesture constant-size.
    net = net.clamp(-ceiling, ceiling);
  }

  double base(MixSettingsSnapshot value) =>
      absolute ??
      (target.$1 == _Control.trackLevel
          ? value.trackLevels[target.$2] ?? 1
          : value.monitorLevels[target.$2] ?? 1);

  bool moves(MixSettingsSnapshot value) =>
      absolute != null ||
      (positive && base(value) + .05 <= ceiling / 20 + 1e-9) ||
      (negative && base(value) - .05 >= -1e-9);

  MixSettingsSnapshot call(MixSettingsSnapshot value) {
    if (!moves(value)) return value;
    final scaled = base(value) * 20;
    final grid = (scaled - scaled.round()).abs() < 1e-9;
    final integer = grid ? scaled.round() : scaled.floor();
    final fraction = grid ? 0.0 : scaled - integer;
    final gain =
        ((integer + net).clamp(grid ? low : offLow, grid ? high : offHigh) +
            fraction) /
        20;
    return target.$1 == _Control.trackLevel
        ? value.copyWith(trackLevels: {...value.trackLevels, target.$2: gain})
        : value.copyWith(
            monitorLevels: {
              ...value.monitorLevels,
              for (final input
                  in pair ? value.inputSetup.membersOf(target.$2) : [target.$2])
                input: gain,
            },
          );
  }
}

typedef _PendingEdit = ({_Edit apply, _GainEdit? gain, bool relative});

/// A controller value that waits for a Bounce. `claimed` when it lets go of a
/// value held since before the Bounce, which goes with what that replaces.
typedef _KeptValue = ({double value, double? low, bool claimed});

bool _sameMap<K, V>(Map<K, V> a, Map<K, V> b) =>
    a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

/// Whose the live input and output settings are.
@immutable
sealed class _LiveSetup {
  const new();
}

/// The setup of the interface [device]; the console's before the first one
/// opens. A stopped or lost interface keeps it.
class _OwnSetup extends _LiveSetup {
  const new(this.device);

  final String device;

  @override
  bool operator ==(Object other) =>
      other is _OwnSetup && other.device == device;

  @override
  int get hashCode => device.hashCode;
}

/// No interface's: one was being loaded, and it did not finish. [failure]
/// says why, in the engine lifetime and interface [failedIn]. A load that a
/// take keeps from linking or unlinking pairs waits for the inputs
/// [recording] instead.
class _NoSetup extends _LiveSetup {
  const new({this.failure, this.failedIn, this.recording = const {}});

  final MixSettingsOutcome? failure;
  final (int, String)? failedIn;
  final Set<int> recording;
}

/// Serializes live edits with durable storage and callback confirmation.
///
/// One active candidate and one latest edit per bounded control are retained.
/// All callers in a drain share its future, so a drag cannot accumulate event
/// waiters here. The final value remains queued until it is applied or refused
/// with an explicit outcome. Session replacement and boot-key synchronization
/// use [runExclusive] to share this same publication boundary.
class MixSettingsCoordinator {
  /// Connects the shared repository, atomic storage and device identity.
  new({
    required LooperRepository repository,
    required this._persistence,
    required this._device,
    required this._log,
  }) : _repository = repository {
    // What plays now is the setup of the interface that is already open.
    _setup = _OwnSetup(_device());
    _syncControllerTopology();
    _topologySub = repository.looperState.listen((state) {
      if (_owedReported && !_repository.mixRecoveryRequired) {
        _owedReported = false;
      }
      _syncControllerTopology();
      _followInterface();
      _followPairs(state);
    });
    _owedSub = repository.mixSettingsFailures.listen((_) => _reportOwed());
    repository.onMixAdopted = _adoptMix;
  }

  /// Counts the mixes a Bounce, its Undo or its Redo gave a track. A
  /// candidate built before one is stale: it holds what the Bounce replaced.
  int _adoptions = 0;

  /// The adoption storage holds; behind [_adoptions] until a write succeeds.
  int _savedAdoption = 0;

  void _adoptMix(int channel) {
    _adoptions++;
    // A control held on the track holds the level of what was replaced. Let
    // go, it would write that to the result.
    _syncControllerTopology();
    final replaced = {
      for (final target in _controllerTargets)
        if (switch (target) {
          TrackVolumeTarget(channel: final track) ||
          TrackPanTarget(channel: final track) ||
          LaneVolumeTarget(channel: final track) => track == channel,
          _ => false,
        })
          // Moved while the Bounce was on its way: that is for the result.
          if (_kept[target]?.claimed ?? true) target,
    };
    ++_topologyRevision;
    for (final target in replaced) {
      _targetRevisions[target] = _topologyRevision;
      _releasedValues.remove(target);
      _kept.remove(target);
    }
    onInvalidatedValues?.call(Set.unmodifiable(replaced));
    if (_closed) return;
    // An exclusive action owns storage until it ends.
    unawaited(
      _exclusiveCount == 0
          ? _startDrain()
          : _exclusiveTail.then((_) => _startDrain()),
    );
  }

  /// Saves the mix a Bounce left, so the next start brings back what plays.
  Future<MixSettingsOutcome> _saveAdoption() async {
    final adoption = _adoptions;
    final device = _device();
    if (device.isEmpty) return _applied;
    try {
      await _write(device, durableSnapshot);
      _savedAdoption = adoption;
      return _applied;
    } on Object catch (error) {
      return MixSettingsOutcome(MixSettingsStatus.storageFailed, error: error);
    }
  }

  late final StreamSubscription<EngineResult> _owedSub;
  final LogSink _log;

  /// Whether the current owed vector already has a notice. Cleared once the
  /// repository no longer owes one.
  bool _owedReported = false;

  /// A restart or reconnect replay that goes unconfirmed owes the vector with
  /// no edit of ours to report it; this surfaces it with the Retry notice.
  void _reportOwed() {
    if (_closed || _owedReported || !_repository.mixRecoveryRequired) return;
    _report(_owed);
  }

  final LooperRepository _repository;
  final MixSettingsPersistence _persistence;
  final String Function() _device;
  final _failures = StreamController<MixSettingsOutcome>.broadcast();
  final _pending = <_Target, _PendingEdit>{};

  /// Edits of the tracks a Bounce is on its way to, older than [_pending].
  /// They go in once it has ended ([_afterBounce]).
  final _waiting = <_Target, _PendingEdit>{};

  /// The controller values that wait for the same Bounce, newest only.
  final _kept = <MixValueTarget, _KeptValue>{};
  (int, int, String)? _keptIn;
  bool _watchingBounce = false;

  /// Whether what waited is going in now.
  bool _puttingIn = false;
  Future<MixSettingsOutcome>? _draining;
  Future<void> _exclusiveTail = Future<void>.value();
  int _exclusiveCount = 0;
  int? _queuedGeneration;
  String? _queuedDevice;
  bool _closed = false;
  MixSettingsOutcome? _recovery;

  /// Whose the live input and output settings are.
  late _LiveSetup _setup;

  /// The mix as it was when the live setup was last an interface's own.
  MixSettingsSnapshot? _left;

  /// Whether the live input and output settings are the open interface's own,
  /// or with none open, the last one's. Only then are they stored
  /// ([_write]), edited ([_ofInterface]) or saved in a session; the rest of
  /// the mix always is.
  bool get interfaceKnown => switch (_setup) {
    _OwnSetup(:final device) => _device().isEmpty || device == _device(),
    _NoSetup() => false,
  };

  /// Whether the open interface's own setup has yet to be loaded.
  bool get _interfaceDue => _device().isNotEmpty && !interfaceKnown;

  /// Whether to load the open interface's setup now: not while a mix is owed,
  /// which would refuse it ([recover] loads it), not during the take it waits
  /// for, and not again in an engine lifetime it failed in until something is
  /// edited ([_retryLoad]).
  bool get _loadDue =>
      _interfaceDue &&
      !recoveryRequired &&
      switch (_setup) {
        _NoSetup(:final failedIn?) =>
          _retry || failedIn != (_repository.mixGeneration, _device()),
        _NoSetup(:final recording) => !recording.any(
          _repository.sourceCapturing,
        ),
        _ => true,
      };

  /// Whether an edit asked for a load that failed to be tried again.
  bool _retry = false;

  void _retryLoad() => _retry = _setup is _NoSetup;

  /// The failed load already reported, which an edit it refuses does not
  /// report again.
  MixSettingsOutcome? _reportedLoad;

  /// What refuses an edit of an interface whose setup is not loaded.
  MixSettingsOutcome get _notLoaded => recoveryRequired
      ? _recovery ?? _owed
      : switch (_setup) {
          _NoSetup(:final failure?) => failure,
          _ => _superseded,
        };

  /// Whether [target] is part of an interface's setup. An instrument's pan is
  /// the console's.
  static bool _ofInterface(_Target target) => switch (target.$1) {
    _Control.inputPan => target.$2 < kInstrumentSourceBase,
    _Control.trim ||
    _Control.pair ||
    _Control.balance ||
    _Control.outputLevel ||
    _Control.outputMute ||
    _Control.outputMono ||
    _Control.outputBalance => true,
    _ => false,
  };

  /// Stores [candidate], with its input and output settings only when they
  /// are [device]'s own.
  Future<void> _write(String device, MixSettingsSnapshot candidate) =>
      _persistence.write(interfaceKnown ? device : '', candidate);

  /// Told when an interface's setup was loaded, with the mix as it was when
  /// the live setup was last an interface's own.
  void Function(MixSettingsSnapshot? left)? onInterfaceLoaded;

  /// Told that the empty `tracks` now record both sides of each pair in
  /// `inputs` they recorded one side of.
  void Function(List<int> tracks, InputSetup inputs)? onPairsFollowed;

  /// Says that a session put input and output settings live that are not
  /// stored for any interface: the next one that opens loads its own.
  void interfaceReplaced() {
    _setup = const _NoSetup();
    _left = null;
  }

  /// Loads the setup of an interface that opened while running. A running
  /// drain looks for one itself, and an exclusive action does as it ends.
  void _followInterface() {
    if (_closed || !_loadDue || _exclusiveCount > 0 || _draining != null) {
      return;
    }
    unawaited(_startDrain());
  }

  /// The empty tracks and the input setup [_followPairs] last looked at.
  (int, InputSetup)? _pairsFollowed;

  /// As [_pairsFollowed], of an edit that did not land, or not yet. One that
  /// was refused is tried again with the next edit.
  (int, InputSetup)? _pairsTried;

  /// The tracks that edit is for. It may land when one of them records.
  List<int> _pairsAsked = const [];

  /// The tracks that hold no take and are not about to record one.
  List<int> _emptyTracks(LooperState state) => [
    for (final track in state.tracks)
      if (track.state == TrackState.empty &&
          !_repository.recordingInputsLocked(track.channel))
        track.channel,
  ];

  /// Has an empty track that records one side of a pair record both: a track
  /// whose take kept it on one side was cleared, or an interface brought the
  /// pair back.
  void _followPairs(LooperState state) {
    final inputs = state.inputSetup;
    if (_closed || inputs.pairs.isEmpty) return;
    final empty = _emptyTracks(state);
    final looked = (empty.fold(0, (mask, c) => mask | 1 << c), inputs);
    if (looked == _pairsFollowed) return;
    if (!acceptingEdits || !settled || _interfaceDue || _device().isEmpty) {
      return;
    }
    final live = _repository.mixSettingsSnapshot;
    if (live.withWholePairs(empty) == live) {
      _pairsFollowed = looked;
      _tellPairs({...empty, ..._pairsAsked});
      _pairsAsked = const [];
      return;
    }
    if (looked == _pairsTried) return;
    _pairsTried = looked;
    _pairsAsked = empty;
    unawaited(
      _submit(
        (_Control.wholePairs, 0, 0),
        (value) => value.withWholePairs(_emptyTracks(_repository.state)),
      ).then((_) => _tellPairs(empty)),
    );
  }

  /// Tells which of [tracks] record both sides of each pair by now.
  void _tellPairs(Iterable<int> tracks) {
    final live = _repository.mixSettingsSnapshot;
    onPairsFollowed?.call([
      for (final track in tracks)
        if (live.withWholePairs([track]) == live) track,
    ], live.inputSetup);
  }

  /// Replaces the live input and output settings with what is saved for the
  /// open interface, or with the defaults when nothing is. Does nothing when
  /// they are that interface's already.
  ///
  /// Start-up calls this inside [runExclusive]. Everything else goes through
  /// it on its own: every edit and every exclusive action loads first.
  Future<MixSettingsOutcome> loadInterface() async {
    if (!_interfaceDue) return _applied;
    if (recoveryRequired) return _recovery ?? _owed;
    final lifetime = (_repository.mixGeneration, _device());
    if (_setup is _OwnSetup) _left = durableSnapshot;
    _retry = false;
    // From here the live setup may be either interface's, or an owed one.
    _setup = const _NoSetup();
    final (result, recording) = await _loadInterface(lifetime.$1, lifetime.$2);
    _setup = result.isOk
        ? _OwnSetup(lifetime.$2)
        : result.status == MixSettingsStatus.recoveryRequired
        ? const _NoSetup()
        : recording.isNotEmpty
        ? _NoSetup(failure: result, recording: recording)
        : _NoSetup(failure: result, failedIn: lifetime);
    _pairsTried = null;
    if (result.isOk) onInterfaceLoaded?.call(_left);
    return result;
  }

  /// The outcome, and the inputs of the take the load has to wait for.
  Future<(MixSettingsOutcome, Set<int>)> _loadInterface(
    int generation,
    String device,
  ) async {
    final InterfaceSetup saved;
    try {
      saved = await _persistence.loadInterface(device);
    } on Object catch (error) {
      return (
        MixSettingsOutcome(MixSettingsStatus.storageFailed, error: error),
        const <int>{},
      );
    }
    // The start's own replay may still be on its way.
    if (!_repository.mixSettingsSettled) await _repository.settleMixSettings();
    if (!_current(generation, device)) return (_superseded, const <int>{});
    final live = _repository.mixSettingsSnapshot;
    final before = live.inputSetup.pairs.keys.toSet();
    final after = saved.inputs.pairs.keys.toSet();
    final recording = {
      for (final left in before.union(after))
        if (before.contains(left) != after.contains(left))
          for (final input in [left, left + 1])
            if (_repository.sourceCapturing(input)) input,
    };
    if (recording.isNotEmpty) return (_waitsForTake, recording);
    final admitted = _repository.applyMixSettings(
      live
          .copyWith(
            inputSetup: saved.inputs.withInstrumentPansOf(live.inputSetup),
            outputSetup: saved.outputs,
          )
          .withPairLevels(after),
      restoring: true,
    );
    final settled = admitted.isOk
        ? await _repository.settleMixSettings()
        : admitted;
    if (!_current(generation, device)) return (_superseded, const <int>{});
    if (!settled.isOk) {
      return (
        MixSettingsOutcome(
          _repository.mixRecoveryRequired
              ? MixSettingsStatus.recoveryRequired
              : MixSettingsStatus.rejected,
          engineResult: settled,
        ),
        const <int>{},
      );
    }
    _repository.hearAsPairs(after);
    for (var output = 0; output < kMaxOutputs; output++) {
      final enabled = !saved.disabledOutputs.contains(output);
      if (_repository.outputEnabled(output) == enabled) continue;
      _repository.setOutputEnabled(output: output, enabled: enabled);
    }
    return (_applied, const <int>{});
  }

  /// Switches an output of the open interface on or off and saves it for that
  /// interface, once its own setup is loaded.
  Future<MixSettingsOutcome> setOutputEnabled({
    required int output,
    required bool enabled,
  }) async {
    final generation = _repository.mixGeneration;
    final device = _device();
    if (_interfaceDue) {
      _retryLoad();
      while (_exclusiveCount > 0) {
        await _exclusiveTail;
      }
      await _startDrain();
      if (!_current(generation, device)) return _report(_superseded);
      if (_interfaceDue) return _report(_notLoaded);
    }
    final result = _repository.setOutputEnabled(
      output: output,
      enabled: enabled,
    );
    if (device.isEmpty) return _applied;
    try {
      await _persistence.saveOutputEnabled(
        device,
        output: output,
        enabled: enabled,
      );
    } on Object catch (error) {
      return _report(
        MixSettingsOutcome(MixSettingsStatus.storageFailed, error: error),
      );
    }
    return result.isOk
        ? _applied
        : _report(
            MixSettingsOutcome(
              MixSettingsStatus.rejected,
              engineResult: result,
            ),
          );
  }

  /// Whether ordinary edits may enter the shared restore/publication boundary.
  bool get acceptingEdits =>
      !_closed && _exclusiveCount == 0 && _recovery == null;

  /// Completes when no exclusive work is left, so an edit [acceptingEdits]
  /// refused can be tried again: controller values, a session change or a
  /// restore. New work may start before the caller runs, so check again. Never
  /// await it inside [runExclusive]: that work would wait for itself.
  Future<void> get exclusiveSettled async {
    while (_exclusiveCount > 0) {
      await _exclusiveTail;
    }
  }

  /// Whether the last durable rollback, or an owed mix receipt, still needs
  /// explicit recovery.
  bool get recoveryRequired =>
      _recovery != null || _repository.mixRecoveryRequired;

  /// Whether every edit has landed: none is on its way, waits for a Bounce or
  /// needs recovery, so [durableSnapshot] is the mix the player set, its
  /// input and output settings only when [interfaceKnown].
  bool get settled =>
      _repository.mixSettingsSettled &&
      !recoveryRequired &&
      _pending.isEmpty &&
      _draining == null &&
      !_waitsForBounce &&
      !_puttingIn &&
      _savedAdoption == _adoptions;

  /// Whether audio was stopped because a durable rollback failed. An owed
  /// mix receipt keeps audio running.
  bool get stoppedForRecovery => _recovery != null;
  (String, String?)? _recoveryCheckpoint;

  /// Accepted ordinary intent, in the same normalized domain as assignments.
  void Function(Map<MixValueTarget, double> values)? onOrdinaryValues;

  final _releasedValues = <MixValueTarget, double>{};
  late final StreamSubscription<LooperState> _topologySub;
  Object? _controllerLifetime;
  Set<MixValueTarget> _controllerTargets = {};
  int _topologyRevision = 0;
  final _targetRevisions = <MixValueTarget, int>{};

  /// Retires claims when their concrete owner disappears or is replaced.
  void Function(Set<MixValueTarget> targets)? onInvalidatedValues;

  /// Capture before any controller queue, then compare again at admission.
  Map<MixValueTarget, int> controllerOrigins(Iterable<MixValueTarget> targets) {
    _syncControllerTopology();
    return {
      for (final target in targets) target: _targetRevisions[target] ?? 0,
    };
  }

  /// Unrelated topology changes do not cancel work for surviving owners.
  bool controllerOriginsCurrent(Map<MixValueTarget, int> origins) {
    _syncControllerTopology();
    return origins.entries.every(
      (entry) => (_targetRevisions[entry.key] ?? 0) == entry.value,
    );
  }

  void _syncControllerTopology() {
    final lifetime = (
      _repository.mixGeneration,
      _repository.sessionRevision,
      _device(),
    );
    final targets = _repository.availableMixValueTargets().toSet();
    final replaced = lifetime != _controllerLifetime;
    final removed = replaced
        ? _controllerTargets
        : _controllerTargets.difference(targets);
    if (replaced ||
        removed.isNotEmpty ||
        targets.difference(_controllerTargets).isNotEmpty) {
      ++_topologyRevision;
    }
    for (final target in {
      ...removed,
      ...targets.difference(_controllerTargets),
    }) {
      _targetRevisions[target] = _topologyRevision;
    }
    _controllerLifetime = lifetime;
    _controllerTargets = targets;
    if (removed.isEmpty) return;
    _releasedValues.removeWhere((target, _) => removed.contains(target));
    onInvalidatedValues?.call(Set.unmodifiable(removed));
  }

  /// The settled mix as saved while a controller momentary value is held.
  MixSettingsSnapshot get durableSnapshot {
    _syncControllerTopology();
    return _projectReleased(_repository.mixSettingsSnapshot, _releasedValues);
  }

  MixSettingsSnapshot _projectReleased(
    MixSettingsSnapshot snapshot,
    Map<MixValueTarget, double> released,
  ) {
    var projected = snapshot;
    for (final entry in released.entries) {
      projected = _withValue(projected, entry.key, entry.value);
    }
    return projected;
  }

  /// Writes through the existing mix owner, saving the authored Released value
  /// for a held controller. A refused press never publishes a projection.
  Future<MixSettingsOutcome> setControllerValues(
    Map<MixValueTarget, double> values, {
    Map<MixValueTarget, double> releasedValues = const {},
  }) {
    final generation = _repository.mixGeneration;
    final session = _repository.sessionRevision;
    final device = _device();
    final origins = controllerOrigins(values.keys);
    final normalized = Map<MixValueTarget, double>.unmodifiable(values);
    final lows = Map<MixValueTarget, double>.unmodifiable(releasedValues);
    _retryLoad();
    return _exclusive(waitForBounce: false, () async {
      if (_closed ||
          !controllerOriginsCurrent(origins) ||
          !_current(generation, device) ||
          session != _repository.sessionRevision) {
        return const MixSettingsOutcome(MixSettingsStatus.superseded);
      }
      final present = _repository.availableMixValueTargets();
      if (normalized.isEmpty ||
          normalized.entries.any(
            (entry) => !entry.value.isFinite || !present.contains(entry.key),
          ) ||
          lows.entries.any(
            (entry) =>
                !entry.value.isFinite || !normalized.containsKey(entry.key),
          )) {
        return await _reject();
      }
      return _report(
        await _writeControllers(
          normalized,
          lows,
          generation,
          device,
          current: () => controllerOriginsCurrent(origins),
        ),
      );
    });
  }

  /// Writes [values] inside the exclusive boundary. The ones on a track a
  /// Bounce is on its way to are kept for when it has ended.
  Future<MixSettingsOutcome> _writeControllers(
    Map<MixValueTarget, double> values,
    Map<MixValueTarget, double> lows,
    int generation,
    String device, {
    required bool Function() current,
  }) async {
    if (_interfaceDue &&
        values.keys.any(
          (target) => switch (target) {
            InputPanTarget() ||
            PairBalanceTarget() ||
            OutputLevelTarget() ||
            OutputBalanceTarget() => true,
            _ => false,
          },
        )) {
      return _notLoaded;
    }
    MixSettingsOutcome result;
    do {
      if (!current()) {
        return const MixSettingsOutcome(MixSettingsStatus.superseded);
      }
      final durable = durableSnapshot;
      final released = Map<MixValueTarget, double>.of(_releasedValues);
      var candidate = _repository.mixSettingsSnapshot;
      var writes = false;
      for (final MapEntry(key: target, :value) in values.entries) {
        final low = lows[target]?.clamp(0.0, 1.0);
        final next = _withValue(candidate, target, value);
        if (_repository.mixWaitsForBounce(next)) {
          _kept[target] = (
            value: value,
            low: low,
            claimed:
                low == null &&
                (_kept[target]?.claimed ?? _releasedValues.containsKey(target)),
          );
          _keptIn = (generation, _repository.sessionRevision, device);
          _watchBounce();
          continue;
        }
        _kept.remove(target);
        released.remove(target);
        if (low != null) released[target] = low;
        candidate = next;
        writes = true;
      }
      result = writes
          ? await _commit(
              candidate,
              generation,
              device,
              releasedProjection: released,
              priorDurable: durable,
            )
          : _applied;
    } while (identical(result, _stale));
    return result;
  }

  /// Where a controller left [target] while a Bounce is on its way to its
  /// track, normalized; null when nothing waits.
  double? waitingValue(MixValueTarget target) => _kept[target]?.value;

  bool get _waitsForBounce => _waiting.isNotEmpty || _kept.isNotEmpty;

  /// Puts what waits for a Bounce in once it has ended.
  void _watchBounce() {
    if (_watchingBounce) return;
    _watchingBounce = true;
    unawaited(
      _repository.settleBounce().then((_) async {
        _watchingBounce = false;
        if (_closed || !_waitsForBounce) return;
        _puttingIn = true;
        await _exclusive(
          _afterBounce,
          recovery: true,
          waitForBounce: false,
        ).whenComplete(() => _puttingIn = false);
      }),
    );
  }

  /// Applies what waited, inside the exclusive boundary. What the next Bounce
  /// is already on its way to waits again.
  Future<void> _afterBounce() async {
    if (_waiting.isNotEmpty) {
      _requeueWaiting();
      await _startDrain();
    }
    if (_kept.isEmpty) return;
    final kept = Map.of(_kept);
    final (generation, session, device) = _keptIn!;
    _kept.clear();
    if (_recovery != null) return;
    // A Bounce leaves one lane: a lane that is gone has no level to set.
    final present = _repository.availableMixValueTargets();
    kept.removeWhere((target, _) => !present.contains(target));
    if (kept.isEmpty) return;
    _report(
      await _writeControllers(
        {for (final e in kept.entries) e.key: e.value.value},
        {for (final e in kept.entries) e.key: ?e.value.low},
        generation,
        device,
        current: () =>
            _current(generation, device) &&
            session == _repository.sessionRevision,
      ),
    );
  }

  /// Puts the waiting edits back in front of [_pending], each control's newer
  /// edit building on its older one as when it was submitted.
  void _requeueWaiting() {
    if (_waiting.isEmpty) return;
    final newer = Map.of(_pending);
    _pending
      ..clear()
      ..addAll(_waiting);
    _waiting.clear();
    for (final MapEntry(key: target, value: edit) in newer.entries) {
      _enqueue(target, edit.apply, gain: edit.gain, relative: edit.relative);
    }
  }

  /// Whether [edit], which makes [next] of [value], has to wait: for the
  /// Bounce, or behind an edit that waits and would undo it.
  bool _waitsItsTurn(
    _PendingEdit edit,
    MixSettingsSnapshot value,
    MixSettingsSnapshot? next,
  ) {
    if (next == null) return false;
    if (_repository.mixWaitsForBounce(next)) return true;
    if (_waiting.isEmpty) return false;
    MixSettingsSnapshot late(MixSettingsSnapshot from) => _waiting.values.fold(
      from,
      (value, waiting) => waiting.apply(value) ?? value,
    );
    return late(next) != edit.apply(late(value));
  }

  MixSettingsSnapshot _withValue(
    MixSettingsSnapshot snapshot,
    MixValueTarget target,
    double normalized,
  ) {
    final value = target.toDomain(normalized);
    // An instrument's level or pan writes the slot that holds it now; a
    // removed instrument's writes nothing (#1197, D7).
    final resolved = _repository.resolveMixTarget(target);
    if (resolved == null) return snapshot;
    return switch (resolved) {
      TrackVolumeTarget(:final channel) => snapshot.copyWith(
        trackLevels: {...snapshot.trackLevels, channel: value},
      ),
      LaneVolumeTarget(:final channel, :final lane) => snapshot.copyWith(
        laneLevels: {...snapshot.laneLevels, (channel, lane): value},
      ),
      MonitorVolumeTarget(:final input) => snapshot.copyWith(
        monitorLevels: {...snapshot.monitorLevels, input: value},
      ),
      TrackPanTarget(:final channel) => snapshot.copyWith(
        trackPans: {...snapshot.trackPans, channel: value},
      ),
      InputPanTarget(:final input) => snapshot.copyWith(
        inputSetup: snapshot.inputSetup.withPan(input, value),
      ),
      PairBalanceTarget(:final input) => snapshot.copyWith(
        inputSetup: snapshot.inputSetup.withBalance(input, value),
      ),
      OutputLevelTarget(:final bus) => snapshot.copyWith(
        outputSetup: snapshot.outputSetup.withBus(
          bus,
          snapshot.outputSetup.of(bus).copyWith(level: value),
        ),
      ),
      OutputBalanceTarget(:final bus) => snapshot.copyWith(
        outputSetup: snapshot.outputSetup.withBus(
          bus,
          snapshot.outputSetup.of(bus).copyWith(balance: value),
        ),
      ),
      InstrumentLevelTarget() || InstrumentPanTarget() => snapshot,
    };
  }

  /// A removed instrument's control reads as the bottom of its travel: it
  /// has no value, and nothing writes it.
  double _readValue(MixSettingsSnapshot snapshot, MixValueTarget target) =>
      switch (_repository.resolveMixTarget(target)) {
        final resolved? => mixValueIn(snapshot, resolved) ?? 0,
        null => 0,
      };

  Set<MixValueTarget> _ordinaryTargets(List<_Target> targets) => {
    for (final target in targets)
      ...switch (target.$1) {
        _Control.trackLevel => {TrackVolumeTarget(target.$2)},
        _Control.laneLevel => {LaneVolumeTarget(target.$2, target.$3)},
        _Control.monitor => {
          ?_sourceTarget(
            target.$2,
            MonitorVolumeTarget.new,
            InstrumentLevelTarget.new,
          ),
        },
        _Control.pan => {TrackPanTarget(target.$2)},
        _Control.inputPan => {
          ?_sourceTarget(
            target.$2,
            InputPanTarget.new,
            InstrumentPanTarget.new,
          ),
        },
        _Control.balance => {PairBalanceTarget(target.$2)},
        _Control.outputLevel => {OutputLevelTarget(target.$2)},
        _Control.outputBalance => {OutputBalanceTarget(target.$2)},
        _Control.reset => {
          for (final track in _repository.state.tracks) ...{
            TrackVolumeTarget(track.channel),
            TrackPanTarget(track.channel),
          },
        },
        _ => <MixValueTarget>{},
      },
  };

  /// The binding target an ordinary edit of [source] moves: a device
  /// channel's own, or the target of the instrument its slot holds (#1197,
  /// D7), so a controller bound to the instrument picks the edit up.
  MixValueTarget? _sourceTarget(
    int source,
    MixValueTarget Function(int source) device,
    MixValueTarget Function(String instrument) instrument,
  ) {
    if (source < kInstrumentSourceBase) return device(source);
    for (final live in _repository.state.liveSources) {
      if (live.source == source) {
        if (live.instrument case final id?) return instrument(id);
      }
    }
    return null;
  }

  static const _applied = MixSettingsOutcome(MixSettingsStatus.applied);
  static const _superseded = MixSettingsOutcome(MixSettingsStatus.superseded);

  /// The engine has not confirmed the last mix.
  static const _owed = MixSettingsOutcome(
    MixSettingsStatus.recoveryRequired,
    engineResult: EngineResult.notReady,
  );

  /// The interface's setup changes a pair a take is recording.
  static const _waitsForTake = MixSettingsOutcome(
    MixSettingsStatus.rejected,
    engineResult: EngineResult.notReady,
  );

  /// A Bounce changed the mix after the candidate was built from it, or is on
  /// its way to: nothing was applied, and the edit is built again.
  static const _stale = MixSettingsOutcome(
    MixSettingsStatus.superseded,
    engineResult: EngineResult.tracksChanged,
  );

  /// Shared user-visible failures, including failed durable rollback.
  Stream<MixSettingsOutcome> get failures => _failures.stream;

  MixSettingsOutcome _report(MixSettingsOutcome result) {
    if (result.status == MixSettingsStatus.recoveryRequired &&
        _repository.mixRecoveryRequired) {
      _owedReported = true;
    }
    if (!result.isOk &&
        !_failures.isClosed &&
        !identical(result, _reportedLoad)) {
      _failures.add(result);
    }
    return result;
  }

  Future<MixSettingsOutcome> _reject() => Future.syncValue(
    _report(
      const MixSettingsOutcome(
        MixSettingsStatus.rejected,
        engineResult: EngineResult.invalid,
      ),
    ),
  );

  Future<MixSettingsOutcome> _submit(
    _Target target,
    _Edit edit, {
    bool drain = true,
    _GainEdit? gain,
    bool relative = false,
  }) {
    final _ = durableSnapshot;
    if (_recovery case final recovery?) return Future.syncValue(recovery);
    if (!acceptingEdits) {
      return Future.syncValue(
        _report(const MixSettingsOutcome(MixSettingsStatus.superseded)),
      );
    }
    final generation = _repository.mixGeneration;
    final device = _device();
    if (_queuedGeneration != generation || _queuedDevice != device) {
      _pending.clear();
      _waiting.clear();
      _queuedGeneration = generation;
      _queuedDevice = device;
    }
    _retryLoad();
    if (target.$1 != _Control.wholePairs) _pairsTried = null;
    _requeueWaiting();
    // The newest of a controller and an ordinary edit counts.
    if (_kept.isNotEmpty) _ordinaryTargets([target]).forEach(_kept.remove);
    if (!_enqueue(target, edit, gain: gain, relative: relative)) {
      // Two unsubmitted presses cancel, without retaining a closure chain.
      return _draining ?? Future.syncValue(_applied);
    }
    return drain ? _startDrain() : Future.syncValue(_applied);
  }

  /// Adds one edit to [_pending]. False when it cancelled the one there.
  bool _enqueue(
    _Target target,
    _Edit edit, {
    required _GainEdit? gain,
    required bool relative,
  }) {
    if (target.$1 == _Control.reset) {
      _pending.removeWhere((key, _) => key.$1 == _Control.trackLevel);
    }
    var queuedGain = gain;
    if (queuedGain != null && queuedGain.absolute == null) {
      final previous = _pending[target]?.gain;
      if (previous != null) {
        previous.step(queuedGain.net);
        queuedGain = previous;
      }
    }
    var queuedTarget = target;
    var queuedEdit = edit;
    // A relative step builds on one still queued for the same control, so
    // each step counts.
    if (relative) {
      if (_pending[target]?.apply case final previous?) {
        queuedEdit = (value) {
          final stepped = previous(value) ?? value;
          return edit(stepped) ?? stepped;
        };
      }
    }
    if (target.$1 == _Control.clearSolo) {
      _pending.removeWhere((key, _) => _soloControl(key.$1));
    } else if (_soloControl(target.$1)) {
      final previous = _pending.keys
          .where((key) => key.$2 == target.$2 && _soloControl(key.$1))
          .firstOrNull;
      if (previous != null) _pending.remove(previous);
      if (target.$1 == _Control.soloToggle) {
        if (previous?.$1 == _Control.soloToggle) {
          return false;
        }
        final control = switch (previous?.$1) {
          _Control.soloOn => _Control.soloOff,
          _Control.soloOff => _Control.soloOn,
          _ => _Control.soloToggle,
        };
        queuedTarget = (control, target.$2, 0);
        queuedEdit = _soloEdit(control, target.$2);
      }
    }
    // Reinsertion preserves the ordering of overlapping controls (Reset then
    // fader, or a track fader then its lane fader) without retaining old moves.
    _pending
      ..remove(queuedTarget)
      ..[queuedTarget] = (
        apply: queuedGain?.call ?? queuedEdit,
        gain: queuedGain,
        relative: relative,
      );
    return true;
  }

  Future<MixSettingsOutcome> _startDrain() {
    if (_draining case final draining?) return draining;
    _drainOpen = true;
    final draining = _drain();
    if (_drainOpen) _draining = draining;
    return draining;
  }

  /// Whether the drain still takes edits. It closes as its loop ends, so an
  /// edit made right then starts the next one instead of joining this one.
  bool _drainOpen = false;

  bool _current(int generation, String device) =>
      generation == _repository.mixGeneration && device == _device();

  Future<MixSettingsOutcome> _drain() async {
    try {
      var outcome = _applied;
      // One try each: a write that failed is tried again by the next edit or
      // [flush].
      var tried = 0;
      bool saves() => _savedAdoption != _adoptions && tried != _adoptions;
      bool loads() => (!_closed || _pending.isNotEmpty) && _loadDue;
      while (loads() || _pending.isNotEmpty || saves()) {
        // First, and again whenever another interface opens meanwhile.
        if (loads()) {
          final again = switch (_setup) {
            _NoSetup(:final failedIn?) =>
              failedIn == (_repository.mixGeneration, _device()),
            _ => false,
          };
          final loaded = await loadInterface();
          // Another interface opened: the next turn loads that one. One that
          // waits for a take has not failed, and one that failed before is
          // reported again only by an edit it refuses.
          if (!loaded.isOk &&
              loaded.status != MixSettingsStatus.superseded &&
              !identical(loaded, _waitsForTake) &&
              !again) {
            _report(loaded);
            _reportedLoad = loaded;
          }
          continue;
        }
        if (saves()) {
          tried = _adoptions;
          final saved = _report(await _saveAdoption());
          if (!saved.isOk) outcome = saved;
          continue;
        }
        _requeueWaiting();
        // An edit of a setup that is not loaded would be one of whatever
        // plays. The others go on.
        if (_interfaceDue && _pending.keys.any(_ofInterface)) {
          _pending.removeWhere((target, _) => _ofInterface(target));
          outcome = _report(_notLoaded);
          continue;
        }
        // Temporary audibility never joins a durable write that can fail.
        // Keep each contiguous group ordered within this publication owner.
        final temporary = _temporaryControl(_pending.keys.first.$1);
        final targets = _pending.keys
            .takeWhile((key) => _temporaryControl(key.$1) == temporary)
            .toList();
        final edits = [for (final target in targets) _pending.remove(target)!];
        final generation = _queuedGeneration!;
        final device = _queuedDevice!;
        MixSettingsOutcome result;
        MixSettingsSnapshot? panRequest;
        var ordinary = <MixValueTarget>{};
        do {
          final settled = _repository.mixSettingsSettled
              ? EngineResult.ok
              : await _repository.settleMixSettings();
          if (!_current(generation, device)) {
            result = const MixSettingsOutcome(MixSettingsStatus.superseded);
          } else if (!settled.isOk) {
            result = MixSettingsOutcome(
              MixSettingsStatus.rejected,
              engineResult: settled,
            );
          } else {
            MixSettingsSnapshot? candidate = _repository.mixSettingsSnapshot;
            final ordinaryEdits = <_Target>[];
            for (var index = 0; index < edits.length;) {
              final edit = edits[index];
              final next = edit.apply(candidate!);
              if (_waitsItsTurn(edit, candidate, next)) {
                _waiting[targets.removeAt(index)] = edits.removeAt(index);
                _watchBounce();
                continue;
              }
              if (edit.gain?.moves(candidate) ?? true) {
                ordinaryEdits.add(targets[index]);
              }
              candidate = next;
              if (candidate == null) break;
              index++;
            }
            if (candidate != null) {
              panRequest = candidate;
              ordinary = _ordinaryTargets(ordinaryEdits);
            }
            result = candidate == null
                ? const MixSettingsOutcome(
                    MixSettingsStatus.rejected,
                    engineResult: EngineResult.invalid,
                  )
                : ordinaryEdits.isEmpty
                ? _applied
                : await _commit(
                    candidate,
                    generation,
                    device,
                    releasedProjection: {..._releasedValues}
                      ..removeWhere((target, _) => ordinary.contains(target)),
                  );
          }
        } while (identical(result, _stale));
        if (result.isOk) {
          final confirmed = _repository.mixSettingsSnapshot;
          _syncControllerTopology();
          if (ordinary.isNotEmpty) {
            onOrdinaryValues?.call({
              for (final target in ordinary)
                target: _readValue(confirmed, target),
            });
          }
        }
        final panTargets = targets
            .where(
              (target) =>
                  target.$1 == _Control.pan || target.$1 == _Control.inputPan,
            )
            .toList(growable: false);
        if (panTargets.isNotEmpty) {
          _logPanDiagnostic(panTargets, result, requested: panRequest);
        }
        _report(result);
        if (!result.isOk) outcome = result;
        if (_recovery != null) _pending.clear();
      }
      return outcome;
    } finally {
      _drainOpen = false;
      _draining = null;
      // An edit in the way of it is done, and the state may not change again.
      scheduleMicrotask(() {
        if (!_closed) _followPairs(_repository.state);
      });
    }
  }

  void _logPanDiagnostic(
    List<_Target> targets,
    MixSettingsOutcome outcome, {
    required MixSettingsSnapshot? requested,
  }) {
    final confirmed = _repository.mixSettingsSnapshot;
    final state = outcome.isOk ? _repository.state : null;
    // Levels are published apart from the state (#1301).
    final levels = outcome.isOk ? _repository.meters : null;
    final trackPans = <int, Object?>{};
    final inputPans = <int, Object?>{};
    for (final target in targets) {
      final index = target.$2;
      if (target.$1 == _Control.pan) {
        final tracks =
            state?.tracks.where((track) => track.channel == index).toList() ??
            const [];
        final track = tracks.isEmpty ? null : tracks.first;
        trackPans[index] = {
          'requested': requested?.trackPans[index],
          'confirmed': confirmed.trackPans[index],
          'trackPeaks': (
            left: levels?.track(index).peakL,
            right: levels?.track(index).peakR,
          ),
          'effectiveLanePans': track?.lanes
              .map((lane) => lane.pan)
              .toList(growable: false),
        };
      } else if (target.$1 == _Control.inputPan) {
        inputPans[index] = {
          'requested': requested?.inputSetup.panOf(index),
          'confirmed': confirmed.inputSetup.panOf(index),
          'monitorPeak': levels?.monitorPeak(index),
        };
      }
    }
    _log.info(
      'PAN_DIAG outcome=${outcome.status.name} '
      'engine=${outcome.engineResult?.name ?? 'none'} '
      'trackPans=$trackPans inputPans=$inputPans '
      'outputChannels=${state?.status.outputChannels} '
      'outputBusCount=${state?.outputBusCount} '
      'sampleRate=${state?.status.sampleRate} '
      'outputBus0=${state?.outputSetup.of(0)} '
      'monitorPeaks=${levels?.monitorPeaks} '
      'outputPeaks=${levels?.outputPeaks}',
    );
  }

  Future<MixSettingsOutcome> _commit(
    MixSettingsSnapshot candidate,
    int generation,
    String device, {
    Map<MixValueTarget, double>? releasedProjection,
    MixSettingsSnapshot? priorDurable,
  }) async {
    // Storage holds the owed vector, which Retry and the next start land. A
    // new candidate written now would leave storage and the engine apart, so
    // it is refused, as the owners refuse writes while a value is owed.
    if (_repository.mixRecoveryRequired) return _owed;
    final durableCurrent = priorDurable ?? durableSnapshot;
    final nextReleased =
        Map<MixValueTarget, double>.of(releasedProjection ?? _releasedValues)
          ..removeWhere(
            (target, _) => switch (target) {
              PairBalanceTarget(:final input) =>
                !candidate.inputSetup.pairs.containsKey(input),
              InputPanTarget(:final input) =>
                candidate.inputSetup.pairOf(input) != null,
              LaneVolumeTarget(:final channel, :final lane) =>
                lane >= (candidate.laneCounts[channel] ?? 1),
              _ => false,
            },
          );
    final durableCandidate = _projectReleased(candidate, nextReleased);
    final current = _repository.mixSettingsSnapshot;
    if (device.isEmpty &&
        (candidate.inputSetup != current.inputSetup ||
            candidate.outputSetup != current.outputSetup ||
            !_sameMap(candidate.laneInputs, current.laneInputs) ||
            !_sameMap(candidate.laneOutputs, current.laneOutputs) ||
            !_sameMap(candidate.laneCounts, current.laneCounts))) {
      return const MixSettingsOutcome(
        MixSettingsStatus.rejected,
        engineResult: EngineResult.notReady,
      );
    }
    final adoptions = _adoptions;
    final valid = _repository.validateMixSettings(candidate);
    if (!valid.isOk) {
      return MixSettingsOutcome(
        MixSettingsStatus.rejected,
        engineResult: valid,
      );
    }
    if (!_repository.inputPairsFit(candidate.inputSetup)) {
      return const MixSettingsOutcome(
        MixSettingsStatus.rejected,
        engineResult: EngineResult.capacity,
      );
    }
    final persistent =
        durableCandidate.copyWith(trackSolos: const {}) !=
        durableCurrent.copyWith(trackSolos: const {});
    String? checkpoint;
    if (persistent) {
      try {
        checkpoint = await _persistence.read(device);
      } on Object catch (error) {
        return MixSettingsOutcome(
          MixSettingsStatus.storageFailed,
          error: error,
        );
      }
      if (!_current(generation, device)) {
        return const MixSettingsOutcome(MixSettingsStatus.superseded);
      }
      // No audio or confirmed state changes before this atomic durable write.
      try {
        await _write(device, durableCandidate);
      } on Object catch (error) {
        return await _rollback(
          device,
          checkpoint,
          MixSettingsOutcome(MixSettingsStatus.storageFailed, error: error),
        );
      }
    }
    if (!_repository.mixSettingsSettled) {
      await _repository.settleMixSettings();
    }
    if (!_current(generation, device)) {
      const superseded = MixSettingsOutcome(MixSettingsStatus.superseded);
      return persistent
          ? await _rollback(device, checkpoint, superseded)
          : superseded;
    }
    // A Bounce landed, or set out for a track this edits, during the write.
    if (adoptions != _adoptions || _repository.mixWaitsForBounce(candidate)) {
      return persistent ? await _rollback(device, checkpoint, _stale) : _stale;
    }
    final admitted = _repository.applyMixSettings(candidate);
    final settled = admitted.isOk
        ? await _repository.settleMixSettings()
        : admitted;
    // A successful settlement means the repository published this candidate.
    // A stop or restart after that publication cannot undo it; rolling back
    // only storage would make the next startup replay a different mix.
    if (!settled.isOk && _repository.mixRecoveryRequired) {
      // Uncertain: the repository owes this candidate, so storage keeps it;
      // Retry or the next start lands it. Audio keeps running.
      _releasedValues
        ..clear()
        ..addAll(nextReleased);
      return MixSettingsOutcome(
        MixSettingsStatus.recoveryRequired,
        engineResult: settled,
      );
    }
    if (!settled.isOk) {
      final failure = MixSettingsOutcome(
        _current(generation, device)
            ? MixSettingsStatus.rejected
            : MixSettingsStatus.superseded,
        engineResult: settled,
      );
      return persistent
          ? await _rollback(device, checkpoint, failure)
          : failure;
    }
    final acceptedReleased = Map<MixValueTarget, double>.of(nextReleased);
    _releasedValues
      ..clear()
      ..addAll(acceptedReleased);
    if (persistent) _savedAdoption = adoptions;
    return _applied;
  }

  Future<MixSettingsOutcome> _rollback(
    String device,
    String? checkpoint,
    MixSettingsOutcome failure,
  ) async {
    try {
      await _persistence.restore(device, checkpoint);
      return failure;
    } on Object catch (error) {
      _repository
        ..blockStartForMixRecovery()
        ..stopEngine();
      _recoveryCheckpoint = (device, checkpoint);
      return _recovery = MixSettingsOutcome(
        MixSettingsStatus.recoveryRequired,
        engineResult: failure.engineResult,
        error: error,
      );
    }
  }

  /// Restores a session replacement's durable checkpoint while its caller
  /// holds [runExclusive]. Failed rollback shares the live controls' stopped
  /// recovery state, failure stream and [recover] retry action.
  Future<MixSettingsOutcome> rollbackExclusive({
    required String device,
    required String? checkpoint,
  }) async {
    if (_exclusiveCount == 0) {
      throw StateError('Mix rollback requires the exclusive boundary');
    }
    return _report(
      await _rollback(
        device,
        checkpoint,
        const MixSettingsOutcome(MixSettingsStatus.rejected),
      ),
    );
  }

  /// Waits for every currently queued final control value, and for the Bounce
  /// some of them wait for. Fails only while
  /// storage does not hold the value a start replays (a failed rollback): an
  /// owed vector or a refused edit leaves storage and the next start in
  /// agreement, as for every settings owner. An interface's setup that could
  /// not be loaded fails nothing here: [interfaceKnown] says so.
  Future<MixSettingsOutcome> flush() async {
    final result = await _flushEdits();
    // An exclusive action starts after them, and may ask from inside.
    if (Zone.current[this] != null) return result;
    if (!_waitsForBounce && !_puttingIn) return result;
    await _exclusive(() async {}, recovery: true);
    return _recovery ?? _applied;
  }

  Future<MixSettingsOutcome> _flushEdits() async {
    if (_draining case final draining?) await draining;
    // Closing leaves an interface that just opened as it is.
    if (_savedAdoption != _adoptions || (!_closed && _loadDue)) {
      await _startDrain();
    }
    return _recovery ?? _applied;
  }

  /// Orders session replacement, boot restore and key synchronization after
  /// pending edits. Controls are refused explicitly until the boundary exits.
  Future<T> runExclusive<T>(Future<T> Function() action) {
    return _exclusive(action);
  }

  Future<T> _exclusive<T>(
    Future<T> Function() action, {
    bool recovery = false,
    bool waitForBounce = true,
  }) {
    _exclusiveCount++;
    final result = _exclusiveTail.then((_) async {
      await _flushEdits();
      if (waitForBounce && _waitsForBounce) {
        await _repository.settleBounce();
        await _afterBounce();
      }
      if (!recovery && _recovery != null) {
        throw MixSettingsRecoveryException(_recovery!);
      }
      return await runZoned(action, zoneValues: {this: true});
    });
    void ended() {
      _exclusiveCount--;
      // It may have replaced the tracks' inputs.
      _pairsFollowed = _pairsTried = null;
      _followInterface();
    }

    _exclusiveTail = result.then<void>(
      (_) => ended(),
      onError: (Object _, StackTrace _) => ended(),
    );
    return result;
  }

  /// Retries the exact failed durable rollback. Audio stays stopped; app
  /// device controls may reopen it only after this reports success.
  Future<MixSettingsOutcome> recover() => _exclusive(() async {
    if (_repository.mixRecoveryRequired) {
      final admitted = _repository.recoverMixSettings();
      final settled = admitted.isOk
          ? await _repository.settleMixSettings()
          : admitted;
      if (!settled.isOk || _repository.mixRecoveryRequired) {
        return _report(
          MixSettingsOutcome(
            MixSettingsStatus.recoveryRequired,
            engineResult: settled,
          ),
        );
      }
    }
    final checkpoint = _recoveryCheckpoint;
    if (checkpoint == null) {
      // The interface's setup waited for this. The drain that follows loads
      // it and reports that on its own.
      _retryLoad();
      return _applied;
    }
    try {
      await _persistence.restore(checkpoint.$1, checkpoint.$2);
      _repository.clearMixRecoveryStartBlock();
      _recovery = null;
      _recoveryCheckpoint = null;
      return _applied;
    } on Object catch (error) {
      return _report(
        _recovery = MixSettingsOutcome(
          MixSettingsStatus.recoveryRequired,
          error: error,
        ),
      );
    }
  }, recovery: true);

  /// Flushes the accepted edits before releasing the failure stream.
  Future<void> close() async {
    _closed = true;
    await flush();
    await _exclusiveTail;
    if (_repository.onMixAdopted == _adoptMix) _repository.onMixAdopted = null;
    await _topologySub.cancel();
    await _owedSub.cancel();
    await _failures.close();
  }

  /// Sets a track's gain without changing its independent lane levels.
  Future<MixSettingsOutcome> setTrackVolume(double volume, {int channel = 0}) {
    if (!_track(channel) || !volume.isFinite) return _reject();
    final gain = _GainEdit((
      _Control.trackLevel,
      channel,
      0,
    ), absolute: volume.clamp(0.0, 2.0));
    return _submit(gain.target, gain.call, gain: gain);
  }

  /// Adds one 5% physical playback step, retaining every queued tap.
  Future<MixSettingsOutcome> stepTrackGain({
    required int channel,
    required int direction,
  }) {
    if (!_track(channel) || (direction != -1 && direction != 1)) {
      return _reject();
    }
    final gain = _GainEdit((
      _Control.trackLevel,
      channel,
      0,
    ), direction: direction);
    return _submit(gain.target, gain.call, gain: gain);
  }

  /// Adds one 5% live-monitor step independently of capture trim.
  Future<MixSettingsOutcome> stepMonitorGain({
    required int input,
    required int direction,
  }) {
    if (!_source(input) || (direction != -1 && direction != 1)) {
      return _reject();
    }
    final gain = _GainEdit((_Control.monitor, input, 0), direction: direction);
    return _submit(gain.target, gain.call, gain: gain);
  }

  /// Sets one lane's playback level.
  Future<MixSettingsOutcome> setLaneVolume(
    double volume, {
    required int channel,
    required int lane,
  }) {
    if (!_track(channel) || lane < 0 || lane >= kMaxLanes || !volume.isFinite) {
      return _reject();
    }
    return _submit(
      (_Control.laneLevel, channel, lane),
      (value) => value.copyWith(
        laneLevels: {
          ...value.laneLevels,
          (channel, lane): volume.clamp(0.0, 2.0),
        },
      ),
    );
  }

  /// Sets a track's offset without changing recorded source images.
  Future<MixSettingsOutcome> setTrackPan(double pan, {int channel = 0}) {
    if (!_track(channel) || !pan.isFinite) return _reject();
    return _submit(
      (_Control.pan, channel, 0),
      (value) => value.copyWith(
        trackPans: {...value.trackPans, channel: pan.clamp(-1.0, 1.0)},
      ),
    );
  }

  /// Moves track [channel]'s pan by [delta] from the live value when the
  /// edit runs, so steps queued behind a write each count.
  Future<MixSettingsOutcome> stepTrackPan(
    double delta, {
    required int channel,
  }) {
    if (!_track(channel) || !delta.isFinite) return _reject();
    return _submit(
      (_Control.pan, channel, 0),
      (value) => value.copyWith(
        trackPans: {
          ...value.trackPans,
          channel: ((value.trackPans[channel] ?? 0) + delta).clamp(-1.0, 1.0),
        },
      ),
      relative: true,
    );
  }

  /// Sets capture gain independently of live level.
  Future<MixSettingsOutcome> setInputTrimDb({
    required int input,
    required double db,
  }) {
    if (!_input(input) || !db.isFinite) return _reject();
    return _submit(
      (_Control.trim, input, 0),
      (value) => value.copyWith(
        inputSetup: value.inputSetup.withTrim(
          input,
          db.clamp(kMinInputTrimDb, kMaxInputTrimDb),
        ),
      ),
    );
  }

  /// Moves [input]'s pan by [delta] from the live value when the edit runs.
  Future<MixSettingsOutcome> stepInputPan({
    required int input,
    required double delta,
  }) {
    if (!_source(input) || !delta.isFinite) return _reject();
    return _submit(
      (_Control.inputPan, input, 0),
      (value) => value.copyWith(
        inputSetup: value.inputSetup.withPan(
          input,
          (value.inputSetup.panOf(input) + delta).clamp(-1.0, 1.0),
        ),
      ),
      relative: true,
    );
  }

  /// Positions live monitoring and future recorded input images.
  Future<MixSettingsOutcome> setInputPan({
    required int input,
    required double pan,
  }) {
    if (!_source(input) || !pan.isFinite) return _reject();
    return _submit(
      (_Control.inputPan, input, 0),
      (value) => value.copyWith(
        inputSetup: value.inputSetup.withPan(input, pan.clamp(-1.0, 1.0)),
      ),
    );
  }

  /// Links or unlinks an even adjacent input pair.
  Future<MixSettingsOutcome> setInputPair({
    required int input,
    required bool paired,
  }) {
    if (!_input(input) || input.isOdd || input + 1 >= kMaxChannels) {
      return _reject();
    }
    return _submit(
      (_Control.pair, input, 0),
      (value) =>
          _repository.prepareInputPair(value, input: input, paired: paired),
    );
  }

  /// Selects or removes one recording source (both members when linked).
  Future<MixSettingsOutcome> setRecordingInput({
    required int channel,
    required int input,
    required bool selected,
  }) {
    if (!_track(channel) || input < 0 || input >= kMaxSources) {
      return _reject();
    }
    return _submit(
      (_Control.recordingInput, channel, input),
      (value) => _repository.prepareRecordingInputs(
        value,
        channel: channel,
        input: input,
        selected: selected,
      ),
    );
  }

  /// Retires instrument [source] (#1197, D7) in one durable/native revision:
  /// its live level and pan are forgotten, and its routes are cleared except
  /// on tracks that hold material from it, which keep labelling it (every
  /// route, without [keepMaterialRoutes]). Refused while a track it feeds is
  /// waiting to launch or capturing.
  Future<MixSettingsOutcome> retireSource({
    required int source,
    bool keepMaterialRoutes = true,
  }) {
    if (source < kInstrumentSourceBase || source >= kMaxSources) {
      return _reject();
    }
    return _submit(
      (_Control.retire, source, 0),
      (value) => _repository.prepareRetireSource(
        value,
        source: source,
        keepMaterialRoutes: keepMaterialRoutes,
      ),
    );
  }

  /// Sets a whole track's destination in one durable/native revision.
  Future<MixSettingsOutcome> setTrackOutput({
    required int channel,
    required int mask,
  }) {
    if (!_track(channel) || mask < 0 || mask > 0xffffffff) return _reject();
    return _submit(
      (_Control.trackOutput, channel, 0),
      (value) =>
          _repository.prepareTrackOutput(value, channel: channel, mask: mask),
    );
  }

  /// Balances both members of an existing pair together.
  Future<MixSettingsOutcome> setPairBalance({
    required int input,
    required double balance,
  }) {
    if (!_input(input) || input.isOdd || !balance.isFinite) return _reject();
    return _submit((_Control.balance, input, 0), (value) {
      if (!value.inputSetup.pairs.containsKey(input)) {
        return null;
      }
      return value.copyWith(
        inputSetup: value.inputSetup.withBalance(
          input,
          balance.clamp(-1.0, 1.0),
        ),
      );
    });
  }

  /// Sets live level independently of capture trim.
  Future<MixSettingsOutcome> setMonitorVolume({
    required int input,
    required double volume,
  }) => setMonitorVolumes({input: volume});

  /// Sets the live level of each input of [volumes], all in one transaction or
  /// none of them. With [pairs], an input in a pair sets both of it.
  Future<MixSettingsOutcome> setMonitorVolumes(
    Map<int, double> volumes, {
    bool pairs = false,
  }) {
    if (volumes.isEmpty) return Future.syncValue(_applied);
    for (final MapEntry(key: input, value: volume) in volumes.entries) {
      if (!_source(input) || !volume.isFinite || volume < 0 || volume > 1) {
        return _reject();
      }
    }
    // Only the last one starts the work, with all of them queued.
    late Future<MixSettingsOutcome> result;
    for (final (i, MapEntry(:key, :value)) in volumes.entries.indexed) {
      final gain = _GainEdit(
        (_Control.monitor, key, 0),
        absolute: value,
        pair: pairs,
      );
      result = _submit(
        gain.target,
        gain.call,
        gain: gain,
        drain: i == volumes.length - 1,
      );
    }
    return result;
  }

  /// Changes one destination fact while retaining its other controls.
  Future<MixSettingsOutcome> setOutputLevel({
    required int bus,
    required double level,
  }) {
    if (!_output(bus) || !level.isFinite) return _reject();
    return _submit((_Control.outputLevel, bus, 0), (value) {
      final current = value.outputSetup.of(bus);
      return value.copyWith(
        outputSetup: value.outputSetup.withBus(
          bus,
          current.copyWith(level: level.clamp(0.0, 1.0)),
        ),
      );
    });
  }

  /// Mutes one destination, preserving its level.
  Future<MixSettingsOutcome> setOutputMute({
    required int bus,
    required bool muted,
  }) {
    if (!_output(bus)) return _reject();
    return _submit((_Control.outputMute, bus, 0), (value) {
      final current = value.outputSetup.of(bus);
      return value.copyWith(
        outputSetup: value.outputSetup.withBus(
          bus,
          current.copyWith(muted: muted),
        ),
      );
    });
  }

  /// Switches Stereo/Mono without discarding the stored balance.
  Future<MixSettingsOutcome> setOutputMono({
    required int bus,
    required bool mono,
  }) {
    if (!_output(bus)) return _reject();
    return _submit((_Control.outputMono, bus, 0), (value) {
      final current = value.outputSetup.of(bus);
      return value.copyWith(
        outputSetup: value.outputSetup.withBus(
          bus,
          current.copyWith(mono: mono),
        ),
      );
    });
  }

  /// Stores balance even when the destination is currently Mono.
  Future<MixSettingsOutcome> setOutputBalance({
    required int bus,
    required double balance,
  }) {
    if (!_output(bus) || !balance.isFinite) return _reject();
    return _submit((_Control.outputBalance, bus, 0), (value) {
      final current = value.outputSetup.of(bus);
      return value.copyWith(
        outputSetup: value.outputSetup.withBus(
          bus,
          current.copyWith(balance: balance.clamp(-1.0, 1.0)),
        ),
      );
    });
  }

  /// Resets level and pan, retaining mute, Solo and recorded source images.
  Future<MixSettingsOutcome> resetMixer() => _submit((
    _Control.reset,
    0,
    0,
  ), (value) => value.copyWith(trackPans: const {}, trackLevels: const {}));

  /// Sets a temporary Solo flag; durable storage deliberately omits it.
  Future<MixSettingsOutcome> setTrackSolo({
    required int channel,
    required bool solo,
  }) {
    if (!_track(channel)) return _reject();
    return _submit((
      solo ? _Control.soloOn : _Control.soloOff,
      channel,
      0,
    ), _soloEdit(solo ? _Control.soloOn : _Control.soloOff, channel));
  }

  /// Toggles against ordered shared intent, including unsubmitted presses.
  Future<MixSettingsOutcome> toggleTrackSolo({required int channel}) {
    if (!_track(channel)) return _reject();
    return _submit((
      _Control.soloToggle,
      channel,
      0,
    ), _soloEdit(_Control.soloToggle, channel));
  }

  /// Toggles a set of Solo flags in one ordered mix admission.
  Future<MixSettingsOutcome> toggleTrackSolos(Set<int> channels) {
    if (channels.isEmpty || channels.any((channel) => !_track(channel))) {
      return _reject();
    }
    if (!acceptingEdits) {
      return toggleTrackSolo(channel: channels.first);
    }
    // Queue every member before draining, so the whole set enters one native
    // mix revision. Per-channel parity also composes with Mixer Solo and Clear.
    for (final channel in channels.toList()..sort()) {
      unawaited(
        _submit(
          (_Control.soloToggle, channel, 0),
          _soloEdit(_Control.soloToggle, channel),
          drain: false,
        ),
      );
    }
    return _startDrain();
  }

  static bool _soloControl(_Control control) =>
      control == _Control.soloOn ||
      control == _Control.soloOff ||
      control == _Control.soloToggle;

  static bool _temporaryControl(_Control control) =>
      _soloControl(control) || control == _Control.clearSolo;

  static _Edit _soloEdit(_Control control, int channel) =>
      (value) => value.copyWith(
        trackSolos: {
          ...value.trackSolos,
          channel: switch (control) {
            _Control.soloOn => true,
            _Control.soloOff => false,
            _ => !(value.trackSolos[channel] ?? false),
          },
        },
      );

  /// Clears the temporary Solo set in the same ordered control stream.
  Future<MixSettingsOutcome> clearSolo() => _submit((
    _Control.clearSolo,
    0,
    0,
  ), (value) => value.copyWith(trackSolos: const {}));

  static bool _track(int channel) => channel >= 0 && channel < 8;

  /// A device channel: trim, pairs and balance stay physical (#1197, D3).
  static bool _input(int input) => input >= 0 && input < kMaxChannels;

  /// A source a live level or pan may name: any device channel (a jack the
  /// device lacks keeps its preferences), or an instrument slot that holds an
  /// instrument.
  bool _source(int input) => _input(input) || _repository.isSource(input);
  static bool _output(int bus) => bus >= 0 && bus < kMaxOutputBuses;
}
