part of 'looper_repository.dart';

/// What a cleared track's Undo puts back, by lane.
typedef _ClearedChains =
    Map<
      int,
      ({
        List<TrackEffect> effects,
        bool chainEnabled,
        List<int> inheritedFrom,
        bool muted,
      })
    >;

/// What the repository remembers of one track that a Bounce replaces and the
/// engine does not give back: its lanes, routes, mix, mutes and chains.
class _BounceSide {
  const new({
    required this.lanes,
    required this.level,
    required this.pan,
    required this.levels,
    required this.images,
    required this.balances,
    required this.inputs,
    required this.routes,
    required this.recordedFrom,
    required this.mutes,
    required this.chains,
    required this.chainSwitches,
    required this.inheritedFrom,
    required this.printed,
    required this.trackChain,
    required this.trackChainOn,
    required this.clearRestore,
  });

  final int lanes;
  final double? level;
  final double? pan;
  final Map<int, double> levels;
  final Map<int, double> images;
  final Map<int, double> balances;
  final Map<int, int> inputs;
  final Map<int, int> routes;
  final Map<int, int> recordedFrom;
  final Map<int, bool> mutes;
  final Map<int, List<TrackEffect>> chains;
  final Map<int, bool> chainSwitches;
  final Map<int, List<int>> inheritedFrom;
  final Map<int, List<TrackEffect>> printed;
  final List<TrackEffect> trackChain;
  final bool trackChainOn;

  /// The chains and mutes of the take an earlier Clear left under this one.
  final _ClearedChains? clearRestore;

  /// Whether lane 1 is missing or records nothing, as the one an Undo leaves
  /// for its Redo does ([onLanes]).
  bool get _oneLane => lanes < 2 || inputs[1] == -1;

  /// The bounced side of this track: a stereo pair at unity, centred, with
  /// no chains and no mutes. Recording keeps its inputs: a track that had one
  /// lane records that same input on both, so an overdub plays centred.
  ///
  /// With [keepsTrack], for an import, the track keeps its level, its pan and
  /// its own chain: unlike a Bounce's render, a file carries none of them.
  _BounceSide bounced({bool keepsTrack = false}) {
    final count = lanes < 2 ? 2 : lanes;
    return _BounceSide(
      lanes: count,
      level: keepsTrack ? level : 1,
      pan: keepsTrack ? pan : 0,
      levels: {for (var lane = 0; lane < count; lane++) lane: 1},
      images: {...images, 0: -1, 1: 1},
      balances: {for (var lane = 0; lane < count; lane++) lane: 1},
      inputs: {...inputs, if (_oneLane) 1: inputs[0] ?? 0},
      routes: {...routes, if (_oneLane) 1: routes[0] ?? 3},
      recordedFrom: const {},
      mutes: const {},
      chains: const {},
      chainSwitches: const {},
      inheritedFrom: const {},
      printed: const {},
      trackChain: keepsTrack ? trackChain : const [],
      trackChainOn: !keepsTrack || trackChainOn,
      clearRestore: null,
    );
  }

  /// This side on a track that has [count] lanes. The engine keeps a lane the
  /// Redo still needs, so one this side did not have plays and records
  /// nothing.
  _BounceSide onLanes(int count) => count <= lanes
      ? this
      : _copyWith(
          lanes: count,
          levels: {...levels, for (var l = lanes; l < count; l++) l: 1},
          images: {...images, for (var l = lanes; l < count; l++) l: 0},
          balances: {...balances, for (var l = lanes; l < count; l++) l: 1},
          inputs: {...inputs, for (var l = lanes; l < count; l++) l: -1},
          routes: {...routes, for (var l = lanes; l < count; l++) l: 0},
        );

  /// This side with what an import leaves the player ([bounced]) as it is
  /// [now]: the track's level, pan, own chain, inputs and outputs. Only the
  /// take comes and goes with an import's Undo and Redo.
  _BounceSide keeping(_BounceSide now) {
    // The lane an Undo leaves has no output, also once it has an input.
    int? route(int lane) => switch (lane < now.lanes ? now.routes[lane] : 0) {
      0 => now.routes[0] ?? 3,
      final mask => mask,
    };
    return _copyWith(
      level: now.level ?? 1,
      pan: now.pan ?? 0,
      inputs: {
        ...inputs,
        for (var l = 0; l < math.min(_oneLane ? 1 : lanes, now.lanes); l++)
          l: ?now.inputs[l],
        // Both lanes of the take record the one input, as [bounced] has it.
        if (!_oneLane && now._oneLane) 1: now.inputs[0] ?? 0,
      },
      routes: {
        ...routes,
        for (var l = 0; l < lanes; l++)
          if (l == 0 || !_oneLane || routes[l] != 0) l: ?route(l),
      },
      trackChain: now.trackChain,
      trackChainOn: now.trackChainOn,
    );
  }

