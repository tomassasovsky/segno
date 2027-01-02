import 'dart:async';

import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/fx_trial.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:settings_repository/settings_repository.dart';

/// Result of an FX edit after native admission and persistence.
enum FxEditStatus {
  /// The edit was accepted and saved.
  applied,

  /// The requested order or value was already current.
  unchanged,

  /// The target or native admission refused the edit.
  refused,

  /// The edit would add more processing than the audio thread has left
  /// ([LooperRepository.fxRoomNs]); nothing changed.
  overBudget,

  /// The page's destination, the session or the engine's life changed before
  /// completion.
  stale,

  /// Audio accepted the edit, but durable storage still needs a retry.
  unsaved,
}

/// A chain edit's outcome, including the stable identity of an added group.
final class FxEditResult {
  /// Creates an [FxEditResult]. An applied or unsaved edit is [committed];
  /// a stale one is when [chainCommitted] says the chain was written and
  /// confirmed before the destination moved on.
  const new(
    this.status, {
    this.groupId,
    this.before,
    this.after,
    bool chainCommitted = false,
  }) : committed =
           chainCommitted ||
           status == FxEditStatus.applied ||
           status == FxEditStatus.unsaved;

  /// The outcome of the edit.
  final FxEditStatus status;

  /// Whether the new chain is live on the engine, whatever [status] the page
  /// is told: a chain written and confirmed while the player moved to another
  /// destination is [FxEditStatus.stale] for the page and still committed.
  final bool committed;

  /// New group identity when this was an addition.
  final String? groupId;

  /// The chain from before a [committed] edit of its entries, which
  /// [FxEdits.restoreChain] puts back.
  final List<TrackEffect>? before;

  /// The chain a [committed] edit of its entries made, which
  /// [FxEdits.restoreChain] tells later changes from.
  final List<TrackEffect>? after;
}

/// How an edit changed the entries of one chain, which
/// [FxEdits.restoreChains] puts back.
typedef FxChainChange = ({
  FxAddress address,
  List<TrackEffect> before,
  List<TrackEffect> after,
});

/// The outcome of an edit of several chains, and what it changed of each: all
/// that it had to, or nothing.
typedef FxBoardResult = ({FxEditStatus status, List<FxChainChange> changes});

typedef _Proposal = ({List<TrackEffect> entries, String? groupId});
typedef _ChainWrite = ({
  FxAddress address,
  List<TrackEffect> live,
  List<TrackEffect> next,
});

/// A chain with a library choice on it: its entries, the added group's
/// stable identity, and how to take it off again if it is only a trial.
typedef FxAddition = ({
  List<TrackEffect> entries,
  String? groupId,
  FxTrial trial,
});

/// What switching pedals on or off did.
final class FxSwitchResult {
  /// Creates an [FxSwitchResult].
  const new({required this.outcomes, this.back = const []});

  /// The outcome of each switch tried, in order.
  final List<FxEditResult> outcomes;

  /// The steps that put every switch back, in the order to take them. Empty
  /// when nothing changed, or when what changed was put back already.
  final List<FxEditResult Function()> back;

  /// The whole edit's outcome: that of the first switch that was not let
  /// through, else [FxEditStatus.applied] when any changed.
  FxEditStatus get status {
    var status = FxEditStatus.unchanged;
    for (final outcome in outcomes) {
      if (!outcome.committed && outcome.status != FxEditStatus.unchanged) {
        return outcome.status;
      }
      if (outcome.committed) status = outcome.status;
    }
    return status;
  }
}

/// Every edit of an effect chain, whoever asks for it: a page through its
/// `FxCubit`, or an owner with no page.
///
/// It weighs, writes and saves one edit against the current rig, and refuses
/// while a session change is under way. The repository remains authoritative;
/// this keeps no chain copy, so owners editing one chain do not undo each
/// other.
class FxEdits {
  /// Creates [FxEdits] over the live rig, saving through the shared queue.
  new({
    required this._looper,
    required this._settings,
    required this._persistence,
  });

  final LooperRepository _looper;
  final SettingsRepository _settings;
  final FxChainPersistence _persistence;

  final _trialsEnded = StreamController<FxAddress>.broadcast(sync: true);

  /// Each chain that was written or kept as its own, so that no trial which
  /// played there is one any more, whoever made the edit.
  Stream<FxAddress> get trialsEnded => _trialsEnded.stream;

  /// Ends [trialsEnded].
  Future<void> close() => _trialsEnded.close();

  void _announceNoTrial(FxAddress address) {
    if (!_trialsEnded.isClosed) _trialsEnded.add(address);
  }

  /// Reads an editable destination, including its empty default chain. The
  /// binding lookup deliberately omits default chains, so it cannot answer
  /// whether a valid empty track, part, or input can receive a new effect.
  List<TrackEffect>? chainAt(FxAddress address) {
    final rig = _looper.state;
    final index = address.index;
    final trackExists = rig.tracks.any((track) => track.channel == index);
    return switch (address.stage) {
      FxStage.input =>
        !_persistence.inputRestoreFailed && _isLiveInput(rig, index)
            ? _chainOf(address)
            : null,
      FxStage.loop =>
        trackExists &&
                address.lane != null &&
                address.lane! >= 0 &&
                address.lane! < _looper.laneCount(index)
            ? _chainOf(address)
            : null,
      FxStage.track => trackExists ? _chainOf(address) : null,
      FxStage.allTracks => index == 0 ? _chainOf(address) : null,
      FxStage.output =>
        index >= 0 && index < rig.outputBusCount ? _chainOf(address) : null,
    };
  }

  /// The chain the rig remembers at [address], also while the audio is
  /// closed.
  List<TrackEffect> _chainOf(FxAddress address) => switch (address.stage) {
    FxStage.input => _looper.monitorEffects(address.index),
    FxStage.loop => _looper.laneEffects(address.index, address.lane!),
    FxStage.track => _looper.trackEffects(address.index),
    FxStage.allTracks => _looper.allTracksEffects,
    FxStage.output => _looper.outputEffects(address.index),
  };

  /// [chainAt] for an edit. None is made during a session change: the chain
  /// belongs to the session on its way out, and a save would wait for the next.
  List<TrackEffect>? _editable(FxAddress address) =>
      _persistence.sessionTransitionActive ? null : chainAt(address);

  /// Whether [index] is a live source the rig has: a jack of the open device
  /// that is not a loopback capture, or an instrument slot that holds an
  /// instrument (#1197). A removed instrument has no live chain to edit.
  static bool _isLiveInput(LooperState rig, int index) {
    if (index < 0) return false;
    if (index < kMaxChannels) {
      return index < rig.status.inputChannels &&
          (rig.status.excludedInputMask & (1 << index)) == 0;
    }
    return rig.liveSources.any(
      (source) =>
          source.source == index && source.kind == LiveSourceKind.instrument,
    );
  }

