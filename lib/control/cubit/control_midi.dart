part of 'control_cubit.dart';

/// Accepted controls still owe a release that their owner has not confirmed.
final class ControlCleanupPending implements Exception {
  /// Creates a retryable retirement failure without dropping the held claims.
  const new();

  @override
  String toString() => 'Controller release is not yet confirmed';
}

/// MIDI configuration, capture and admission use the same control owner.
extension MidiControlEditing on ControlCubit {
  /// Waits for in-flight confirmed configuration before an orderly halt.
  Future<void> flushMidiConfiguration({bool retireControls = false}) async {
    if (retireControls) {
      _haltInputSuspended = true;
      _retireMidi();
      _retireAllExternal();
      // A previous source retirement can already owe cleanup before this
      // first halt. Retry it once at this explicit flush boundary as well.
      unawaited(
        _queueMidi(() => _applyMidiProposals(_midiEngine.retryCleanup())),
      );
    }
    await _midiWrites;
    await _externalTail;
    if (retireControls) {
      // A device/editor retirement may predate this first halt. Retry only
      // after queued work drains, so an old input queue cannot hide its debt.
      _externalReleaseEligibility = null;
      _retryExternalReleases();
      await _externalTail;
    }
    await _fxPersistence.flush();
    await _mixSettings.flush();
    if (retireControls &&
        (_midiEngine.retryCleanup().any((p) => p.operations.isNotEmpty) ||
            _externalNumericReleases.values.any((v) => v.isNotEmpty) ||
            _externalPowerReleases.values.any((v) => v.isNotEmpty))) {
      throw const ControlCleanupPending();
    }
  }

  Future<void> _loadMidiConfiguration() async {
    try {
      final raw = await _settings.loadMidiConfiguration();
      var mappings = MidiMappingSet.empty;
      var enabled = true;
      if (raw != null) {
        final json = jsonDecode(raw);
        if (json is! Map<String, dynamic> ||
            json['version'] != 1 ||
            json['enabled'] is! bool ||
            !json.containsKey('mappings')) {
          throw const FormatException('Invalid MIDI configuration');
        }
        mappings = _decodeEndpoints(MidiMappingSet.fromJson(json['mappings']));
        enabled = json['enabled'] as bool;
      }
      if (_closing || isClosed) return;
      _midiEngine.setMappings(mappings);
      _publishMidi(
        state.copyWith(
          midiMappings: mappings,
          midiLoaded: true,
          midiControlEnabled: enabled,
          midiRemotePaused: !enabled,
        ),
      );
    } on Object catch (error, trace) {
      _publishMidi(
        state.copyWith(
          midiLoaded: true,
          midiUnavailable: true,
          midiRemotePaused: true,
          midiSaveError: '$error',
        ),
      );
      _reportMidiError(error, trace);
    }
  }

  /// Reads each stored parameter endpoint through its target, so a level
  /// fader's literal 1.0 top is unity.
  static MidiMappingSet _decodeEndpoints(MidiMappingSet stored) =>
      MidiMappingSet(
        mappings: [
          for (final mapping in stored.mappings)
            mapping.copyWith(
              controls: [
                for (final control in mapping.controls)
                  switch ((control, ControlValueTarget.tryParse(control.key))) {
                    (final MidiParameterControl parameter, final target?) =>
                      parameter.copyWith(
                        low: target.decodeEndpoint(parameter.low),
                        high: target.decodeEndpoint(parameter.high),
                      ),
                    _ => control,
                  },
              ],
            ),
        ],
      );