  _BounceSide _copyWith({
    int? lanes,
    double? level,
    double? pan,
    Map<int, double>? levels,
    Map<int, double>? images,
    Map<int, double>? balances,
    Map<int, int>? inputs,
    Map<int, int>? routes,
    List<TrackEffect>? trackChain,
    bool? trackChainOn,
  }) => _BounceSide(
    lanes: lanes ?? this.lanes,
    level: level ?? this.level,
    pan: pan ?? this.pan,
    levels: levels ?? this.levels,
    images: images ?? this.images,
    balances: balances ?? this.balances,
    inputs: inputs ?? this.inputs,
    routes: routes ?? this.routes,
    recordedFrom: recordedFrom,
    mutes: mutes,
    chains: chains,
    chainSwitches: chainSwitches,
    inheritedFrom: inheritedFrom,
    printed: printed,
    trackChain: trackChain ?? this.trackChain,
    trackChainOn: trackChainOn ?? this.trackChainOn,
    clearRestore: clearRestore,
  );

  /// The lane count, routing and mix, as the engine takes them with a Bounce.
  /// Its revision is unused: the Bounce's own receipt confirms it.
  EngineMixSettings topology(int channel) => EngineMixSettings(
    revision: 1,
    trackLevels: {channel: level ?? 1},
    laneCounts: {channel: lanes},
    lanes: {
      for (var l = 0; l < lanes; l++)
        (channel, l): (gain: levels[l] ?? 1, pan: pan ?? 0),
    },
    images: {
      for (var l = 0; l < lanes; l++)
        (channel, l): (gain: balances[l] ?? 1, pan: images[l] ?? 0),
    },
    laneInputs: {for (var l = 0; l < lanes; l++) (channel, l): inputs[l] ?? l},
    laneOutputs: {for (var l = 0; l < lanes; l++) (channel, l): routes[l] ?? 3},
  );

  void writeMix(_MixIntent intent, int channel) {
    intent.counts[channel] = lanes;
    _putRow(intent.trackLevels, channel, level);
    _putRow(intent.pans, channel, pan);
    _putLaneRows(intent.levels, channel, levels);
    _putLaneRows(intent.images, channel, images);
    _putLaneRows(intent.balances, channel, balances);
    _putLaneRows(intent.inputs, channel, inputs);
    _putLaneRows(intent.routes, channel, routes);
  }

  static void _putRow<V>(Map<int, V> rows, int channel, V? value) {
    if (value == null) {
      rows.remove(channel);
    } else {
      rows[channel] = value;
    }
  }
}

Map<int, V> _laneRows<V>(Map<(int, int), V> rows, int channel) => {
  for (final MapEntry(key: (track, lane), :value) in rows.entries)
    if (track == channel) lane: value,
};

void _putLaneRows<V>(Map<(int, int), V> rows, int channel, Map<int, V> lanes) {
  rows
    ..removeWhere((key, _) => key.$1 == channel)
    ..addAll({
      for (final MapEntry(key: lane, :value) in lanes.entries)
        (channel, lane): value,
    });
}

/// What a track held before one Bounce or import, or before its Undo.
typedef _BounceStep = ({_BounceSide side, bool import});

/// The chains a Bounce Undo or Redo puts back, ready for the engine.
typedef _BounceChains = ({
  List<FxRecipe> lanes,
  FxRecipe track,
  Map<int, List<TrackEffect>> laneEffects,
  List<TrackEffect> trackEffects,
  Map<int, Map<String, PluginSlotHandle>> handles,
  List<PluginSlotHandle> prepared,
});