  bool _sameRig(int generation, int session) =>
      _looper.mixGeneration == generation && _looper.sessionRevision == session;

  /// With [allowUnavailable], a plugin that does not load again is kept
  /// silent, and the rest of [chain] plays.
  EngineResult _replaceChain(
    FxAddress address,
    List<TrackEffect> chain, {
    bool allowUnavailable = false,
  }) => switch (address.stage) {
    FxStage.input => _looper.setMonitorEffects(
      input: address.index,
      effects: chain,
      allowUnavailable: allowUnavailable,
    ),
    FxStage.loop => _looper.setLaneEffects(
      channel: address.index,
      lane: address.lane!,
      effects: chain,
      allowUnavailable: allowUnavailable,
    ),
    FxStage.track => _looper.setTrackEffects(
      channel: address.index,
      effects: chain,
      allowUnavailable: allowUnavailable,
    ),
    FxStage.allTracks => _looper.setAllTracksEffects(
      effects: chain,
      allowUnavailable: allowUnavailable,
    ),
    FxStage.output => _looper.setOutputEffects(
      bus: address.index,
      effects: chain,
      allowUnavailable: allowUnavailable,
    ),
  };

  Future<FxEditResult> _editChain(
    FxAddress address,
    _Proposal? Function(List<TrackEffect> current) change,
  ) async {
    final (:status, :groupId, :changes) = await _editChains({address: change});
    final made = changes.firstOrNull;
    return FxEditResult(
      status,
      groupId: groupId,
      before: made?.before,
      after: made?.after,
      chainCommitted: made != null,
    );
  }

  /// Edits several chains as one. All are written before the first wait, so
  /// nothing comes between them, and none is when one is not let through.
  Future<({FxEditStatus status, String? groupId, List<FxChainChange> changes})>
  _editChains(
    Map<FxAddress, _Proposal? Function(List<TrackEffect> current)> edits,
  ) async {
    final generation = _looper.mixGeneration;
    final session = _looper.sessionRevision;
    final writes = <_ChainWrite>[];
    final changes = <FxChainChange>[];
    String? groupId;
    for (final MapEntry(key: address, value: change) in edits.entries) {
      final live = _editable(address);
      // A trial is not part of the chain: an edit is made to what is, and
      // writing it takes the trial off.
      final current = live == null
          ? null
          : _persistence.withoutTrials(address, live);
      final proposed = current == null ? null : change(current);
      if (proposed == null || proposed.entries.length > kTrackEffectMax) {
        return (
          status: FxEditStatus.refused,
          groupId: null,
          changes: const <FxChainChange>[],
        );
      }
      if (identical(proposed.entries, live)) continue;
      groupId ??= proposed.groupId;
      writes.add((address: address, live: live!, next: proposed.entries));
      changes.add((
        address: address,
        before: current!,
        after: proposed.entries,
      ));
    }
    final failed = writes.isEmpty
        ? FxEditStatus.unchanged
        : await _writeChains(
            writes,
            onConfirmed: () {
              for (final (:address, live: _, next: _) in writes) {
                _persistence.retainConfirmed(address, _settings);
              }
            },
          );
    if (failed != null) {
      return (status: failed, groupId: null, changes: const <FxChainChange>[]);
    }
    final saves = await Future.wait([
      for (final write in writes)
        _save(
          write.address,
          groupId: groupId,
          stale: () => !_sameRig(generation, session),
        ),
    ]);
    return (
      status: saves
          .map((save) => save.status)
          .firstWhere(
            (status) => status != FxEditStatus.applied,
            orElse: () => FxEditStatus.applied,
          ),
      groupId: groupId,
      changes: changes,
    );
  }

  /// Puts what is next on the engine in place of what is live at each address
  /// of [writes] and waits for the audio callback to take it: null once it
  /// has, else why it did not. The trials the new chains leave out are over
  /// then; [trial] is the one that the only write carries, if any. [weigh] is
  /// false for a write that only takes a trial off: the chain from before it
  /// always comes back, even when the room it had was used meanwhile.
  Future<FxEditStatus?> _writeChains(
    List<_ChainWrite> writes, {
    FxTrial? trial,
    void Function()? onConfirmed,
    bool weigh = true,
  }) async {
    final generation = _looper.mixGeneration;
    final session = _looper.sessionRevision;
    // Admission (#887, Architecture 10): an edit that adds processing must
    // fit what is left; one that removes it always lands.
    if (weigh && _overRoom(writes)) return FxEditStatus.overBudget;
    // What gives room goes first, so the rig is never over on the way.
    final ordered = writes.length == 1
        ? writes
        : [
            ...writes.where((write) => _growthOf([write]) <= 0),
            ...writes.where((write) => _growthOf([write]) > 0),
          ];
    final ended = [
      for (final write in writes) _persistence.trialsAt(write.address),
    ];
    // A chain of its own goes back when its edit fails. A trial, which no
    // save writes, is taken off by its page.
    final goesBack = trial == null && weigh;
    final written = <_ChainWrite>[];
    final ticket = _persistence.beginPending();
    var confirmed = false;
    try {
      // Marked before it is on the chain, so no save can catch it unmarked.
      if (trial != null) {
        _persistence.beginTrial(writes.single.address, trial);
      }
      for (final write in ordered) {
        if (_replaceChain(write.address, write.next).isOk) {
          written.add(write);
          continue;
        }
        if (trial != null) _persistence.endTrials(write.address, [trial]);
        return FxEditStatus.refused;
      }
      confirmed = await _taken(generation, session);
      if (confirmed) {
        for (final (index, write) in writes.indexed) {
          _persistence.endTrials(write.address, ended[index]);
        }
        onConfirmed?.call();
      }
    } on Object {
      return FxEditStatus.refused;
    } finally {
      try {
        if (!confirmed && goesBack) await _putBack(written, session);
      } on Object {
        // The answer is that the edit failed either way.
      }
      _persistence.finishPending(ticket);
    }
    if (!_sameRig(generation, session)) return FxEditStatus.stale;
    if (!confirmed) return FxEditStatus.refused;
    if (trial == null) {
      for (final write in writes) {
        _announceNoTrial(write.address);
      }
    }
    return null;
  }

  /// Whether the audio callback took all that was written, on the same rig.
  Future<bool> _taken(int generation, int session) async {
    final applied = await _looper.settleFxRecipes(
      waitForCallback: true,
      cancelled: () => !_sameRig(generation, session),
    );
    return applied.isOk && _sameRig(generation, session);
  }