  Future<MidiSaveResult> _serializeMidi(
    Future<MidiSaveResult> Function() operation,
  ) {
    final next = _midiWrites.then((_) async {
      await load();
      if (_closing || isClosed) return const MidiSaveResult.refused('closed');
      return await operation();
    });
    _midiWrites = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  /// Admitted and committed as one step of the reach queue (#1723).
  Future<MidiSaveResult> _saveMidiConfiguration(
    MidiMappingSet authored,
    bool enabled, {
    String? mappingId,
    bool resume = false,
  }) => _serializeReach(
    () => _commitMidiConfiguration(
      authored,
      enabled,
      mappingId: mappingId,
      resume: resume,
    ),
  );

  Future<MidiSaveResult> _commitMidiConfiguration(
    MidiMappingSet authored,
    bool enabled, {
    String? mappingId,
    bool resume = false,
  }) async {
    if (_closing || isClosed) return const MidiSaveResult.refused('closed');
    // What is saved, played and shown is what a reload reads.
    final mappings = _decodeEndpoints(authored);
    try {
      _admitReach(state.copyWith(midiMappings: mappings));
    } on FxReachOverBudget {
      return const MidiSaveResult.overBudget();
    }
    try {
      await _settings.saveMidiConfiguration(
        jsonEncode({
          'version': 1,
          'enabled': enabled,
          'mappings': mappings.toJson(),
        }),
      );
    } on Object catch (error, trace) {
      _publishMidi(
        state.copyWith(
          midiSaveError: '$error',
          midiPersistenceUncertain:
              state.midiPersistenceUncertain ||
              error is! MidiSettingsSaveException ||
              !error.checkpointRestored,
        ),
      );
      _reportMidiError(error, trace);
      return MidiSaveResult.refused('$error');
    }
    if (_closing || isClosed) return const MidiSaveResult.refused('closed');
    // Queued input was read against the old mappings and is dropped, so
    // every device's decoders restart with it.
    ++_midiIngressRevision;
    _resetMidiDecoders();
    await _queueMidi(() async {
      await _applyMidiProposals(_midiEngine.setMappings(mappings));
    });
    _publishMidi(
      state.copyWith(
        midiMappings: mappings,
        midiControlEnabled: enabled,
        midiUnavailable: false,
        midiPersistenceUncertain: false,
        clearMidiSaveError: true,
        midiRemotePaused: resume ? !enabled : state.midiRemotePaused,
      ),
    );
    return MidiSaveResult.saved(mappingId: mappingId);
  }

  /// Deliberately replaces unreadable settings only after durable confirmation.
  Future<MidiSaveResult> resetMidiConfiguration() => _serializeMidi(
    () => _saveMidiConfiguration(MidiMappingSet.empty, true, resume: true),
  );

  /// Saves only this still-current draft, allocating new IDs within the queue.
  Future<MidiSaveResult> saveMidiMapping(
    MidiMapping mapping, {
    required Object owner,
    bool create = false,
    MidiMapping? expected,
  }) => _serializeMidi(() async {
    if (!identical(state.midiEdit?.owner, owner)) {
      return const MidiSaveResult.refused('staleEditor');
    }
    final existing = state.midiMappings.byId(mapping.id);
    if (!create && (existing == null || existing != expected)) {
      return const MidiSaveResult.refused('staleMapping');
    }
    var saved = mapping;
    if (create) {
      String id;
      do {
        id = 'midi-${_nextMidiId++}';
      } while (state.midiMappings.byId(id) != null);
      saved = MidiMapping(
        id: id,
        source: mapping.source,
        behavior: mapping.behavior,
        controls: mapping.controls,
        enabled: mapping.enabled,
      );
    } else {
      saved = mapping.copyWith(enabled: existing!.enabled);
    }
    if (state.midiMappings.conflictWith(saved.source, exceptId: saved.id) !=
        null) {
      return const MidiSaveResult.refused('sourceConflict');
    }
    return await _saveMidiConfiguration(
      state.midiMappings.withMapping(saved),
      state.midiControlEnabled,
      mappingId: saved.id,
    );
  });

  /// Deletes the requested saved row without resurrecting a stale draft.
  Future<MidiSaveResult> deleteMidiMapping(
    String id, {
    Object? owner,
    MidiMapping? expected,
  }) => _serializeMidi(() async {
    if (owner != null && !identical(state.midiEdit?.owner, owner)) {
      return const MidiSaveResult.refused('staleEditor');
    }
    final existing = state.midiMappings.byId(id);
    if (existing == null || (expected != null && expected != existing)) {
      return const MidiSaveResult.refused('staleMapping');
    }
    return await _saveMidiConfiguration(
      state.midiMappings.withoutMapping(id),
      state.midiControlEnabled,
    );
  });

  /// Removes every control whose key [removes] accepts and saves the
  /// result; a mapping left with no controls goes with them. Read from the
  /// latest saved set, inside the write queue.
  Future<MidiSaveResult> removeMidiControls(
    bool Function(String key) removes,
  ) => _serializeMidi(() async {
    final next = state.midiMappings.withoutControls(removes);
    if (next == state.midiMappings) return const MidiSaveResult.saved();
    return await _saveMidiConfiguration(next, state.midiControlEnabled);
  });

  /// Confirms a mapping's enabled state while retaining its source reservation.
  Future<MidiSaveResult> setMidiMappingEnabled(
    String id, {
    required bool enabled,
  }) => _serializeMidi(() async {
    final current = state.midiMappings.byId(id);
    if (current == null) return const MidiSaveResult.refused('staleMapping');
    return await _saveMidiConfiguration(
      state.midiMappings.withMapping(current.copyWith(enabled: enabled)),
      state.midiControlEnabled,
    );
  });

  /// Off pauses immediately. A refused disable stays paused until explicit
  /// retry.
  Future<MidiSaveResult> setMidiControlEnabled({required bool enabled}) {
    if (!enabled) {
      _publishMidi(state.copyWith(midiRemotePaused: true));
      _retireMidi();
    }
    return _serializeMidi(
      () => _saveMidiConfiguration(state.midiMappings, enabled, resume: true),
    );
  }

  /// Pauses only the edited device, owned by one route/draft identity.
  void beginMidiEdit({required String device, required Object owner}) {
    _midiLearnTimer?.cancel();
    _midiIncoming = const [];
    _retireMidi(device: device);
    _publishMidi(
      state.copyWith(
        midiEdit: MidiEdit(device: device, owner: owner),
      ),
    );
  }

  /// An old page cannot resume or cancel a newer editor.
  void endMidiEdit(Object owner) {
    final edit = state.midiEdit;
    if (edit == null || !identical(edit.owner, owner)) return;
    _midiLearnTimer?.cancel();
    // Only the edited device paused; the others keep their decoders.
    _resetMidiDecoders(only: {edit.device});
    _publishMidi(state.copyWith(clearMidiEdit: true));
  }

  /// Starts Learn on the edited device in an explicit format and wire
  /// channel, hearing only [kind] when one is given; the mapping it learns
  /// names that device.
  void startMidiLearn(
    MidiProtocol protocol, {
    required Object owner,
    int? channel,
    ControllerSourceKind? kind,
  }) {
    final edit = state.midiEdit;
    if (edit == null ||
        !identical(edit.owner, owner) ||
        !_midiCaptures.containsKey(edit.device) ||
        (channel != null && (channel < 0 || channel > 15))) {
      return;
    }
    _midiLearnTimer?.cancel();
    _midiLearnDecoder.reset(edit.device);
    final token = Object();
    _publishMidi(
      state.copyWith(
        midiEdit: edit.withLearn(
          MidiLearn(
            protocol: protocol,
            token: token,
            channel: channel,
            kind: kind,
          ),
        ),
      ),
    );
    _midiLearnTimer = Timer(_learnTimeout, () {
      final current = state.midiEdit;
      if (current == null ||
          !identical(current.owner, owner) ||
          !identical(current.learn?.token, token)) {
        return;
      }
      _midiLearnDecoder.reset(current.device);
      _publishMidi(
        state.copyWith(midiEdit: current.withLearn(null, timedOut: true)),
      );
    });
  }

  /// Cancels only Learn belonging to this editor.
  void cancelMidiLearn(Object owner) {
    final edit = state.midiEdit;
    if (edit == null || !identical(edit.owner, owner)) return;
    _midiLearnTimer?.cancel();
    _midiLearnDecoder.reset(edit.device);
    _publishMidi(state.copyWith(midiEdit: edit.withLearn(null)));
  }

  /// Resets every device's decoders, or [only] those devices'.
  void _resetMidiDecoders({Set<String>? only}) {
    if (only != null && only.isEmpty) return;
    final devices =
        only ??
        {
          ..._midiCaptures.keys,
          for (final row in state.midiMappings.mappings) row.source.device,
          if (state.midiEdit != null) state.midiEdit!.device,
        };
    for (final device in devices) {
      _midiDecoder.reset(device);
      _midiLearnDecoder.reset(device);
      _midiSignalDecoder.reset(device);
    }
    _midiLevels = only == null
        ? {}
        : {
            for (final entry in _midiLevels.entries)
              if (!only.contains(entry.key.device)) entry.key: entry.value,
          };
    _midiLevelTimer?.cancel();
    _midiLevelTimer = null;
    _publishMidiReadings();
  }

  void _publishMidiReadings() => _publishMidi(
    state.copyWith(
      midiLevels: Map.unmodifiable(_midiLevels),
      midiEdit: state.midiEdit?.withIncoming(_midiIncoming),
    ),
  );

  /// A device whose capture opened, closed or reopened releases what its
  /// mappings hold; the other devices keep theirs.
  void _onMidiConnection(MidiConnection _) {
    final captures = _midiDevices?.sessions ?? const {};
    final changed = {
      for (final device in {...captures.keys, ..._midiCaptures.keys})
        if (captures[device] != _midiCaptures[device]) device,
    };
    if (changed.isEmpty) return;
    _midiCaptures = captures;
    for (final device in changed) {
      _retireMidi(device: device);
    }
    final edit = state.midiEdit;
    if (edit != null && changed.contains(edit.device)) {
      cancelMidiLearn(edit.owner);
    }
  }

  void _onMidiInput(MidiInputMessage message) {
    if (_inputRetired ||
        _closing ||
        isClosed ||
        message.session != _midiCaptures[message.session.device]) {
      return;
    }
    _midiReadTime = message.timestampMicros == null
        ? (_midiClock?.call() ?? _midiStopwatch.elapsed)
        : Duration(microseconds: message.timestampMicros!);
    final device = message.session.device;
    final input = message.input;
    final edit = state.midiEdit;
    final learn = edit?.learn;
    if (edit?.device == device &&
        learn != null &&
        learn.isListening &&
        (learn.channel == null || learn.channel == input.midiChannel) &&
        (learn.kind == null || learn.kind == input.kind)) {
      final reading = _midiLearnDecoder.feed(device, input, learn.protocol);
      if (reading != null &&
          reading.delta != 0 &&
          !(reading.source.kind == ControllerSourceKind.midiNote &&
              reading.value == 0)) {
        _midiLearnTimer?.cancel();
        _publishMidi(
          state.copyWith(
            midiEdit: edit!.withLearn(
              MidiLearn(
                protocol: learn.protocol,
                token: learn.token,
                channel: learn.channel,
                kind: learn.kind,
                reading: reading,
              ),
            ),
          ),
        );
      }
    }
    if (edit?.device == device) {
      final received = _midiLearnDecoder.feed(
        device,
        input,
        MidiProtocol.standard,
      );
      if (received != null) {
        _midiIncoming = List.unmodifiable(
          [received, ..._midiIncoming].take(MidiEdit.incomingLimit),
        );
      }
    }
    final protocols = {
      for (final row in state.midiMappings.mappings)
        if (row.source.device == device) row.source.protocol,
    };
    for (final protocol in protocols) {
      final reading = _midiSignalDecoder.feed(device, input, protocol);
      if (reading == null) continue;
      for (final row in state.midiMappings.mappings) {
        if (row.source.sameAs(reading.source)) {
          _midiLevels[row.source] = reading;
        }
      }
    }
    _midiLevelTimer ??= Timer(const Duration(milliseconds: 33), () {
      _midiLevelTimer = null;
      _publishMidiReadings();
    });
    if (!_midiCanDispatch(device)) return;
    final readings = [
      for (final protocol in protocols)
        ?_midiDecoder.feed(device, input, protocol),
    ];
    if (readings.isEmpty) return;
    final revision = _midiIngressRevision;
    final session = _looper.sessionRevision;
    final bounces = _looper.bounceRevision;
    final origins = {
      for (final event in readings)
        event: _controlOrigins([
          for (final mapping in state.midiMappings.mappings)
            if (mapping.source.sameAs(event.source))
              for (final control in mapping.controls)
                ?ControlValueTarget.tryParse(control.key),
        ]),
    };
    unawaited(
      _queueMidi(() async {
        if (revision != _midiIngressRevision ||
            session != _looper.sessionRevision ||
            message.session != _midiCaptures[device] ||
            !_midiCanDispatch(device)) {
          return;
        }
        for (final event in readings) {
          // A stale origin drops only its own target, never the event.
          await _applyMidiProposals(
            _midiEngine.prepare(event),
            dispatched: origins[event],
            bounces: bounces,
          );
        }
      }),
    );
  }

  bool _midiCanDispatch(String device) =>
      !_inputRetired &&
      !_closing &&
      !isClosed &&
      !_controlInputSuspended &&
      state.midiLoaded &&
      !state.midiUnavailable &&
      state.midiControlEnabled &&
      !state.midiRemotePaused &&
      state.midiEdit?.device != device;

  Future<void> _queueMidi(Future<void> Function() operation) {
    final next = _externalTail.then((_) => operation());
    return _externalTail = next.catchError(_reportMidiError);
  }

  /// Releases what [device]'s mappings hold, or every device's. Queued input
  /// from that device is dropped; other devices keep their decoders.
  void _retireMidi({String? device}) {
    if (device == null) ++_midiIngressRevision;
    _resetMidiDecoders(only: device == null ? null : {device});
    unawaited(
      _queueMidi(() => _applyMidiProposals(_midiEngine.retire(device: device))),
    );
  }

  void _checkMidiSessionAndCleanup() {
    final session = _looper.sessionRevision;
    if (_midiSession != session) {
      _midiSession = session;
      ++_midiIngressRevision;
      _midiEngine.reset();
      for (final holders in _activationHolders.values) {
        holders.removeWhere(
          (key, _) =>
              key is ((String, int, int), int) ||
              key is (Symbol, Object) &&
                  (key.$1 == #ordinary || key.$1 == #retained),
        );
      }
      for (final holders in _parameterHolders.values) {
        holders.removeWhere(
          (key, _) =>
              key is ((String, int, int), int) ||
              key is (Symbol, Object) &&
                  (key.$1 == #ordinary || key.$1 == #retained),
        );
      }
      _midiTargets.clear();
      _midiActions.clear();
      _midiHolderKeys.clear();
      _midiReleasedValues.clear();
      _syncMidiDurableFx();
      _resetMidiDecoders();
    }
    final eligibility = _releaseEligibility;
    if (_midiRetryEligibility == eligibility ||
        !_looper.mixSettingsSettled ||
        !_looper.fxRecipesSettled) {
      return;
    }
    _midiRetryEligibility = eligibility;
    unawaited(
      _queueMidi(() => _applyMidiProposals(_midiEngine.retryCleanup())),
    );
  }

  double? _readMidiValue(String key) {
    final value = ControlValueTarget.tryParse(key);
    if (value != null) return _readControlValue(value);
    final activation = FxBindingTarget.tryParse(key);
    final enabled = activation == null
        ? null
        : _looper.bindingEnabled(activation);
    return enabled == null
        ? null
        : enabled
        ? 1
        : 0;
  }

  /// Whether a MIDI toggle on [key] asks for on: a chain held off for room
  /// reads off, as it does to a pedal, though the toggle left it on.
  bool _midiAsksOn(String key) => switch (FxBindingTarget.tryParse(key)) {
    final FxChainTarget target => _looper.bindingHeld(target),
    _ => false,
  };

  /// The unit Fade times are in now. While they need recovery none can be
  /// written, so which one it says does not matter.
  FadeUnit get _fadeUnit =>
      (_footFadeActions.durations ?? FadeDurations.defaults).unit;

  double _midiStep(String key) {
    final target = ControlValueTarget.tryParse(key);
    // Master uses the hardware encoder's established 1/64 normalized step.
    if (target is MasterGainTarget) return ControlCubit._encoderStep;
    if (target is MixValueTarget) return target.relativeStep;
    if (target is FadeValueTarget) return target.relativeStepIn(_fadeUnit);
    if (target is OwnedValueTarget) return target.relativeStep;
    if (target is FxParamTarget) {
      final param = _midiSteppedParam(target);
      if (param != null) return 1 / (param.steps - 1);
    }
    return 0.01;
  }

  /// [dispatched] carries the origins captured when the input arrived; work
  /// with no input behind it (cleanup, retirement) captures them here.
  Future<void> _applyMidiProposals(
    List<MidiProposal> proposals, {
    _ControlOrigins? dispatched,
    int? bounces,
  }) async {
    final session = _looper.sessionRevision;
    final feedbackActions = <ExternalActionResult>[];
    final feedbackPowers = <FxBindingTarget, bool>{};
    final feedbackValues = <ControlValueTarget, double>{};
    void reportFeedback() => _reportExternal(
      ExternalFeedback(
        actions: feedbackActions,
        powers: feedbackPowers,
        values: feedbackValues,
      ),
      session,
    );

    for (final proposal in proposals) {
      final captured = _controlOrigins([
        for (final operation in proposal.operations)
          ?ControlValueTarget.tryParse(operation.key),
      ]);
      final origins = (
        mix: {...captured.mix, ...?dispatched?.mix},
        owned: {...captured.owned, ...?dispatched?.owned},
      );
      if (session != _looper.sessionRevision || isClosed) return;
      Object? pending;
      final appliedOwners = <FxAddress>{};
      try {
        final accepted = <int>{};
        final powers = <FxBindingTarget, bool>{};
        final values = <ControlValueTarget, double>{};
        final rows =
            <
              int,
              ({Object target, Object? holder, bool ending, double? value})
            >{};
        for (final op in proposal.operations) {
          final row = (
            proposal.mappingId,
            proposal.generation,
            op.controlIndex,
          );
          switch (op) {
            case MidiActionRun(:final key, :final expectsEnd):
              if (_takeLocked()) continue;
              final action = ControlAction.tryParse(key);
              if (action == null) {
                // A mapping this build cannot honour says so, as any
                // refused assignment does (#1229).
                _reportAssignedAction(UnavailableAction(key), session);
                continue;
              }
              final channels = List<int>.unmodifiable(
                _channelsForAction(action),
              );
              final applied = await _pressedAt(
                bounces ?? _looper.bounceRevision,
                () => _runAction(action, channels, control: proposal.mappingId),
              );
              if (session != _looper.sessionRevision || isClosed) return;
              if (applied) {
                feedbackActions.add(ExternalActionResult(action, channels));
                accepted.add(op.controlIndex);
                if (expectsEnd) {
                  _midiActions[row] = (action: action, channels: channels);
                }
              }
            case MidiActionEnd():
              // Only a While held instrument action has anything to end; every
              // other one was done when it ran.
              if (_midiActions.remove(row)?.action case final action?) {
                _letGoInstruments(
                  (hold) =>
                      hold.control == proposal.mappingId &&
                      hold.action == action &&
                      soundsWhileHeld(action),
                );
              }
              accepted.add(op.controlIndex);
            case MidiParameterWrite() || MidiParameterEnd():
              final ending =
                  op is MidiParameterEnd ||
                  (op is MidiParameterWrite && op.cleanup);
              if (!ending && _inputLocked()) continue;
              final target = ending
                  ? _midiTargets[row]
                  : ControlValueTarget.tryParse(op.key) ??
                        FxBindingTarget.tryParse(op.key);
              final holder = _midiHolderKeys[row];
              if (!_originCurrent(target, origins)) continue;
              if (target == null) {
                if (ending) accepted.add(op.controlIndex);
                continue;
              }
              if (op is MidiParameterEnd) {
                // A continuous/toggle contribution keeps its accepted sound,
                // without acquiring new retirement priority or source lifetime.
                if (target is FxBindingTarget) {
                  final base = (#retained, target);
                  final holders = _activationHolders[target];
                  final value = holders?[holder];
                  if (value != null &&
                      value.order > (holders?[base]?.order ?? -1)) {
                    holders![base] = value;
                  }
                } else if (target is ControlValueTarget) {
                  for (final held in [target, ?_tiedTarget(target)]) {
                    final holders = _parameterHolders[held];
                    final base = (#retained, held);
                    final value = holders?[holder];
                    if (value != null &&
                        value.order > (holders?[base]?.order ?? -1)) {
                      holders![base] = value;
                    }
                  }
                }
                _dropMidiHolder(row, target, holder);
                accepted.add(op.controlIndex);
                continue;
              }
              final literal = op is MidiParameterWrite ? op.value : null;
              var value = literal;
              if (target is FxBindingTarget) {
                final current = _looper.bindingEnabled(target);
                if (current == null ||
                    (!ending && _looper.chainRests(target.address))) {
                  if (ending) {
                    _dropMidiHolder(row, target, holder);
                    accepted.add(op.controlIndex);
                  }
                  continue;
                }
                if (ending) {
                  final survivor = _survivingActivation(
                    target,
                    excluding: holder,
                  );
                  value = survivor == null
                      ? literal
                      : survivor
                      ? 1
                      : 0;
                }
                if (value != null) powers[target] = value >= 0.5;
              } else if (target is ControlValueTarget) {
                if (!_controlValueResolves(target, cleanup: ending) ||
                    (!ending &&
                        target is FxParamTarget &&
                        _looper.chainRests(target.address))) {
                  if (ending) {
                    _dropMidiHolder(row, target, holder);
                    accepted.add(op.controlIndex);
                  }
                  continue;
                }
                if (ending) {
                  value =
                      _survivingParameter(target, excluding: holder) ?? literal;
                }
                if (value != null) {
                  values[target] = ending
                      ? value
                      : _coerceMidiValue(target, value);
                }
              }
              rows[op.controlIndex] = (
                target: target,
                holder: holder,
                ending: ending,
                value: value,
              );
              if (ending && value == null) {
                _dropMidiHolder(row, target, holder);
                accepted.add(op.controlIndex);
              }
          }
        }
        // A tied parameter goes with the one that sets it, unless the
        // proposal names it too. A release hands it to whatever else holds
        // it, as it does the parameter itself.
        final named = {for (final record in rows.values) record.target};
        ControlValueTarget? tiedUnnamed(ControlValueTarget target) =>
            switch (_tiedTarget(target)) {
              final tied? when !named.contains(tied) => tied,
              _ => null,
            };
        for (final record in rows.values) {
          final target = record.target;
          if (target is! ControlValueTarget || record.value == null) continue;
          final tied = tiedUnnamed(target);
          if (tied == null) continue;
          values[tied] = record.ending
              ? _survivingParameter(tied, excluding: record.holder) ??
                    record.value!
              : values[target]!;
        }
        final recorded = <int>{};
        void recordAccepted() {
          for (final index
              in accepted
                  .where((index) => !recorded.contains(index))
                  .toList()) {
            recorded.add(index);
            final record = rows[index];
            if (record == null) continue;
            if (!_originCurrent(record.target, origins)) {
              accepted.remove(index);
              continue;
            }
            final row = (proposal.mappingId, proposal.generation, index);
            if (record.ending) {
              _dropMidiHolder(row, record.target, record.holder);
            } else {
              // An accepted intent supersedes only its own older claim.
              // A refused attempt leaves the old ticket and priority untouched.
              _dropMidiHolder(row, record.target, record.holder);
              final holder = (row, ++_midiIntentSequence);
              _midiHolderKeys[row] = holder;
              _midiTargets[row] = record.target;
              final operation = proposal.operations.firstWhere(
                (op) => op.controlIndex == index,
              );
              if (operation is MidiParameterWrite && operation.held == true) {
                final released = _midiReleasedFor(proposal, index);
                if (released != null) _midiReleasedValues[holder] = released;
              }
              switch (record.target) {
                case final FxBindingTarget target:
                  (_activationHolders[target] ??= {})[holder] = (
                    value: powers[target]!,
                    order: ++_activationOrder,
                  );
                case final ControlValueTarget target:
                  if (_isSharedValue(target)) _retireMixBaseline(target);
                  for (final held in [target, ?tiedUnnamed(target)]) {
                    if (values[held] case final value?) {
                      (_parameterHolders[held] ??= {})[holder] = (
                        value: value,
                        order: ++_activationOrder,
                      );
                    }
                  }
              }
            }
          }
          _syncMidiDurableFx();
        }

        // Session and close only: a stale target drops through its origin.
        bool cancelled() => session != _looper.sessionRevision || isClosed;
        if (cancelled()) return;
        final fx = <FxParamTarget, double>{
          for (final e in values.entries)
            if (e.key is FxParamTarget) e.key as FxParamTarget: e.value,
        };
        final admitted = _looper.writeExternalFx(
          activations: powers,
          parameters: fx,
        );
        if (_midiEngine.mappings.byId(proposal.mappingId)?.behavior ==
            MidiBehavior.toggle) {
          _reportNoRoom(powers);
        }
        if (admitted.isNotEmpty) {
          pending = _fxPersistence.beginPending();
          final receipt = await _looper.settleFxRecipes(
            waitForCallback: true,
            cancelled: cancelled,
          );
          if (cancelled()) return;
          if (receipt.isOk) {
            appliedOwners.addAll(admitted);
            for (final entry in rows.entries) {
              final target = entry.value.target;
              final address = switch (target) {
                FxBindingTarget() => target.address,
                FxParamTarget() => target.address,
                _ => null,
              };
              if (address != null && admitted.contains(address)) {
                accepted.add(entry.key);
              }
            }
          }
        }
        // Publish FX ownership before waiting on the independent mix owner.
        // Session save holds the mix fence and may await this FX barrier.
        recordAccepted();
        final settledIndices = Set<int>.of(accepted);
        _midiEngine.settle(proposal, settledIndices);
        if (pending != null) {
          _fxPersistence.finishPending(pending);
          pending = null;
        }
        final mixValues = <MixValueTarget, double>{};
        final mixReleased = <MixValueTarget, double>{};
        final mixIndices = <int>{};
        for (final entry in rows.entries) {
          final target = entry.value.target;
          if (accepted.contains(entry.key) ||
              target is! MixValueTarget ||
              !_originCurrent(target, origins)) {
            continue;
          }
          final value = values[target];
          if (value == null) continue;
          final op = proposal.operations.firstWhere(
            (op) => op.controlIndex == entry.key,
          );
          final rowKey = (proposal.mappingId, proposal.generation, entry.key);
          // Only cleanup inherits a surviving hold. A new non-held intent
          // becomes durable itself once its write is confirmed.
          final released = op is MidiParameterWrite && op.held == true
              ? _midiReleasedFor(proposal, op.controlIndex)
              : entry.value.ending
              ? _survivingMidiReleased(
                  target,
                  excluding: _midiHolderKeys[rowKey],
                )
              : null;
          mixValues[target] = value;
          if (released != null) mixReleased[target] = released;
          mixIndices.add(entry.key);
        }
        if (mixValues.isNotEmpty) {
          final result = await _mixSettings.setControllerValues(
            mixValues,
            releasedValues: mixReleased,
          );
          if (cancelled()) return;
          if (result.isOk) accepted.addAll(mixIndices);
        }
        for (final entry in rows.entries) {
          if (accepted.contains(entry.key) || entry.value.value == null) {
            continue;
          }
          final target = entry.value.target;
          final value = values[target];
          if (value == null) continue;
          switch (target) {
            case MixValueTarget():
              break;
            case OwnedValueTarget():
              final origin = origins.owned[target];
              if (origin == null) continue;
              final op = proposal.operations.firstWhere(
                (op) => op.controlIndex == entry.key,
              );
              final released = op is MidiParameterWrite && op.held == true
                  ? _midiReleasedFor(proposal, entry.key)
                  : entry.value.ending
                  ? _survivingMidiReleased(
                      target,
                      excluding: entry.value.holder,
                    )
                  : null;
              final written = await _owned.writeController(
                target,
                value,
                origin: origin,
                released: released,
              );
              if (cancelled()) return;
              if (written) accepted.add(entry.key);
            case MasterGainTarget():
              if (_looper.setMasterGain(value).isOk) {
                _masterGain = value;
                accepted.add(entry.key);
              }
          }
        }
        if (cancelled()) return;
        recordAccepted();
        // What the control set, as its editor reads it (SEG-116): the
        // value it sent, before the target's own coercion.
        final powersSet = <FxBindingTarget, bool>{};
        final valuesSet = <ControlValueTarget, double>{};
        for (final MapEntry(key: index, value: record) in rows.entries) {
          if (!accepted.contains(index) || record.ending) continue;
          switch (record.target) {
            case final FxBindingTarget target:
              if (powers[target] case final on?) powersSet[target] = on;
            case final ControlValueTarget target:
              if (record.value case final value?) {
                valuesSet[target] = value.clamp(0.0, 1.0);
              }
          }
        }
        feedbackPowers.addAll(powersSet);
        feedbackValues.addAll(valuesSet);
        _syncMidiDurableFx();
        _midiEngine.settle(proposal, accepted.difference(settledIndices));
        _midiRetryEligibility = _releaseEligibility;
        _pushProjected();
      } finally {
        if (pending != null) _fxPersistence.finishPending(pending);
      }
      try {
        for (final address in appliedOwners) {
          if (session != _looper.sessionRevision || isClosed) break;
          await saveFxOwner(
            settings: _settings,
            projection: _fxPersistence,
            address: address,
          );
        }
      } on Object catch (error, trace) {
        reportFeedback();
        Error.throwWithStackTrace(error, trace);
      }
    }
    reportFeedback();
  }

  void _dropMidiHolder((String, int, int) row, Object target, Object? holder) {
    // A captured cleanup can never retire a later accepted intent.
    if (_midiHolderKeys[row] != holder) return;
    if (target is FxBindingTarget) {
      _activationHolders[target]?.remove(holder);
      if (_activationHolders[target]?.isEmpty ?? true) {
        _activationBase.remove(target);
      }
    } else if (target is ControlValueTarget) {
      // The holder is this row's alone. It may hold a tied parameter too.
      for (final holders in _parameterHolders.values) {
        holders.remove(holder);
      }
    }
    _midiReleasedValues.remove(holder);
    _midiHolderKeys.remove(row);
    _midiTargets.remove(row);
  }

  /// The parameter a write to [target] moves with it (`fxTiedTarget`).
  ControlValueTarget? _tiedTarget(ControlValueTarget target) =>
      target is FxParamTarget ? _looper.fxTiedTarget(target) : null;

  /// A MIDI value for [target], as what the binding writes: an owned
  /// value's own coercion, or for an effect parameter the chain's setting for
  /// the value at that point of the parameter's shown range, snapped to its
  /// positions (_bindingToChain).
  double _coerceMidiValue(ControlValueTarget target, double value) {
    if (target is FadeValueTarget) return target.coerceIn(value, _fadeUnit);
    if (target is OwnedValueTarget) return target.coerce(value);
    var clamped = value.clamp(0.0, 1.0);
    if (target is FxParamTarget) {
      final param = _midiSteppedParam(target);
      if (param != null) {
        clamped = param.positionOf(clamped) / (param.steps - 1);
      }
    }
    return _bindingToChain(target, clamped);
  }

  /// A binding's [value] for [target] as the chain's own: for an effect
  /// parameter, the setting for the value at that point of the range the rack
  /// shows (`fxKindSettingFor`); anything else as it is. A controller value (a
  /// MIDI value, an External button's or expression pedal's) is a point of
  /// the shown range, as the value it reads back (`readValueTarget`) is; from
  /// here on, holders, persistence and the chain all hold the chain's
  /// setting, so a retype or a gone slot never reinterprets one.
  double _bindingToChain(ControlValueTarget target, double value) =>
      target is FxParamTarget ? _looper.fxKindSettingFor(target, value) : value;

  /// [target]'s parameter, as its surface shows it ([fxEntryParam]), when it
  /// snaps to positions, so a MIDI value lands on one, or `null` for a
  /// continuous parameter.
  FxParamInfo? _midiSteppedParam(FxParamTarget target) {
    for (final effect
        in _looper.chainEntriesAt(target.address) ?? <TrackEffect>[]) {
      if (effect.slotId == target.slotId &&
          effect is BuiltInEffect &&
          target.param >= 0 &&
          target.param < effect.type.params.length) {
        final param = fxEntryParam(effect, target.param);
        return param.isStepped ? param : null;
      }
    }
    return null;
  }

  double? _midiReleasedFor(MidiProposal proposal, int index) {
    final mapping = state.midiMappings.byId(proposal.mappingId);
    if (mapping == null || index >= mapping.controls.length) return null;
    final control = mapping.controls[index];
    if (control is! MidiParameterControl) return null;
    final target = ControlValueTarget.tryParse(control.key);
    return target == null ? control.low : _coerceMidiValue(target, control.low);
  }

  double? _survivingMidiReleased(
    ControlValueTarget target, {
    Object? excluding,
  }) {
    Object? winner;
    var order = -1;
    for (final entry in (_parameterHolders[target] ?? {}).entries) {
      if (entry.key != excluding && entry.value.order > order) {
        winner = entry.key;
        order = entry.value.order;
      }
    }
    if (_externalMixReleased[winner] case final released?) {
      return released[target];
    }
    return _midiReleasedValues[winner];
  }

  void _syncMidiDurableFx() {
    final powers = <FxBindingTarget, bool>{};
    final parameters = <FxParamTarget, double>{};
    for (final entry in _activationHolders.entries) {
      Object? winner;
      var order = -1;
      for (final holder in entry.value.entries) {
        if (holder.value.order > order) {
          winner = holder.key;
          order = holder.value.order;
        }
      }
      final released = _midiReleasedValues[winner];
      if (released == null) continue;
      powers[entry.key] = released >= 0.5;
      // A track's effects switch together, but what was said of one of its
      // chains since stands.
      if (entry.key case FxChainTarget(:final address)) {
        for (final at in _looper.chainsWith(address)) {
          final said = _activationHolders[FxChainTarget(at)]?.values;
          if (said?.any((each) => each.order > order) ?? false) continue;
          powers[FxChainTarget(at)] = released >= 0.5;
        }
      }
    }
    for (final target in _parameterHolders.keys.whereType<FxParamTarget>()) {
      final released = _survivingMidiReleased(target);
      if (released != null) parameters[target] = released;
    }
    _fxPersistence.replace(powers: powers, parameters: parameters);
  }

  void _onOrdinaryFxWrite(Object target, double value) {
    final key = (#ordinary, target);
    if (target is FxBindingTarget) {
      (_activationHolders[target] ??= {})[key] = (
        value: value >= 0.5,
        order: ++_activationOrder,
      );
    } else if (target is ControlValueTarget) {
      (_parameterHolders[target] ??= {})[key] = (
        value: value,
        order: ++_activationOrder,
      );
    }
    _syncMidiDurableFx();
  }

  double? _readControlValue(ControlValueTarget target) => switch (target) {
    OwnedValueTarget() => _owned.read(target),
    // A turn builds on the last one, also while a Bounce holds it back.
    MixValueTarget() =>
      _mixSettings.waitingValue(target) ?? _live.value(target),
    _ => _live.value(target),
  };

  bool _controlValueResolves(
    ControlValueTarget target, {
    bool cleanup = false,
  }) => target is OwnedValueTarget
      ? _owned.resolves(target, cleanup: cleanup)
      : _live.valueResolves(target);

  _ControlOrigins _controlOrigins(Iterable<ControlValueTarget> targets) => (
    mix: _mixSettings.controllerOrigins(targets.whereType<MixValueTarget>()),
    owned: {
      for (final target in targets.whereType<OwnedValueTarget>())
        target: _owned.origin(target),
    },
  );

  /// Whether the origin captured for [target] still holds. An owned value
  /// needs one; a Mixer value is checked against its own topology revision
  /// only, so an unrelated topology change never drops it; any other target
  /// passes.
  bool _originCurrent(Object? target, _ControlOrigins origins) =>
      switch (target) {
        OwnedValueTarget() => switch (origins.owned[target]) {
          final origin? => _owned.originCurrent(target, origin),
          null => false,
        },
        MixValueTarget() => switch (origins.mix[target]) {
          final origin? => _mixSettings.controllerOriginsCurrent({
            target: origin,
          }),
          null => true,
        },
        _ => true,
      };

  void _supersedeParameterClaims(ControlValueTarget target) {
    _midiEngine.supersedeParameterClaims({target.canonicalString()});
    for (final entry in _midiTargets.entries.toList()) {
      if (entry.value == target) {
        _dropMidiHolder(entry.key, target, _midiHolderKeys[entry.key]);
      }
    }
    _parameterHolders.remove(target);
    for (final held in _externalHeldTargets.values) {
      held.remove(target);
    }
    for (final released in _externalMixReleased.values) {
      released.remove(target);
    }
    for (final released in _externalNumericReleases.values) {
      released.remove(target);
    }
  }

  void _retireMixBaseline(ControlValueTarget target) {
    _parameterHolders[target]?.removeWhere(
      (key, _) =>
          key is (Symbol, Object) &&
          (key.$1 == #ordinary || key.$1 == #retained),
    );
  }

  void _invalidateMixTargets(Set<MixValueTarget> targets) =>
      _invalidateValueTargets(targets);

  void _invalidateValueTargets(Set<ControlValueTarget> targets) {
    _midiEngine.invalidateTargets({
      for (final target in targets) target.canonicalString(),
    });
    for (final entry in _midiTargets.entries.toList()) {
      if (targets.contains(entry.value)) {
        _dropMidiHolder(entry.key, entry.value, _midiHolderKeys[entry.key]);
      }
    }
    targets.forEach(_parameterHolders.remove);
    for (final held in _externalHeldTargets.values) {
      held.removeAll(targets);
    }
    for (final released in _externalMixReleased.values) {
      released.removeWhere((target, _) => targets.contains(target));
    }
    for (final released in _externalNumericReleases.values) {
      released.removeWhere((target, _) => targets.contains(target));
    }
    // Only the sources mapping an invalidated target lose their baseline.
    for (final jack in PedalCtrlJack.values) {
      final mappings = state.pedalSetup.external.forJack(jack).expression;
      if (mappings.mappings.any((m) => targets.contains(m.target))) {
        _expressionRaw.remove(jack);
      }
    }
    final keys = {for (final target in targets) target.canonicalString()};
    _resetMidiDecoders(
      only: {
        for (final row in state.midiMappings.mappings)
          if (row.controls.any((control) => keys.contains(control.key)))
            row.source.device,
      },
    );
  }

  void _onOrdinaryMixValues(Map<MixValueTarget, double> values) {
    for (final entry in values.entries) {
      _onOrdinaryFxWrite(entry.key, entry.value);
    }
  }
}