extension _Bounce on LooperRepository {
  _BounceSide _bounceSide(int channel) => _BounceSide(
    lanes: laneCount(channel),
    level: _trackVolume[channel],
    pan: _trackPan[channel],
    levels: _laneRows(_laneVolume, channel),
    images: _laneRows(_laneBasePan, channel),
    balances: _laneRows(_laneBalance, channel),
    inputs: _laneRows(_laneInput, channel),
    routes: _laneRows(_laneOutput, channel),
    recordedFrom: _laneRows(_laneSource, channel),
    mutes: _laneRows(_laneMute, channel),
    chains: _laneRows(_laneEffects, channel),
    chainSwitches: _laneRows(_laneChainEnabled, channel),
    inheritedFrom: _laneRows(_laneChainMeta, channel),
    printed: _laneRows(_lanePrinted, channel),
    trackChain: _trackEffects[channel] ?? const [],
    trackChainOn: trackChainEnabled(channel),
    clearRestore: _clearRestore[channel],
  );

  /// Remembers [side] as what track [channel] is now: the engine has just
  /// applied it.
  void _adoptBounceSide(
    int channel,
    _BounceSide side, {
    _BounceChains? chains,
  }) {
    // A mix edit still in flight, or owed, carries the whole vector: it must
    // not bring this track's old rows back when it lands.
    final next = _mixIntent();
    for (final intent in {next, ?_mix.pending, _mix.restart}) {
      side.writeMix(intent, channel);
    }
    final solos = _engine.snapshot().tracks;
    for (final track in _bounceTracks) {
      if (track >= solos.length) continue;
      // The engine passes a cleared source's solo to the result and back.
      for (final intent in {next, ?_mix.pending, _mix.restart}) {
        intent.solos[track] = solos[track].solo;
      }
    }
    final touched = {
      ..._laneRows(_laneEffects, channel).keys,
      ..._laneRows(_laneChainEnabled, channel).keys,
      ..._laneRows(_laneMute, channel).keys,
      ...side.chains.keys,
      ...side.chainSwitches.keys,
      ...side.mutes.keys,
    };
    _acceptMix(next);
    if (!_mix.recoveryRequired) _mix.adopt(next);
    _putLaneRows(_laneSource, channel, side.recordedFrom);
    _putLaneRows(_laneMute, channel, side.mutes);
    // The engine puts a mute back as an ordinary one, also one Stop made.
    _stopMuted.removeWhere((key, _) => key.$1 == channel);
    _putLaneRows(_laneEffects, channel, chains?.laneEffects ?? side.chains);
    _putLaneRows(_laneChainEnabled, channel, side.chainSwitches);
    _putLaneRows(_laneChainMeta, channel, side.inheritedFrom);
    _putLaneRows(_lanePrinted, channel, side.printed);
    final track = chains?.trackEffects ?? side.trackChain;
    if (track.isEmpty) {
      _trackEffects.remove(channel);
    } else {
      _trackEffects[channel] = track;
    }
    if (side.trackChainOn) {
      _trackChainEnabled.remove(channel);
    } else {
      _trackChainEnabled[channel] = false;
    }
    _laneSlots.removeWhere((key, _) => key.$1 == channel);
    _fxSlots.removeWhere(
      (key, _) =>
          key.$2 == channel &&
          (key.$1 == FxOwner.lane || key.$1 == FxOwner.track),
    );
    for (final MapEntry(key: lane, value: handles)
        in (chains?.handles ?? const <int, Map<String, PluginSlotHandle>>{})
            .entries) {
      _fxSlots[(FxOwner.lane, channel, lane)] = handles;
      for (final (index, fx) in (_laneEffects[(channel, lane)] ?? []).indexed) {
        final handle = handles[fx.slotId];
        if (handle != null) _laneSlots[(channel, lane, index)] = handle;
      }
    }
    // The Bounce installed the chains itself, without a recipe revision.
    _fxPending.removeWhere(
      (key, _) =>
          key.$2 == channel &&
          (key.$1 == FxOwner.lane || key.$1 == FxOwner.track),
    );
    if (side.clearRestore case final chains?) {
      _clearRestore[channel] = chains;
    } else {
      _clearRestore.remove(channel);
    }
    _waveforms.remove(channel);
    for (final lane in touched) {
      onLaneChainChanged?.call(channel, lane);
    }
    onTrackChainChanged?.call(channel);
    onMixAdopted?.call(channel);
  }

  /// Track [channel] was cleared as a Bounce's source: the bookkeeping of a
  /// player's Clear, whose restore point the Bounce holds.
  void _bounceClearedSource(int channel) {
    _bounceCleared[channel] = ++_bounceRevision;
    _pendingClearUndo.remove(channel);
    _restoreFxStaged.remove(channel);
    _snapshotForClearRestore(channel);
    _dropTakeState(channel);
  }