  /// Takes [written] back, in the order that gives room first, on whatever
  /// audio the [session] now has: it replays the chains when it opens again.
  /// What was turned or switched on them meanwhile stays.
  Future<void> _putBack(List<_ChainWrite> written, int session) async {
    // Nothing to wait for: the refusal is answered at once.
    if (written.isEmpty) return;
    var left = written.reversed.toList();
    for (var tries = 0; left.isNotEmpty && tries < _backTries; tries++) {
      if (tries > 0) await Future<void>.delayed(_backWait);
      // A chain takes nothing while its last recipe is on its way.
      await _looper.settleFxRecipes(
        waitForCallback: true,
        cancelled: () => _looper.sessionRevision != session,
      );
      if (_looper.sessionRevision != session) return;
      left = [
        for (final write in left)
          if (!_goBack(write)) write,
      ];
    }
    await _looper.settleFxRecipes(
      waitForCallback: true,
      cancelled: () => _looper.sessionRevision != session,
    );
  }

  static const _backTries = 64;
  static const _backWait = Duration(milliseconds: 8);

  /// Whether the chain of [write] is what it was before.
  bool _goBack(_ChainWrite write) => _replaceChain(
    write.address,
    fxRestored(write.live, _chainOf(write.address), after: write.next),
    allowUnavailable: true,
  ).isOk;

  /// Saves the confirmed chain at [address], as the edit's outcome.
  Future<FxEditResult> _save(
    FxAddress address, {
    required String? groupId,
    required bool Function() stale,
    List<TrackEffect>? before,
    List<TrackEffect>? after,
  }) async {
    try {
      await _persistence.saveConfirmed(address, _settings);
    } on Object {
      return FxEditResult(
        FxEditStatus.unsaved,
        groupId: groupId,
        before: before,
        after: after,
      );
    }
    if (stale()) {
      return FxEditResult(
        FxEditStatus.stale,
        groupId: groupId,
        before: before,
        after: after,
        chainCommitted: true,
      );
    }
    return FxEditResult(
      FxEditStatus.applied,
      groupId: groupId,
      before: before,
      after: after,
    );
  }

  /// What adding [choice] would make of the chain at [address]: inside the
  /// rack [rackId] when one is named, else at the end with [placement], or in
  /// place of the rack already built from the same factory preset. Null when
  /// it cannot be added.
  FxAddition? addition(
    FxAddress address,
    FxLibraryChoice choice, {
    required FxPlacement placement,
    String? rackId,
  }) {
    final live = _editable(address);
    if (live == null) return null;
    final current = _persistence.withoutTrials(address, live);
    final sameRack = rackId == null && choice is FxRackChoice
        ? fxRackFromPreset(current, choice.preset.id)?.rack
        : null;
    final addition = rackId != null
        ? _intoRack(current, rackId, choice)
        : sameRack != null
        ? _inPlaceOf(current, sameRack.id, choice)
        : _atEnd(current, choice, placement);
    return addition == null || addition.entries.length > kTrackEffectMax
        ? null
        : addition;
  }

  /// The trials playing at [address].
  List<FxTrial> trialsAt(FxAddress address) => _persistence.trialsAt(address);

  /// Plays [addition] live on the chain at [address] without adding it. It
  /// takes the place of a trial already playing, and no save writes it.
  Future<FxEditResult> playTrial(FxAddress address, FxAddition addition) async {
    final live = _editable(address);
    if (live == null) return const FxEditResult(FxEditStatus.refused);
    final failed = await _writeChains([
      (address: address, live: live, next: addition.entries),
    ], trial: addition.trial);
    return failed == null
        ? FxEditResult(FxEditStatus.applied, groupId: addition.groupId)
        : FxEditResult(failed);
  }

  /// Takes the trials at [address] off its chain, which is then as it was
  /// before. A session change does not hold this up.
  Future<FxEditResult> stopTrials(FxAddress address) async {
    final live = chainAt(address);
    if (live == null) return const FxEditResult(FxEditStatus.refused);
    final current = _persistence.withoutTrials(address, live);
    if (identical(current, live)) {
      _persistence.endTrials(address, _persistence.trialsAt(address));
      _announceNoTrial(address);
      return const FxEditResult(FxEditStatus.unchanged);
    }
    final failed = await _writeChains([
      (address: address, live: live, next: current),
    ], weigh: false);
    return FxEditResult(failed ?? FxEditStatus.applied);
  }

  /// Makes [trial], the one playing at [address], part of the chain as it
  /// sounds now and with no change to the audio; null when it is not the one
  /// playing there. [groupId] is the added group's identity.
  Future<FxEditResult>? keepTrial(
    FxAddress address,
    FxTrial trial, {
    required String? groupId,
  }) {
    if (_persistence.trialsAt(address).singleOrNull != trial) return null;
    final live = _editable(address);
    if (live == null ||
        identical(_persistence.withoutTrials(address, live), live)) {
      return null;
    }
    final generation = _looper.mixGeneration;
    final session = _looper.sessionRevision;
    _persistence.endTrials(address, [trial]);
    _announceNoTrial(address);
    return _save(
      address,
      groupId: groupId,
      stale: () => !_sameRig(generation, session),
    );
  }

  /// Whether [next] would add more processing at [address] than is left
  /// ([LooperRepository.fxRoomNs]). An edit that removes processing always
  /// fits.
  bool _overBudget(
    FxAddress address,
    List<TrackEffect> current,
    List<TrackEffect> next,
  ) => _overRoom([(address: address, live: current, next: next)]);

  /// [_overBudget] of [writes] together.
  bool _overRoom(List<_ChainWrite> writes) {
    final grows = _growthOf(writes);
    return grows > 0 && grows > _looper.fxRoomNs;
  }

  int _growthOf(List<_ChainWrite> writes) =>
      _looper.fxGrowthNs({
        for (final write in writes) write.address: write.next,
      }) -
      _looper.fxGrowthNs({
        for (final write in writes) write.address: write.live,
      });

  static TrackEffect _withEnabled(TrackEffect fx) => switch (fx) {
    BuiltInEffect() => fx.copyWith(enabled: true),
    PluginEffect() => fx.copyWith(enabled: true),
  };

  /// Appends one library choice to [destination] as a new group.
  Future<FxEditResult> appendChoice(
    FxDestination destination,
    FxLibraryChoice choice,
  ) {
    final address = destination.address;
    if (address == null) {
      return Future.syncValue(const FxEditResult(FxEditStatus.refused));
    }
    return _editChain(
      address,
      (current) => _edit(_atEnd(current, choice, destination.defaultPlacement)),
    );
  }