  /// Forgets the Bounces a new recording on their own track replaced: that
  /// track holds audio and no Undo.
  void _dropLostBounces(EngineSnapshot snapshot) {
    if (_bouncesIn.isEmpty) return;
    bool lost(int channel) {
      final track = snapshot.tracks.elementAtOrNull(channel);
      return track != null &&
          track.state != engine.TrackState.empty &&
          track.undoDepth == 0 &&
          !_bounceTracks.contains(channel) &&
          // The engine files what it has just finished before it answers this.
          _engine.bounceGroup(channel: channel, redo: false) == null;
    }

    _bouncesIn.removeWhere((bounce) => lost(bounce.destination));
  }

  Future<BounceOutcome> _finishBounce(
    RenderJob job, {
    required BounceRecord record,
    required bool Function() cancelled,
  }) async {
    final BounceRecord(:render, :destination, :keepSources) = record;
    const dropped = BounceOutcome(result: EngineResult.ok, cancelled: true);
    try {
      final rendered = await job.outcome;
      if (rendered.cancelled || cancelled()) return dropped;
      if (!rendered.result.isOk) return BounceOutcome(result: rendered.result);
      final sources = keepSources
          ? const <int>{}
          : render.sources.difference({destination});
      final ready = await _reserveBounce({destination, ...sources});
      if (!ready.isOk) return BounceOutcome(result: ready);
      if (cancelled()) {
        _bounceTracks = const {};
        return dropped;
      }
      _bounceJob = job;
      final result = await _admitBounce(
        () => _engine.bounce(
          BounceRequest(
            job: job.id,
            destination: destination,
            keepSources: keepSources,
            topology: _bounceSide(destination).bounced().topology(destination),
          ),
        ),
        landed: () {
          final was = _bounceSide(destination);
          _adoptBounceSide(destination, was.bounced());
          (_bounceUndo[destination] ??= []).add((side: was, import: false));
          _bounceRedo.remove(destination);
          _bouncesIn.add(record);
          _bouncesOut.removeWhere((old) => old.destination == destination);
          _bounceTracks = const {};
          sources.forEach(_bounceClearedSource);
        },
      );
      return !result.isOk && cancelled()
          ? dropped
          : BounceOutcome(result: result);
    } finally {
      if (identical(_bounceJob, job)) _bounceJob = null;
      job.release();
    }
  }

  /// Whether [next] changes what a track in [_bounceTracks] plays through.
  bool _changesBounced(_MixIntent next) {
    final old = _mixIntent();
    final paired = {...old.input.pairs.keys, ...next.input.pairs.keys}.where(
      (lower) =>
          old.input.pairs.containsKey(lower) !=
          next.input.pairs.containsKey(lower),
    );
    return _bounceTracks.any((ch) {
      final count = next.counts[ch] ?? 1;
      if (count != (old.counts[ch] ?? 1) ||
          (next.trackLevels[ch] ?? 1) != (old.trackLevels[ch] ?? 1) ||
          (next.solos[ch] ?? false) != (old.solos[ch] ?? false)) {
        return true;
      }
      for (var lane = 0; lane < kMaxLanes; lane++) {
        final key = (ch, lane);
        final input = next.inputs[key] ?? lane;
        if (input != (old.inputs[key] ?? lane) ||
            (next.routes[key] ?? 3) != (old.routes[key] ?? 3) ||
            next.laneMix(key) != old.laneMix(key) ||
            next.laneImage(key) != old.laneImage(key) ||
            lane < count &&
                paired.any((lower) => input == lower || input == lower + 1)) {
          return true;
        }
      }
      return false;
    });
  }

  /// The player's Mute or Clear on one of [tracks] goes before a Bounce on
  /// its way to it: the Bounce ends with [EngineResult.tracksChanged]. False
  /// when nothing is in the way, and the caller acts now; true when the
  /// engine has the Bounce, and [act] runs as soon as it answers.
  bool _goesBeforeBounce(Set<int> tracks, void Function() act) {
    final held = tracks.where(_bounceTracks.contains).firstOrNull;
    if (held == null) return false;
    if (!_bounceSent) {
      _bounceTracks = const {};
      return false;
    }
    // One that went in just before cannot be withdrawn; [act] then applies to
    // what it left.
    _engine.withdrawBounce(channel: held);
    _afterBounce.add(act);
    return true;
  }