  static ({List<TrackEffect> entries, String? groupId})? _edit(
    FxAddition? addition,
  ) => addition == null
      ? null
      : (entries: addition.entries, groupId: addition.groupId);

  static Set<String> _slotsOf(List<TrackEffect> added) => {
    for (final fx in added) ?fx.slotId,
  };

  /// [current] with [choice] after it as a new group, at the placement of what
  /// is there, or null when the choice holds no effect.
  static FxAddition? _atEnd(
    List<TrackEffect> current,
    FxLibraryChoice choice,
    FxPlacement placement,
  ) {
    final added = withFreshSlotIds(
      _entriesFor(
        choice,
        placement: current.lastOrNull?.placement ?? placement,
      ),
    );
    if (added.isEmpty) return null;
    return (
      entries: [...current, ...added],
      groupId: added.first.rack?.id ?? added.first.slotId,
      trial: FxTrial(added: _slotsOf(added)),
    );
  }

  /// Appends a library choice into the rack named by [rackId].
  Future<FxEditResult> appendToRack(
    FxAddress address,
    String rackId,
    FxLibraryChoice choice,
  ) => _editChain(
    address,
    (current) => _edit(_intoRack(current, rackId, choice)),
  );

  /// [current] with [choice] inside the rack [rackId], or null when the rack
  /// is gone or cannot take it.
  static FxAddition? _intoRack(
    List<TrackEffect> current,
    String rackId,
    FxLibraryChoice choice,
  ) {
    final group = fxChainGroups(current)
        .where((entry) => entry.rack?.id == rackId)
        .firstOrNull;
    if (group == null) return null;
    final added = withFreshSlotIds(
      _entriesFor(choice, placement: group.placement, into: group.rack),
    );
    if (added.isEmpty || current.length + added.length > kTrackEffectMax) {
      return null;
    }
    // A Dub Rack's path modules stay one parallel section.
    final modules = fxKeepPathsTogether([...group.entries, ...added]);
    return (
      entries: fxSetGroupChannels(
        [
          ...current.sublist(0, group.start),
          ...modules,
          ...current.sublist(group.end),
        ],
        group.start,
        group.start + modules.length,
        group.channels,
      ),
      groupId: rackId,
      trial: FxTrial.inRack(
        added: _slotsOf(added),
        rackId: rackId,
        order: [for (final fx in group.entries) ?fx.slotId],
      ),
    );
  }

  /// Re-adds the factory rack [rackId] was built from: a fresh build of
  /// [choice] takes the old rack's place and stage.
  ///
  /// The new modules get new identities, as any addition does, so bindings
  /// to the old ones stop resolving. The page asks first when there are any.
  Future<FxEditResult> replaceRack(
    FxDestination destination,
    String rackId,
    FxRackChoice choice,
  ) {
    final address = destination.address;
    if (address == null) {
      return Future.syncValue(const FxEditResult(FxEditStatus.refused));
    }
    return _editChain(
      address,
      (current) => _edit(_inPlaceOf(current, rackId, choice)),
    );
  }

  /// [current] with [choice] in the place and stage of the rack [rackId], or
  /// null when the rack is gone.
  static FxAddition? _inPlaceOf(
    List<TrackEffect> current,
    String rackId,
    FxLibraryChoice choice,
  ) {
    final group = fxChainGroups(current)
        .where((entry) => entry.rack?.id == rackId)
        .firstOrNull;
    if (group == null) return null;
    final added = withFreshSlotIds(
      _entriesFor(choice, placement: group.placement),
    );
    if (added.isEmpty) return null;
    return (
      entries: [
        ...current.sublist(0, group.start),
        ...added,
        ...current.sublist(group.end),
      ],
      groupId: added.first.rack?.id,
      trial: FxTrial(added: _slotsOf(added), replaced: group.entries),
    );
  }

  /// Renames the current rack without changing its stable identity.
  Future<FxEditResult> renameRack(
    FxAddress address,
    String rackId,
    String name,
  ) => _editChain(address, (current) {
    if (!fxChainGroups(current).any((group) => group.rack?.id == rackId)) {
      return null;
    }
    return (entries: fxRenameRack(current, rackId, name), groupId: rackId);
  });

  /// Reorders the modules of one rack by their stable slot identities.
  Future<FxEditResult> reorderRack(
    FxAddress address,
    String rackId,
    List<String> slotIds,
  ) => _editChain(
    address,
    (current) => (
      entries: fxOrderRackModules(current, rackId, slotIds),
      groupId: rackId,
    ),
  );

  /// Reorders complete groups, refusing stale IDs or crossing Pre/Post.
  Future<FxEditResult> reorderGroups(
    FxAddress address,
    List<String> groupIds,
  ) => _editChain(
    address,
    (current) => (entries: fxOrderGroups(current, groupIds), groupId: null),
  );

  /// Removes one module from a rack, retaining its other modules.
  Future<FxEditResult> removeRackModule(
    FxAddress address,
    String rackId,
    String slotId,
  ) => _editChain(address, (current) {
    final group = fxChainGroups(current)
        .where((entry) => entry.rack?.id == rackId)
        .firstOrNull;
    if (group == null || group.length < 2) return null;
    final index = current.indexWhere((entry) => entry.slotId == slotId);
    if (index < group.start || index >= group.end) return null;
    return (entries: fxRemoveRange(current, index, index + 1), groupId: null);
  });

  /// Removes an entire rack with the identity the user confirmed.
  Future<FxEditResult> removeRack(FxAddress address, String rackId) =>
      _editChain(address, (current) {
        final group = fxChainGroups(current)
            .where((entry) => entry.rack?.id == rackId)
            .firstOrNull;
        if (group == null) return null;
        return (
          entries: fxRemoveRange(current, group.start, group.end),
          groupId: null,
        );
      });

  /// Removes the one effect the user chose, even if the chain was reordered.
  Future<FxEditResult> removeEffect(FxAddress address, String slotId) =>
      _editChain(address, (current) {
        final index = current.indexWhere((entry) => entry.slotId == slotId);
        if (index < 0 || current[index].rack != null) return null;
        return (
          entries: fxRemoveRange(current, index, index + 1),
          groupId: null,
        );
      });

  /// Puts [choice] into the chain before the entry at [at] ([fxInsertAt]). The
  /// first of a chain goes to [placement], or to where the destination's do.
  Future<FxEditResult> insertChoice(
    FxDestination destination,
    FxLibraryChoice choice, {
    required int at,
    FxPlacement? placement,
  }) => _insert(
    destination,
    _entriesFor(choice, placement: placement ?? destination.defaultPlacement),
    at: at,
  );