  /// [_goesBeforeBounce] for a mute of [lanes], which reads as done at once.
  /// One that changes nothing leaves the Bounce alone.
  bool _muteGoesFirst(
    int channel,
    List<int> lanes,
    void Function() act, {
    required bool muted,
  }) {
    if (!_bounceTracks.contains(channel)) return false;
    if (lanes.every((lane) => laneMuted(channel, lane) == muted)) return true;
    if (!_goesBeforeBounce({channel}, act)) return false;
    for (final lane in lanes) {
      _mutesAfterBounce[(channel, lane)] = muted;
    }
    return true;
  }

  /// Lets the Bounce's tracks go, and does what the player asked meanwhile.
  void _endBounce() {
    _bounceSent = false;
    _bounceFx = null;
    _bounceTracks = const {};
    final acts = _afterBounce.toList();
    _afterBounce.clear();
    _mutesAfterBounce.clear();
    for (final act in acts) {
      act();
    }
  }

  /// Holds [tracks] for a Bounce and waits for what is still on its way to
  /// them, so the engine and the remembered rig agree on what it replaces.
  Future<EngineResult> _reserveBounce(Set<int> tracks) async {
    if (_transportReserved || _bounceTracks.isNotEmpty) {
      return EngineResult.notReady;
    }
    _settlePendingClearUndos();
    // A Clear's Undo still waiting would land its chains on the result.
    if (tracks.any(
      (track) =>
          _pendingClearUndo.contains(track) ||
          _pendingClearGroupUndo.contains(track),
    )) {
      return EngineResult.notReady;
    }
    _bounceTracks = tracks;
    // A Record press the engine refused as busy is owed one retry: on a track
    // this clears, that would record over the cleared take unasked.
    if (tracks.contains(_recordRetry?.channel)) _recordRetry = null;
    final generation = _mixGeneration;
    await _mix.settle();
    final chains = await settleFxRecipes();
    if (generation != _mixGeneration) return EngineResult.notReady;
    // The player muted or cleared one of them first.
    if (!identical(_bounceTracks, tracks)) return EngineResult.tracksChanged;
    // An edit made meanwhile leaves these tracks alone.
    if (_transportReserved ||
        _mix.recoveryRequired ||
        !chains.isOk ||
        _pendingImages.keys.any(tracks.contains)) {
      _bounceTracks = const {};
      return EngineResult.notReady;
    }
    return EngineResult.ok;
  }

  /// Sends one Bounce motion. [landed] runs as the engine's answer is read,
  /// before anything else sees the rig, and [refused] when nothing changed.
  Future<EngineResult> _admitBounce(
    RequestAdmission Function() send, {
    required void Function() landed,
    void Function()? refused,
  }) {
    // The rig was replaced since the tracks were held.
    if (_bounceTracks.isEmpty || _transportReserved) {
      _bounceTracks = const {};
      refused?.call();
      return Future.syncValue(EngineResult.notReady);
    }
    void settle(EngineResult result) {
      if (result.isOk) {
        landed();
        _endBounce();
        _admitRig(release: true);
      } else {
        refused?.call();
        _endBounce();
      }
    }

    late final RequestAdmission admission;
    final outcome = _requestReceipt(
      () => admission = send(),
      timeout: LooperRepository._bounceTimeout,
      settled: settle,
    );
    if (admission.result.isOk) {
      _bounceSent = _bounceTracks.isNotEmpty;
    } else {
      settle(admission.result.toRepo);
    }
    return outcome;
  }

  /// Tells the player why a Bounce's Undo or Redo changed nothing. The press
  /// was accepted before the engine answered, so no refusal is silent.
  EngineResult _reportBounceRecovery(
    EngineResult result, {
    required bool redo,
  }) {
    if (!result.isOk && !_recoveryRefusals.isClosed) {
      _recoveryRefusals.add(
        RecoveryRefusal(
          action: redo ? RecoveryAction.redo : RecoveryAction.undo,
          result: result,
        ),
      );
    }
    return result;
  }

  /// Undoes or redoes the Bounce [step], its cleared sources included.
  Future<EngineResult> _recoverBounce(
    BounceGroup step, {
    required bool redo,
  }) async {
    if (!step.whole) {
      return _reportBounceRecovery(EngineResult.tracksChanged, redo: redo);
    }
    final destination = step.destination;
    final sources = step.sources;
    if (_transportReserved || _bounceTracks.isNotEmpty) {
      return _reportBounceRecovery(EngineResult.notReady, redo: redo);
    }
    // The sources' chains go back before their takes sound, as for a Clear.
    if (!redo) sources.forEach(_stageClearUndoFx);
    void unstage() {
      if (!redo) sources.forEach(_cancelStagedClearUndoFx);
    }

    final ready = await _reserveBounce({destination, ...sources});
    if (!ready.isOk) {
      unstage();
      return _reportBounceRecovery(ready, redo: redo);
    }
    final from = redo ? _bounceRedo : _bounceUndo;
    final to = redo ? _bounceUndo : _bounceRedo;
    final last = from[destination]?.lastOrNull;
    final import = last?.import ?? false;
    final current = _bounceSide(destination);
    final held = last?.side ?? current;
    final side = (import ? held.keeping(current) : held).onLanes(
      laneCount(destination),
    );
    final chains = _bounceChains(destination, side);
    return _reportBounceRecovery(
      await _admitBounce(
        () {
          // The notes give way before the engine can run them (SEG-341).
          _bounceFx = _bounceFxOf(destination, side, chains);
          _fitNotes();
          final admission = _engine.recoverBounce(
            BounceRecovery(
              destination: destination,
              redo: redo,
              topology: side.topology(destination),
              laneFx: chains.lanes,
              trackFx: chains.track,
            ),
          );
          if (!admission.result.isOk) {
            chains.prepared.forEach(_engine.discardPreparedPlugin);
          }
          return admission;
        },
        landed: () {
          final was = _bounceSide(destination);
          _adoptBounceSide(destination, side, chains: chains);
          if (from[destination]?.isNotEmpty ?? false) {
            from[destination]!.removeLast();
          }
          (to[destination] ??= []).add((side: was, import: import));
          final here = redo ? _bouncesOut : _bouncesIn;
          final there = redo ? _bouncesIn : _bouncesOut;
          // An import has no record: one here is another Bounce's.
          final at = import
              ? -1
              : here.lastIndexWhere(
                  (bounce) => bounce.destination == destination,
                );
          if (at >= 0) there.add(here.removeAt(at));
          _bounceTracks = const {};
          sources.forEach(redo ? _bounceClearedSource : _restoreClearedTake);
        },
        refused: unstage,
      ),
      redo: redo,
    );
  }

  /// [chains] and their switches, by address.
  ({Map<FxAddress, List<TrackEffect>> chains, Map<FxAddress, bool> switches})
  _bounceFxOf(int channel, _BounceSide side, _BounceChains chains) {
    FxAddress at(int lane) =>
        FxAddress(stage: FxStage.loop, index: channel, lane: lane);
    final track = FxAddress(stage: FxStage.track, index: channel);
    return (
      chains: {
        for (var lane = 0; lane < side.lanes; lane++)
          at(lane): chains.laneEffects[lane] ?? const [],
        track: chains.trackEffects,
      },
      switches: {
        for (var lane = 0; lane < side.lanes; lane++)
          at(lane): side.chainSwitches[lane] ?? true,
        track: side.trackChainOn,
      },
    );
  }

  /// [side]'s chains as the engine takes them, its plugins loaded.
  _BounceChains _bounceChains(int channel, _BounceSide side) {
    final prepared = <PluginSlotHandle>[];
    final laneEffects = <int, List<TrackEffect>>{};
    final handles = <int, Map<String, PluginSlotHandle>>{};
    final lanes = <FxRecipe>[];
    FxRecipe recipe(
      FxOwner owner,
      int lane,
      List<TrackEffect> effects, {
      required bool on,
    }) {
      final built = _buildFxSlots(
        owner: owner,
        effects: effects,
        // The chain it replaces is another take's: nothing to reuse.
        reusable: const {},
        reused: const {},
        allowUnavailable: true,
        prepared: prepared,
      );
      if (owner == FxOwner.lane) {
        if (effects.isNotEmpty) laneEffects[lane] = built.effects;
        handles[lane] = built.handles;
      }
      return FxRecipe(
        slots: built.slots,
        preCount: fxPreCount(effects),
        enabled: on,
      );
    }

    for (var lane = 0; lane < side.lanes; lane++) {
      lanes.add(
        recipe(
          FxOwner.lane,
          lane,
          side.chains[lane] ?? const [],
          on: side.chainSwitches[lane] ?? true,
        ),
      );
    }
    return (
      lanes: lanes,
      track: recipe(FxOwner.track, 0, side.trackChain, on: side.trackChainOn),
      laneEffects: laneEffects,
      // Plugins do not run on a track's bus, so nothing loads there.
      trackEffects: side.trackChain,
      handles: handles,
      prepared: prepared,
    );
  }
}