  /// Puts a copy of [entry], from any chain, at the end of [destination]'s:
  /// its settings and power, under an identity of its own, so nothing assigned
  /// to the original drives the copy. For [placement] see [insertChoice].
  Future<FxEditResult> copyEntry(
    FxDestination destination,
    TrackEffect entry, {
    FxPlacement? placement,
  }) => _insert(
    destination,
    fxSetPlacement([_alone(entry)], placement ?? destination.defaultPlacement),
  );

  /// [entry] out of its rack, on or off as it was in it.
  static TrackEffect _alone(TrackEffect entry) => switch (entry.inRack(null)) {
    final BuiltInEffect fx => fx.copyWith(enabled: entry.effectiveEnabled),
    final PluginEffect fx => fx.copyWith(enabled: entry.effectiveEnabled),
  };

  Future<FxEditResult> _insert(
    FxDestination destination,
    List<TrackEffect> entries, {
    int? at,
  }) {
    final address = destination.address;
    if (address == null || entries.isEmpty) {
      return Future.syncValue(const FxEditResult(FxEditStatus.refused));
    }
    final added = withFreshSlotIds(entries);
    return _editChain(address, (current) {
      final place = at ?? current.length;
      if (place < 0 || place > current.length) return null;
      return (
        entries: fxInsertAt(current, place, added),
        groupId: added.first.slotId,
      );
    });
  }

  /// Moves one effect along the chain, in or out of a rack, so that [to]
  /// entries stand before it ([fxMoveEntry]).
  Future<FxEditResult> moveEntry(FxAddress address, String slotId, int to) =>
      _editChain(address, (current) {
        if (!current.any((entry) => entry.slotId == slotId)) return null;
        return (entries: fxMoveEntry(current, slotId, to), groupId: slotId);
      });

  /// Puts [choice]'s first effect in the place of [slotId]
  /// ([fxSwapEntry]), under an identity of its own.
  Future<FxEditResult> swapEntry(
    FxAddress address,
    String slotId,
    FxLibraryChoice choice,
  ) {
    final entry = withFreshSlotIds(
      _entriesFor(choice, placement: FxPlacement.post),
    ).firstOrNull;
    return _editChain(address, (current) {
      if (entry == null || !current.any((fx) => fx.slotId == slotId)) {
        return null;
      }
      return (
        entries: fxSwapEntry(current, slotId, entry),
        groupId: entry.slotId,
      );
    });
  }

  /// Removes one effect, whether it is in a rack or on its own.
  Future<FxEditResult> removeEntry(FxAddress address, String slotId) =>
      _editChain(address, (current) {
        final index = current.indexWhere((entry) => entry.slotId == slotId);
        if (index < 0) return null;
        return (
          entries: fxRemoveRange(current, index, index + 1),
          groupId: null,
        );
      });

  /// Moves the entry [slotId] of [from]'s chain into [to]'s, another one, at
  /// [at], with its settings. It leaves the one and stands in the other in the
  /// same edit, so it never counts twice, and it stays where it is when either
  /// chain is not let through. It keeps its slot id, so an edit that comes
  /// right after finds it, unless another entry there has the same. For
  /// [placement] see [insertChoice].
  Future<FxBoardResult> carryEntry(
    FxDestination from,
    String slotId,
    FxDestination to, {
    required int at,
    FxPlacement? placement,
  }) async {
    final (source, target) = (from.address, to.address);
    if (source == null || target == null || source == target) {
      return (status: FxEditStatus.refused, changes: const <FxChainChange>[]);
    }
    // The edit of the source comes first, and finds it.
    late final List<TrackEffect> carried;
    final (:status, groupId: _, :changes) = await _editChains({
      source: (current) {
        final index = current.indexWhere((entry) => entry.slotId == slotId);
        if (index < 0) return null;
        carried = fxSetPlacement([
          _alone(current[index]),
        ], placement ?? to.defaultPlacement);
        return (
          entries: fxRemoveRange(current, index, index + 1),
          groupId: null,
        );
      },
      target: (current) => at < 0 || at > current.length
          ? null
          : (
              entries: fxInsertAt(
                current,
                at,
                current.any((entry) => entry.slotId == slotId)
                    ? withFreshSlotIds(carried)
                    : carried,
              ),
              groupId: null,
            ),
    });
    return (status: status, changes: changes);
  }

  /// Makes [choice] the whole chain of [destination]. A factory rack comes
  /// with the pedals its preset has switched on; the others are its spares
  /// ([fxSpareModules]). They go to [placement], or to where the destination's
  /// do.
  Future<FxEditResult> replaceSound(
    FxDestination destination,
    FxLibraryChoice choice, {
    FxPlacement? placement,
  }) {
    final address = destination.address;
    final added = _soundOf(choice, placement ?? destination.defaultPlacement);
    if (address == null || added.isEmpty) {
      return Future.syncValue(const FxEditResult(FxEditStatus.refused));
    }
    return _editChain(address, (_) => _wholeOf(added));
  }

  static _Proposal _wholeOf(List<TrackEffect> added) =>
      (entries: added, groupId: added.first.rack?.id ?? added.first.slotId);

  /// The pedals of [choice] when it is the whole of a chain.
  static List<TrackEffect> _soundOf(
    FxLibraryChoice choice,
    FxPlacement placement,
  ) {
    final on = switch (choice) {
      FxRackChoice(:final preset) => fxFactoryRack(
        preset,
        placement: placement,
        onlyEnabled: true,
      ),
      // One rack under the sound's name, so the chain says which it is.
      FxSavedChoice(:final preset) => fxNamed(
        _entriesFor(choice, placement: placement),
        preset.name,
        art: preset.art,
      ),
      _ => const <TrackEffect>[],
    };
    return withFreshSlotIds(
      on.isEmpty ? _entriesFor(choice, placement: placement) : on,
    );
  }

  /// Takes every effect off [chains], all of one board, and makes [sound] the
  /// whole of the last one when it is given ([replaceSound]).
  Future<FxBoardResult> replaceBoard(
    List<FxAddress> chains, {
    ({FxLibraryChoice choice, FxPlacement placement})? sound,
  }) async {
    final added = sound == null
        ? null
        : _soundOf(sound.choice, sound.placement);
    if (added != null && added.isEmpty) {
      return (status: FxEditStatus.refused, changes: const <FxChainChange>[]);
    }
    final (:status, groupId: _, :changes) = await _editChains({
      for (final address in chains)
        address: (current) => added != null && address == chains.last
            ? _wholeOf(added)
            : (
                entries: current.isEmpty ? current : const <TrackEffect>[],
                groupId: null,
              ),
    });
    return (status: status, changes: changes);
  }

  /// Calls [address]'s whole chain [name], as one rack with [art]: what it
  /// was just saved as. Nothing about its sound changes.
  Future<FxEditResult> nameSound(
    FxAddress address,
    String name, {
    String? art,
  }) => _editChain(
    address,
    (current) => (entries: fxNamed(current, name, art: art), groupId: null),
  );

  /// Puts back [before], the chain an earlier edit of [address] replaced
  /// ([FxEditResult.before]) with [after]. What the player has set since on an
  /// effect that is still there stays ([fxRestored]).
  Future<FxEditResult> restoreChain(
    FxAddress address,
    List<TrackEffect> before, {
    required List<TrackEffect> after,
  }) => _editChain(
    address,
    (current) =>
        (entries: fxRestored(before, current, after: after), groupId: null),
  );

  /// Puts [changes] back as [restoreChain] does, all of them or none.
  Future<FxBoardResult> restoreChains(List<FxChainChange> changes) async {
    final (:status, groupId: _, changes: made) = await _editChains({
      for (final (:address, :before, :after) in changes)
        address: (current) =>
            (entries: fxRestored(before, current, after: after), groupId: null),
    });
    return (status: status, changes: made);
  }

  /// Puts every effect of [address]'s chain at [placement]: heard in what Stop
  /// cuts, or ringing out after it.
  Future<FxEditResult> setPlacement(FxAddress address, FxPlacement placement) =>
      _editChain(address, (current) => _placed(address, current, placement));

  /// Puts every effect of each chain of [addresses] at [placement], as
  /// [setPlacement] does: all of them or none.
  Future<FxBoardResult> setPlacements(
    Iterable<FxAddress> addresses,
    FxPlacement placement,
  ) async {
    final (:status, groupId: _, :changes) = await _editChains({
      for (final address in addresses)
        address: (current) => _placed(address, current, placement),
    });
    return (status: status, changes: changes);
  }

  static _Proposal? _placed(
    FxAddress address,
    List<TrackEffect> current,
    FxPlacement placement,
  ) => switch (address.stage) {
    // Their stage is after the mix.
    FxStage.output || FxStage.allTracks => null,
    _ => (entries: fxSetPlacement(current, placement), groupId: null),
  };

  /// Changes one effect's power by stable identity, even after a reorder.
  FxEditResult setEffectEnabled(
    FxAddress address,
    String slotId, {
    required bool enabled,
  }) {
    final chain = _editable(address);
    final index = chain?.indexWhere((entry) => entry.slotId == slotId) ?? -1;
    if (index < 0) {
      return const FxEditResult(FxEditStatus.refused);
    }
    if (chain![index].enabled == enabled) {
      return const FxEditResult(FxEditStatus.unchanged);
    }
    // An effect no control reaches charges nothing while it is off, so
    // switching it on here is weighed (#1723); a pedal's press never is.
    if (enabled &&
        _overBudget(address, chain, [
          ...chain.sublist(0, index),
          _withEnabled(chain[index]),
          ...chain.sublist(index + 1),
        ])) {
      return const FxEditResult(FxEditStatus.overBudget);
    }
    final result = switch (address.stage) {
      FxStage.input => _looper.setMonitorEffectEnabled(
        input: address.index,
        index: index,
        enabled: enabled,
      ),
      FxStage.loop => _looper.setLaneEffectEnabled(
        channel: address.index,
        lane: address.lane!,
        index: index,
        enabled: enabled,
      ),
      FxStage.track => _looper.setTrackEffectEnabled(
        channel: address.index,
        index: index,
        enabled: enabled,
      ),
      FxStage.allTracks => _looper.setAllTracksEffectEnabled(
        index: index,
        enabled: enabled,
      ),
      FxStage.output => _looper.setOutputEffectEnabled(
        bus: address.index,
        index: index,
        enabled: enabled,
      ),
    };
    if (!result.isOk) return const FxEditResult(FxEditStatus.refused);
    _persistence.ordinarySlotAt(address, index, enabled: enabled);
    _persistence.scheduleSave(address, _settings);
    return const FxEditResult(FxEditStatus.applied);
  }

  /// Switches one group on or off by its stable identity ([fxGroupId]).
  ///
  /// A rack switches as a whole (#1711): off bypasses it and leaves each
  /// pedal's own switch as it is, on restores them ([fxWithRackEnabled]). It
  /// is the same switch a pedal binding to the rack flips (`FxRackTarget`),
  /// so the card and the pedal's LED read one state. A standalone effect
  /// switches its own power.
  FxEditResult setGroupEnabled(
    FxAddress address,
    String groupId, {
    required bool enabled,
  }) {
    final chain = _editable(address);
    if (chain == null) {
      return const FxEditResult(FxEditStatus.refused);
    }
    final group = fxChainGroups(chain)
        .where((entry) => fxGroupId(entry) == groupId)
        .firstOrNull;
    if (group == null) return const FxEditResult(FxEditStatus.refused);
    if (group.rack case final rack?) {
      if (group.isOn == enabled) {
        return const FxEditResult(FxEditStatus.unchanged);
      }
      if (enabled &&
          _overBudget(
            address,
            chain,
            fxWithRackEnabled(chain, rack.id, enabled: true)!,
          )) {
        return const FxEditResult(FxEditStatus.overBudget);
      }
      if (!_looper
          .setRackEnabled(address: address, rackId: rack.id, enabled: enabled)
          .isOk) {
        return const FxEditResult(FxEditStatus.refused);
      }
      _persistence.ordinaryTarget(
        FxRackTarget(address: address, rackId: rack.id),
        enabled: enabled,
      );
      _persistence.scheduleSave(address, _settings);
      return const FxEditResult(FxEditStatus.applied);
    }
    var changed = false;
    for (final entry in group.entries) {
      final id = entry.slotId;
      if (id == null) return const FxEditResult(FxEditStatus.refused);
      final outcome = setEffectEnabled(address, id, enabled: enabled);
      if (outcome.status == FxEditStatus.refused ||
          outcome.status == FxEditStatus.overBudget) {
        return outcome;
      }
      changed |= outcome.status == FxEditStatus.applied;
    }
    return FxEditResult(
      changed ? FxEditStatus.applied : FxEditStatus.unchanged,
    );
  }

  /// Switches the whole chain at [address] in or out (its effects power),
  /// leaving every rack and pedal state as it is.
  ///
  /// The screen's one chain-power writer for every stage. It reads and writes
  /// through the same per-stage dispatch a pedal binding uses
  /// (`chainEnabledAt`, `setChainEnabledAt`); [FxChainPersistence] records it
  /// as an ordinary write, so it supersedes a held binding on the same chain
  /// and the pedal LED follows.
  ///
  /// Switching off a chain with no effects changes nothing: there is nothing
  /// to take out of the sound, and on an input, saving the flag would keep a
  /// monitor the player never set up, which every later boot would restore.
  FxEditResult setChainEnabled(FxAddress address, {required bool enabled}) {
    final chain = _editable(address);
    if (chain == null) {
      return const FxEditResult(FxEditStatus.refused);
    }
    // A chain the rig holds no settings for has never been switched off.
    // One switched off because it did not fit (#1515) reads as off, and
    // switching it on is refused until the rig has room for it.
    // A switch off is weighed against the saved switch, so a held chain can
    // still be switched off for good.
    final held = _looper.fxChainHeld(address);
    final saved = _looper.chainEnabledAt(address) ?? true;
    final current = enabled ? !held && saved : saved;
    if (current == enabled || (!enabled && chain.isEmpty)) {
      return const FxEditResult(FxEditStatus.unchanged);
    }
    if (held && enabled && !_looper.fxHeldChainFits(address)) {
      return const FxEditResult(FxEditStatus.overBudget);
    }
    // A chain no control reaches charges nothing while it is off (#1723).
    if (!held && enabled) {
      final grows = _looper.fxGrowthNs(
        const {},
        chainSwitches: {address: true},
      );
      if (grows > 0 && grows > _looper.fxRoomNs) {
        return const FxEditResult(FxEditStatus.overBudget);
      }
    }
    if (!_looper.setChainEnabledAt(address, enabled: enabled).isOk) {
      return const FxEditResult(FxEditStatus.refused);
    }
    _persistence.ordinaryChain(address, enabled: enabled);
    _persistence.scheduleSave(address, _settings);
    return const FxEditResult(FxEditStatus.applied);
  }

  /// Switches the pedal [slotId] of the chain at [address] on or off.
  ///
  /// Switching one on also switches on what holds it off: its rack or the
  /// whole chain. The pedals that would come on with it are switched off by
  /// their own switches first, so it lights the pedal asked for and no other.
  /// When any of that is not let through, everything goes back as it was.
  FxSwitchResult setPedalOn(
    FxAddress address,
    String slotId, {
    required bool on,
  }) {
    if (!on) {
      final result = setEffectEnabled(address, slotId, enabled: false);
      return FxSwitchResult(
        outcomes: [result],
        back: [
          if (result.committed)
            () => setEffectEnabled(address, slotId, enabled: true),
        ],
      );
    }
    final chain = _editable(address);
    final entry = chain?.where((each) => each.slotId == slotId).firstOrNull;
    if (chain == null || entry == null) {
      return const FxSwitchResult(
        outcomes: [FxEditResult(FxEditStatus.refused)],
      );
    }
    final outcomes = <FxEditResult>[];
    final back = <FxEditResult Function()>[];
    var refused = false;
    void step(FxEditResult result, FxEditResult Function() undo) {
      outcomes.add(result);
      if (result.committed) back.insert(0, undo);
      refused |= !result.committed && result.status != FxEditStatus.unchanged;
    }

    final chainSwitch = _chainSwitch(address);
    final chainOff = !chainSwitch || _looper.fxChainHeld(address);
    if (chainOff && chainSwitch) {
      // Only held off for room. It has to fit with all its pedals, or an undo
      // could not switch them on again. Its own switch is on: undo leaves it.
      final result = setChainEnabled(address, enabled: true);
      outcomes.add(result);
      if (!result.committed) return FxSwitchResult(outcomes: outcomes);
    }
    final held = switch (entry.rack) {
      FxRack(:final id, bypassed: true) => id,
      _ => null,
    };
    for (final other in chain) {
      final slot = other.slotId;
      if (!other.enabled || slot == null || slot == slotId) continue;
      final rack = other.rack;
      final wakes = rack != null && rack.bypassed ? rack.id == held : chainOff;
      if (!wakes) continue;
      step(
        setEffectEnabled(address, slot, enabled: false),
        () => setEffectEnabled(address, slot, enabled: true),
      );
    }
    if (!refused && !chainSwitch) {
      step(
        setChainEnabled(address, enabled: true),
        () => setChainEnabled(address, enabled: false),
      );
    }
    if (!refused && held != null) {
      step(
        setGroupEnabled(address, held, enabled: true),
        () => setGroupEnabled(address, held, enabled: false),
      );
    }
    if (!refused && !entry.enabled) {
      step(
        setEffectEnabled(address, slotId, enabled: true),
        () => setEffectEnabled(address, slotId, enabled: false),
      );
    }
    if (!refused) return FxSwitchResult(outcomes: outcomes, back: back);
    // The pedal stays off, so everything else goes back as it was.
    for (final undo in back) {
      undo();
    }
    return FxSwitchResult(outcomes: outcomes);
  }

  /// The chain's saved switch, whether or not it is held off for room.
  bool _chainSwitch(FxAddress address) =>
      _looper.chainEnabledAt(address) ?? true;

  /// Switches every chain of [addresses] on or off together. When it is their
  /// racks that keep every pedal dark, on switches those on too, so what was
  /// on comes back. One that is not let through does not hold up the others.
  FxSwitchResult setAllOn(Iterable<FxAddress> addresses, {required bool on}) {
    final outcomes = <FxEditResult>[];
    final back = <FxEditResult Function()>[];
    // Whether a chain that is on has a pedal lit.
    var lit = false;
    for (final address in addresses) {
      // Off is for good: a chain held off for room is switched off too, so
      // it does not come back when there is room.
      final saved = _chainSwitch(address);
      final sounds = (chainAt(address) ?? const []).any(
        (fx) => fx.effectiveEnabled,
      );
      if ((on ? saved && !_looper.fxChainHeld(address) : saved) == on) {
        lit |= on && sounds;
        continue;
      }
      final result = setChainEnabled(address, enabled: on);
      outcomes.add(result);
      lit |= on && sounds && result.committed;
      // Undo leaves one that was only held off switched on, as it was.
      if (result.committed && saved != on) {
        back.add(() => setChainEnabled(address, enabled: !on));
      }
    }
    if (on && !lit) {
      for (final address in addresses) {
        final racks = {
          for (final fx in chainAt(address) ?? const <TrackEffect>[])
            if (fx.enabled) ?fx.rack?.id,
        };
        for (final rack in racks) {
          final result = setGroupEnabled(address, rack, enabled: true);
          outcomes.add(result);
          if (!result.committed) continue;
          back.add(() => setGroupEnabled(address, rack, enabled: false));
        }
      }
    }
    return FxSwitchResult(outcomes: outcomes, back: back);
  }

  /// Sets when the effects of track [channel] are heard on the inputs it
  /// records (SEG-125), and saves it for the next start.
  ///
  /// Turning it on is [FxEditStatus.overBudget] when there is no room.
  Future<FxEditResult> setMonitorThrough(
    int channel,
    MonitorThrough mode,
  ) async {
    // A session on its way in brings its own, and would lose or save this one.
    if (_persistence.sessionTransitionActive) {
      return const FxEditResult(FxEditStatus.refused);
    }
    if (_looper.monitorThrough(channel) != mode) {
      final result = _looper.setMonitorThrough(channel: channel, mode: mode);
      if (result == EngineResult.capacity) {
        return const FxEditResult(FxEditStatus.overBudget);
      }
      if (!result.isOk) return const FxEditResult(FxEditStatus.refused);
    }
    // Saved even when it is on already: the last save may have failed. The
    // drive is waited for outside the tracked save, which shutdown waits for.
    try {
      await _persistence.trackSave(
        _settings.saveTrackMonitorThrough(
          channel,
          mode == MonitorThrough.off ? null : mode.name,
        ),
      );
      await _settings.flush();
    } on Object {
      return const FxEditResult(FxEditStatus.unsaved);
    }
    return const FxEditResult(FxEditStatus.applied);
  }

  /// Moves one built-in parameter without replacing the DSP chain.
  FxEditResult setParameter(
    FxAddress address,
    String slotId,
    int parameter,
    double value,
  ) {
    final chain = _editable(address);
    final index = chain?.indexWhere((entry) => entry.slotId == slotId) ?? -1;
    if (index < 0 || !value.isFinite || value < 0 || value > 1) {
      return const FxEditResult(FxEditStatus.refused);
    }
    final effect = chain![index];
    if (effect is! BuiltInEffect ||
        parameter < 0 ||
        parameter >= effect.type.params.length) {
      return const FxEditResult(FxEditStatus.refused);
    }
    if (effect.params[parameter] == value) {
      return const FxEditResult(FxEditStatus.unchanged);
    }
    // A setting can change what an entry costs (the octaver's mode).
    if (_overBudget(address, chain, [
      ...chain.sublist(0, index),
      fxEntryWithSettings(effect, {parameter: value}),
      ...chain.sublist(index + 1),
    ])) {
      return const FxEditResult(FxEditStatus.overBudget);
    }
    return _writeParameter(address, index, parameter, value);
  }

  /// Puts every setting of [slotId] back to how the pedal comes
  /// ([fxEntryResets]), as [setParameters] does.
  FxEditResult resetEffect(FxAddress address, String slotId) =>
      setParameters(address, slotId, fxEntryResets);

  /// Writes what [settings] gives for the pedal at [slotId], by parameter and
  /// in its order, but for one that another control sets too ([fxEntryWrites]):
  /// it comes last, so that it keeps its own. It is weighed once, as a whole,
  /// so it lands whole or not at all.
  FxEditResult setParameters(
    FxAddress address,
    String slotId,
    Map<int, double> Function(BuiltInEffect entry) settings,
  ) {
    final chain = _editable(address);
    final index = chain?.indexWhere((entry) => entry.slotId == slotId) ?? -1;
    if (index < 0) {
      return const FxEditResult(FxEditStatus.refused);
    }
    final effect = chain![index];
    if (effect is! BuiltInEffect) {
      return const FxEditResult(FxEditStatus.refused);
    }
    final written = settings(effect);
    if (written.isEmpty) return const FxEditResult(FxEditStatus.unchanged);
    if (_overBudget(address, chain, [
      ...chain.sublist(0, index),
      fxEntryWithSettings(effect, written),
      ...chain.sublist(index + 1),
    ])) {
      return const FxEditResult(FxEditStatus.overBudget);
    }
    final tied = {
      for (final param in written.keys)
        ...fxEntryWrites(effect, param, 0).keys.where((each) => each != param),
    };
    for (final MapEntry(key: param, :value) in <MapEntry<int, double>>[
      ...written.entries.where((each) => !tied.contains(each.key)),
      ...written.entries.where((each) => tied.contains(each.key)),
    ]) {
      final result = _writeParameter(address, index, param, value);
      if (result.status != FxEditStatus.applied) return result;
    }
    return const FxEditResult(FxEditStatus.applied);
  }

  FxEditResult _writeParameter(
    FxAddress address,
    int index,
    int parameter,
    double value,
  ) {
    final result = switch (address.stage) {
      FxStage.input => _looper.setMonitorEffectParam(
        input: address.index,
        index: index,
        param: parameter,
        value: value,
      ),
      FxStage.loop => _looper.setLaneEffectParam(
        channel: address.index,
        lane: address.lane!,
        index: index,
        param: parameter,
        value: value,
      ),
      FxStage.track => _looper.setTrackEffectParam(
        channel: address.index,
        index: index,
        param: parameter,
        value: value,
      ),
      FxStage.allTracks => _looper.setAllTracksEffectParam(
        index: index,
        param: parameter,
        value: value,
      ),
      FxStage.output => _looper.setOutputEffectParam(
        bus: address.index,
        index: index,
        param: parameter,
        value: value,
      ),
    };
    if (!result.isOk) return const FxEditResult(FxEditStatus.refused);
    _persistence.ordinaryParameterAt(address, index, parameter, value);
    _persistence.scheduleSave(address, _settings);
    return const FxEditResult(FxEditStatus.applied);
  }

  /// The entries [choice] adds, each in the on/off state its source gives
  /// it: a factory rack's pedals as the preset sets them (as the Looper X
  /// loads them), a saved sound as it was saved, and a single effect on.
  static List<TrackEffect> _entriesFor(
    FxLibraryChoice choice, {
    required FxPlacement placement,
    FxRack? into,
  }) {
    switch (choice) {
      case FxSingleChoice(:final type):
        return [BuiltInEffect(type: type, placement: placement, rack: into)];
      case FxModuleChoice(:final module, :final preset):
        final entry = fxLoneModule(
          module,
          preset: preset,
          placement: placement,
        );
        return [if (entry != null) entry.copyWith(rack: into)];
      case FxSavedChoice(:final preset):
        final rack =
            into ??
            (preset.isRack
                ? FxRack(id: SlotIds.mint(), name: preset.name, art: preset.art)
                : null);
        return [
          for (final effect in preset.entries)
            switch (effect) {
              BuiltInEffect() => effect.copyWith(
                placement: placement,
                rack: rack,
              ),
              PluginEffect() => effect.copyWith(
                placement: placement,
                rack: rack,
              ),
            },
        ];
      case FxRackChoice(:final preset):
        return fxFactoryRack(preset, placement: placement, into: into);
    }
  }
}
