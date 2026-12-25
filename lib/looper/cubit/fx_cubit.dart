import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/fx_trial.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:settings_repository/settings_repository.dart';

part 'fx_state.dart';

/// Result of a route-owned FX edit after native admission and persistence.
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

  /// The route, selection or engine life changed before completion.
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
  /// [FxCubit.restoreChain] puts back.
  final List<TrackEffect>? before;

  /// The chain a [committed] edit of its entries made, which
  /// [FxCubit.restoreChain] tells later changes from.
  final List<TrackEffect>? after;
}

/// A chain with a library choice on it: its entries, the added group's
/// stable identity, and how to take it off again if it is only a trial.
typedef _Addition = ({
  List<TrackEffect> entries,
  String? groupId,
  FxTrial trial,
});

/// Where the Effects page is pointed, and what each strip remembers.
///
/// Keeps the route's selection and owns its FX edits against the current rig.
/// The repository remains authoritative; this cubit keeps no chain copy.
///
/// Per-kind memory rather than one selection, because the pen's Sound type row
/// switches between three strips that each keep their place: coming back to
/// Live inputs after a look at Outputs lands on the input that was open, not
/// on the first one (accepted design, "Back and context switches preserve each
/// strip's position").
class FxCubit({
  required final LooperRepository _repository,
  required final SettingsRepository _settings,
  required final FxChainPersistence _persistence,
  // The editor's bloc parser reads this nullable parameter as a method.
  // ignore: prefer_void_public_cubit_methods
  FxDestination? initial,
}) extends Cubit<FxState> {
  /// Creates an [FxCubit] pointed at [initial].
  this : super(initial == null ? const FxState() : FxState.at(initial));

  /// Reads an editable destination, including its empty default chain. The
  /// binding lookup deliberately omits default chains, so it cannot answer
  /// whether a valid empty track, part, or input can receive a new effect.
  List<TrackEffect>? _currentChain(FxAddress address) {
    final rig = _repository.state;
    final index = address.index;
    final trackExists = rig.tracks.any((track) => track.channel == index);
    return switch (address.stage) {
      FxStage.input =>
        !_persistence.inputRestoreFailed && _isLiveInput(rig, index)
            ? _repository.monitorEffects(index)
            : null,
      FxStage.loop =>
        trackExists &&
                address.lane != null &&
                address.lane! >= 0 &&
                address.lane! < _repository.laneCount(index)
            ? _repository.laneEffects(index, address.lane!)
            : null,
      FxStage.track => trackExists ? _repository.trackEffects(index) : null,
      FxStage.allTracks => index == 0 ? _repository.allTracksEffects : null,
      FxStage.output =>
        index >= 0 && index < rig.outputBusCount
            ? _repository.outputEffects(index)
            : null,
    };
  }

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
      _repository.mixGeneration == generation &&
      _repository.sessionRevision == session;

  bool _validLife(int generation, int session) =>
      !isClosed && _sameRig(generation, session);

  EngineResult _replaceChain(FxAddress address, List<TrackEffect> chain) =>
      switch (address.stage) {
        FxStage.input => _repository.setMonitorEffects(
          input: address.index,
          effects: chain,
        ),
        FxStage.loop => _repository.setLaneEffects(
          channel: address.index,
          lane: address.lane!,
          effects: chain,
        ),
        FxStage.track => _repository.setTrackEffects(
          channel: address.index,
          effects: chain,
        ),
        FxStage.allTracks => _repository.setAllTracksEffects(effects: chain),
        FxStage.output => _repository.setOutputEffects(
          bus: address.index,
          effects: chain,
        ),
      };

  Future<FxEditResult> _editChain(
    FxAddress address,
    ({List<TrackEffect> entries, String? groupId})? Function(
      List<TrackEffect> current,
    )
    change, {
    FxDestination? expectedDestination,
  }) async {
    final generation = _repository.mixGeneration;
    final session = _repository.sessionRevision;
    bool stale() =>
        !_validLife(generation, session) ||
        (expectedDestination != null &&
            state.destination != expectedDestination);
    if (stale()) return const FxEditResult(FxEditStatus.stale);
    final live = _currentChain(address);
    if (live == null) return const FxEditResult(FxEditStatus.refused);
    // A trial is not part of the chain: an edit is made to what is, and
    // writing it takes the trial off.
    final current = _persistence.withoutTrials(address, live);
    final proposed = change(current);
    if (proposed == null || proposed.entries.length > kTrackEffectMax) {
      return const FxEditResult(FxEditStatus.refused);
    }
    if (identical(proposed.entries, live)) {
      return const FxEditResult(FxEditStatus.unchanged);
    }
    if (stale()) return const FxEditResult(FxEditStatus.stale);
    final failed = await _writeChain(
      address,
      live,
      proposed.entries,
      onConfirmed: () => _persistence.retainConfirmed(address, _settings),
    );
    if (failed != null) return FxEditResult(failed);
    return await _save(
      address,
      groupId: proposed.groupId,
      before: current,
      after: proposed.entries,
      stale: stale,
    );
  }

  /// Puts [next] on the engine in place of [live] at [address] and waits for
  /// the audio callback to take it: null once it has, else why it did not.
  /// The trials [next] leaves out are over then; [trial] is the one it
  /// carries, if any. [weigh] is false for a write that only takes a trial
  /// off: the chain from before it always comes back, even when the room it
  /// had was used meanwhile.
  Future<FxEditStatus?> _writeChain(
    FxAddress address,
    List<TrackEffect> live,
    List<TrackEffect> next, {
    FxTrial? trial,
    void Function()? onConfirmed,
    bool weigh = true,
  }) async {
    final generation = _repository.mixGeneration;
    final session = _repository.sessionRevision;
    // Admission (#887, Architecture 10): an edit that adds processing must
    // fit what is left; one that removes it always lands.
    if (weigh && _overBudget(address, live, next)) {
      return FxEditStatus.overBudget;
    }
    final ended = _persistence.trialsAt(address);
    final ticket = _persistence.beginPending();
    var confirmed = false;
    try {
      // Marked before it is on the chain, so no save can catch it unmarked.
      if (trial != null) _persistence.beginTrial(address, trial);
      final admitted = _replaceChain(address, next);
      if (!admitted.isOk) {
        if (trial != null) _persistence.endTrials(address, [trial]);
        return FxEditStatus.refused;
      }
      final applied = await _repository.settleFxRecipes(
        waitForCallback: true,
        cancelled: () => !_sameRig(generation, session),
      );
      confirmed = applied.isOk && _sameRig(generation, session);
      if (confirmed) {
        _persistence.endTrials(address, ended);
        onConfirmed?.call();
      }
    } on Object {
      return FxEditStatus.refused;
    } finally {
      _persistence.finishPending(ticket);
    }
    if (!_sameRig(generation, session)) return FxEditStatus.stale;
    if (!confirmed) return FxEditStatus.refused;
    if (trial == null) _showNoTrial(address);
    return null;
  }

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

  /// The newest trial and where it plays, until it ends.
  ({FxAddress address, FxTrial trial, String? groupId})? _trial;

  /// Plays [choice] live on the chain at [address] without adding it
  /// (SEG-217): where adding it would put it, inside the rack [rackId] when
  /// one is named, else at the end with [placement], or in place of the rack
  /// already built from the same factory preset. It takes the place of a
  /// trial already playing, and no save writes it.
  ///
  /// [stopTrial] takes it off again; adding the same choice keeps it.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> tryChoice(
    FxAddress address,
    FxLibraryChoice choice, {
    required FxPlacement placement,
    String? rackId,
  }) async {
    final live = _currentChain(address);
    if (live == null || isClosed) {
      return const FxEditResult(FxEditStatus.refused);
    }
    final current = _persistence.withoutTrials(address, live);
    final sameRack = rackId == null && choice is FxRackChoice
        ? fxRackFromPreset(current, choice.preset.id)?.rack
        : null;
    final addition = rackId != null
        ? _intoRack(current, rackId, choice)
        : sameRack != null
        ? _inPlaceOf(current, sameRack.id, choice)
        : _atEnd(current, choice, placement);
    if (addition == null || addition.entries.length > kTrackEffectMax) {
      return const FxEditResult(FxEditStatus.refused);
    }
    final trial = addition.trial;
    final before = _trial;
    _trial = (address: address, trial: trial, groupId: addition.groupId);
    // Before the write: the chain never shows the trial as its own.
    emit(state.copyWith(trialSlots: {...state.trialSlots, ...trial.added}));
    final failed = await _writeChain(
      address,
      live,
      addition.entries,
      trial: trial,
    );
    final newest = identical(_trial?.trial, trial);
    if (failed != null) {
      // What played before plays on when the engine never took this one.
      if (newest && !_persistence.trialsAt(address).contains(trial)) {
        _trial = before;
        if (!isClosed) {
          emit(state.copyWith(trialSlots: before?.trial.added ?? const {}));
        }
      }
      return FxEditResult(failed);
    }
    if (newest && !isClosed) {
      emit(state.withTrying(choice, trialSlots: trial.added));
    }
    return FxEditResult(FxEditStatus.applied, groupId: addition.groupId);
  }

  /// Takes the trial off its chain, which is then as it was before. Nothing
  /// to do when none is playing.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> stopTrial() async {
    final address = _trial?.address;
    final live = address == null ? null : _currentChain(address);
    if (address == null || live == null) {
      _trial = null;
      if (!isClosed) emit(state.withTrying(null));
      return const FxEditResult(FxEditStatus.unchanged);
    }
    final current = _persistence.withoutTrials(address, live);
    if (identical(current, live)) {
      _persistence.endTrials(address, _persistence.trialsAt(address));
      _showNoTrial(address);
      return const FxEditResult(FxEditStatus.unchanged);
    }
    final failed = await _writeChain(address, live, current, weigh: false);
    return FxEditResult(failed ?? FxEditStatus.applied);
  }

  /// Shows that no trial plays at [address], unless a newer one already does.
  void _showNoTrial(FxAddress address) {
    if (_trial?.address != address ||
        _persistence.trialsAt(address).isNotEmpty) {
      return;
    }
    _trial = null;
    if (!isClosed) emit(state.withTrying(null));
  }

  /// Makes the trial playing at [address] part of the chain when it is of
  /// [choice], as it sounds now and with no change to the audio; null when it
  /// is not.
  Future<FxEditResult>? _keepTrial(FxAddress address, FxLibraryChoice choice) {
    final playing = _trial;
    if (playing == null ||
        playing.address != address ||
        state.trying != choice ||
        _persistence.trialsAt(address).singleOrNull != playing.trial) {
      return null;
    }
    final live = _currentChain(address);
    if (live == null ||
        identical(_persistence.withoutTrials(address, live), live)) {
      return null;
    }
    final generation = _repository.mixGeneration;
    final session = _repository.sessionRevision;
    _persistence.endTrials(address, [playing.trial]);
    _showNoTrial(address);
    return _save(
      address,
      groupId: playing.groupId,
      stale: () => !_validLife(generation, session),
    );
  }

  @override
  Future<void> close() {
    // Leaving Effects ends a trial. The write outlives this cubit: the
    // repository and the persistence belong to the app.
    if (_trial != null) unawaited(stopTrial());
    return super.close();
  }

  /// Whether [next] would add more processing at [address] than is left
  /// ([LooperRepository.fxRoomNs]). An edit that removes processing always
  /// fits.
  bool _overBudget(
    FxAddress address,
    List<TrackEffect> current,
    List<TrackEffect> next,
  ) {
    final grows =
        _repository.fxGrowthNs({address: next}) -
        _repository.fxGrowthNs({address: current});
    return grows > 0 && grows > _repository.fxRoomNs;
  }

  static TrackEffect _withEnabled(TrackEffect fx) => switch (fx) {
    BuiltInEffect() => fx.copyWith(enabled: true),
    PluginEffect() => fx.copyWith(enabled: true),
  };

  /// Appends one library choice to the selected destination as a new group.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> appendChoice(
    FxDestination destination,
    FxLibraryChoice choice,
  ) {
    final address = destination.address;
    if (address == null) {
      return Future.syncValue(const FxEditResult(FxEditStatus.refused));
    }
    return _keepTrial(address, choice) ??
        _editChain(
          address,
          (current) =>
              _edit(_atEnd(current, choice, destination.defaultPlacement)),
          expectedDestination: destination,
        );
  }

  static ({List<TrackEffect> entries, String? groupId})? _edit(
    _Addition? addition,
  ) => addition == null
      ? null
      : (entries: addition.entries, groupId: addition.groupId);

  static Set<String> _slotsOf(List<TrackEffect> added) => {
    for (final fx in added) ?fx.slotId,
  };

  /// [current] with [choice] after it as a new group, or null when the choice
  /// holds no effect.
  static _Addition? _atEnd(
    List<TrackEffect> current,
    FxLibraryChoice choice,
    FxPlacement placement,
  ) {
    final added = withFreshSlotIds(_entriesFor(choice, placement: placement));
    if (added.isEmpty) return null;
    return (
      entries: [...current, ...added],
      groupId: added.first.rack?.id ?? added.first.slotId,
      trial: FxTrial(added: _slotsOf(added)),
    );
  }

  /// Appends a library choice into the rack named by [rackId].
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> appendToRack(
    FxAddress address,
    String rackId,
    FxLibraryChoice choice,
  ) =>
      _keepTrial(address, choice) ??
      _editChain(
        address,
        (current) => _edit(_intoRack(current, rackId, choice)),
      );

  /// [current] with [choice] inside the rack [rackId], or null when the rack
  /// is gone or cannot take it.
  static _Addition? _intoRack(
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
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> replaceRack(
    FxDestination destination,
    String rackId,
    FxRackChoice choice,
  ) {
    final address = destination.address;
    if (address == null) {
      return Future.syncValue(const FxEditResult(FxEditStatus.refused));
    }
    return _keepTrial(address, choice) ??
        _editChain(
          address,
          (current) => _edit(_inPlaceOf(current, rackId, choice)),
          expectedDestination: destination,
        );
  }

  /// [current] with [choice] in the place and stage of the rack [rackId], or
  /// null when the rack is gone.
  static _Addition? _inPlaceOf(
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
  // ignore: prefer_void_public_cubit_methods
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
  // ignore: prefer_void_public_cubit_methods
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
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> reorderGroups(
    FxAddress address,
    List<String> groupIds,
  ) => _editChain(
    address,
    (current) => (entries: fxOrderGroups(current, groupIds), groupId: null),
  );

  /// Removes one module from a rack, retaining its other modules.
  // ignore: prefer_void_public_cubit_methods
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
  // ignore: prefer_void_public_cubit_methods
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
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> removeEffect(FxAddress address, String slotId) =>
      _editChain(address, (current) {
        final index = current.indexWhere((entry) => entry.slotId == slotId);
        if (index < 0 || current[index].rack != null) return null;
        return (
          entries: fxRemoveRange(current, index, index + 1),
          groupId: null,
        );
      });

  /// Puts [choice] into the chain before the entry at [at] ([fxInsertAt]).
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> insertChoice(
    FxDestination destination,
    FxLibraryChoice choice, {
    required int at,
  }) => _insert(
    destination,
    _entriesFor(choice, placement: destination.defaultPlacement),
    at: at,
  );

  /// Puts a copy of [entry], from any chain, at the end of [destination]'s:
  /// its settings and power, under an identity of its own, so nothing assigned
  /// to the original drives the copy.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> copyEntry(
    FxDestination destination,
    TrackEffect entry,
  ) => _insert(destination, [
    switch (_alone(entry)) {
      final BuiltInEffect fx => fx.copyWith(
        placement: destination.defaultPlacement,
      ),
      final PluginEffect fx => fx.copyWith(
        placement: destination.defaultPlacement,
      ),
    },
  ]);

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
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> moveEntry(FxAddress address, String slotId, int to) =>
      _editChain(address, (current) {
        if (!current.any((entry) => entry.slotId == slotId)) return null;
        return (entries: fxMoveEntry(current, slotId, to), groupId: slotId);
      });

  /// Puts [choice]'s first effect in the place of [slotId]
  /// ([fxSwapEntry]), under an identity of its own.
  // ignore: prefer_void_public_cubit_methods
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
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> removeEntry(FxAddress address, String slotId) =>
      _editChain(address, (current) {
        final index = current.indexWhere((entry) => entry.slotId == slotId);
        if (index < 0) return null;
        return (
          entries: fxRemoveRange(current, index, index + 1),
          groupId: null,
        );
      });

  /// Moves the entry [slotId] of [from]'s chain into [to]'s chain at [at],
  /// with its settings. It gets a new slot id there. `into` is the edit of
  /// [to]'s chain and `out` the edit of [from]'s, which is null when the entry
  /// never arrived.
  // ignore: prefer_void_public_cubit_methods
  Future<({FxEditResult into, FxEditResult? out})> carryEntry(
    FxDestination from,
    String slotId,
    FxDestination to, {
    required int at,
  }) async {
    final source = from.address;
    final entry = source == null
        ? null
        : _currentChain(source)
              ?.where((entry) => entry.slotId == slotId)
              .firstOrNull;
    if (source == null || entry == null) {
      return (into: const FxEditResult(FxEditStatus.refused), out: null);
    }
    final into = await _insert(to, [_alone(entry)], at: at);
    if (!into.committed || into.status == FxEditStatus.stale) {
      return (into: into, out: null);
    }
    return (into: into, out: await removeEntry(source, slotId));
  }

  /// Makes [choice] the whole chain of [destination]. A factory rack comes
  /// with the pedals its preset has switched on; the others are its spares
  /// ([fxSpareModules]).
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> replaceSound(
    FxDestination destination,
    FxLibraryChoice choice,
  ) {
    final address = destination.address;
    final placement = destination.defaultPlacement;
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
    final added = withFreshSlotIds(
      on.isEmpty ? _entriesFor(choice, placement: placement) : on,
    );
    if (address == null || added.isEmpty) {
      return Future.syncValue(const FxEditResult(FxEditStatus.refused));
    }
    return _editChain(
      address,
      (_) =>
          (entries: added, groupId: added.first.rack?.id ?? added.first.slotId),
    );
  }

  /// Calls [address]'s whole chain [name], as one rack with [art]: what it
  /// was just saved as. Nothing about its sound changes.
  // ignore: prefer_void_public_cubit_methods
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
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> restoreChain(
    FxAddress address,
    List<TrackEffect> before, {
    required List<TrackEffect> after,
  }) => _editChain(
    address,
    (current) =>
        (entries: fxRestored(before, current, after: after), groupId: null),
  );

  /// Moves one current group to the requested stage.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> setGroupPlacement(
    FxAddress address,
    String groupId,
    FxPlacement placement,
  ) => _editChain(address, (current) {
    final group = fxChainGroups(current)
        .where((entry) => fxGroupId(entry) == groupId)
        .firstOrNull;
    if (group == null ||
        address.stage == FxStage.output ||
        address.stage == FxStage.allTracks) {
      return null;
    }
    return (
      entries: fxSetGroupPlacement(current, group.start, group.end, placement),
      groupId: groupId,
    );
  });

  /// Changes one effect's power by stable identity, even after a reorder.
  // ignore: prefer_void_public_cubit_methods
  FxEditResult setEffectEnabled(
    FxAddress address,
    String slotId, {
    required bool enabled,
  }) {
    final chain = _currentChain(address);
    final index = chain?.indexWhere((entry) => entry.slotId == slotId) ?? -1;
    if (index < 0 || isClosed) {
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
      FxStage.input => _repository.setMonitorEffectEnabled(
        input: address.index,
        index: index,
        enabled: enabled,
      ),
      FxStage.loop => _repository.setLaneEffectEnabled(
        channel: address.index,
        lane: address.lane!,
        index: index,
        enabled: enabled,
      ),
      FxStage.track => _repository.setTrackEffectEnabled(
        channel: address.index,
        index: index,
        enabled: enabled,
      ),
      FxStage.allTracks => _repository.setAllTracksEffectEnabled(
        index: index,
        enabled: enabled,
      ),
      FxStage.output => _repository.setOutputEffectEnabled(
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
  // ignore: prefer_void_public_cubit_methods
  FxEditResult setGroupEnabled(
    FxAddress address,
    String groupId, {
    required bool enabled,
  }) {
    final chain = _currentChain(address);
    if (chain == null || isClosed) {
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
      if (!_repository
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
  // ignore: prefer_void_public_cubit_methods
  FxEditResult setChainEnabled(FxAddress address, {required bool enabled}) {
    final chain = _currentChain(address);
    if (isClosed || chain == null) {
      return const FxEditResult(FxEditStatus.refused);
    }
    // A chain the rig holds no settings for has never been switched off.
    // One switched off because it did not fit (#1515) reads as off, and
    // switching it on is refused until the rig has room for it.
    // A switch off is weighed against the saved switch, so a held chain can
    // still be switched off for good.
    final held = _repository.fxChainHeld(address);
    final saved = _repository.chainEnabledAt(address) ?? true;
    final current = enabled ? !held && saved : saved;
    if (current == enabled || (!enabled && chain.isEmpty)) {
      return const FxEditResult(FxEditStatus.unchanged);
    }
    if (held && enabled && !_repository.fxHeldChainFits(address)) {
      return const FxEditResult(FxEditStatus.overBudget);
    }
    // A chain no control reaches charges nothing while it is off (#1723).
    if (!held && enabled) {
      final grows = _repository.fxGrowthNs(
        const {},
        chainSwitches: {address: true},
      );
      if (grows > 0 && grows > _repository.fxRoomNs) {
        return const FxEditResult(FxEditStatus.overBudget);
      }
    }
    if (!_repository.setChainEnabledAt(address, enabled: enabled).isOk) {
      return const FxEditResult(FxEditStatus.refused);
    }
    _persistence.ordinaryChain(address, enabled: enabled);
    _persistence.scheduleSave(address, _settings);
    return const FxEditResult(FxEditStatus.applied);
  }

  /// Sets when the effects of track [channel] are heard on the inputs it
  /// records (SEG-125), and saves it for the next start.
  ///
  /// Turning it on is [FxEditStatus.overBudget] when there is no room.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> setMonitorThrough(
    int channel,
    MonitorThrough mode,
  ) async {
    // A session on its way in brings its own, and would lose or save this one.
    if (isClosed || _persistence.sessionTransitionActive) {
      return const FxEditResult(FxEditStatus.refused);
    }
    if (_repository.monitorThrough(channel) != mode) {
      final result = _repository.setMonitorThrough(
        channel: channel,
        mode: mode,
      );
      if (result == EngineResult.capacity) {
        return const FxEditResult(FxEditStatus.overBudget);
      }
      if (!result.isOk) return const FxEditResult(FxEditStatus.refused);
    }
    // Saved even when it is on already: the last save may have failed.
    try {
      await _persistence.trackSave(
        _settings.saveTrackMonitorThrough(
          channel,
          mode == MonitorThrough.off ? null : mode.name,
        ),
      );
    } on Object {
      return const FxEditResult(FxEditStatus.unsaved);
    }
    return const FxEditResult(FxEditStatus.applied);
  }

  /// Moves one built-in parameter without replacing the DSP chain.
  // ignore: prefer_void_public_cubit_methods
  FxEditResult setParameter(
    FxAddress address,
    String slotId,
    int parameter,
    double value,
  ) {
    final chain = _currentChain(address);
    final index = chain?.indexWhere((entry) => entry.slotId == slotId) ?? -1;
    if (index < 0 || isClosed || !value.isFinite || value < 0 || value > 1) {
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
  /// ([fxEntryResets]). It is weighed once, as a whole, so it lands whole or
  /// not at all.
  // ignore: prefer_void_public_cubit_methods
  FxEditResult resetEffect(FxAddress address, String slotId) {
    final chain = _currentChain(address);
    final index = chain?.indexWhere((entry) => entry.slotId == slotId) ?? -1;
    if (index < 0 || isClosed) {
      return const FxEditResult(FxEditStatus.refused);
    }
    final effect = chain![index];
    if (effect is! BuiltInEffect) {
      return const FxEditResult(FxEditStatus.refused);
    }
    final resets = fxEntryResets(effect);
    if (resets.isEmpty) return const FxEditResult(FxEditStatus.unchanged);
    if (_overBudget(address, chain, [
      ...chain.sublist(0, index),
      fxEntryWithSettings(effect, resets),
      ...chain.sublist(index + 1),
    ])) {
      return const FxEditResult(FxEditStatus.overBudget);
    }
    for (final MapEntry(key: param, :value) in resets.entries) {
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
      FxStage.input => _repository.setMonitorEffectParam(
        input: address.index,
        index: index,
        param: parameter,
        value: value,
      ),
      FxStage.loop => _repository.setLaneEffectParam(
        channel: address.index,
        lane: address.lane!,
        index: index,
        param: parameter,
        value: value,
      ),
      FxStage.track => _repository.setTrackEffectParam(
        channel: address.index,
        index: index,
        param: parameter,
        value: value,
      ),
      FxStage.allTracks => _repository.setAllTracksEffectParam(
        index: index,
        param: parameter,
        value: value,
      ),
      FxStage.output => _repository.setOutputEffectParam(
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

  /// Applies one group's channel handling to its current members.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> setGroupChannels(
    FxAddress address,
    String groupId,
    FxChannels channels,
  ) => _editChain(address, (current) {
    final group = fxChainGroups(current)
        .where((entry) => fxGroupId(entry) == groupId)
        .firstOrNull;
    if (group == null) return null;
    final writes = fxGroupChannelWrites(group, channels);
    if (writes.isEmpty) return (entries: current, groupId: groupId);
    final next = List<TrackEffect>.of(current);
    for (final write in writes.entries) {
      final effect = current[write.key];
      next[write.key] = switch (effect) {
        BuiltInEffect() => effect.copyWith(channels: write.value),
        PluginEffect() => effect.copyWith(channels: write.value),
      };
    }
    return (entries: next, groupId: groupId);
  });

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

  /// Weighs what appending each of [additions] to [chain], the entries at
  /// [address] now, would cost ([LooperRepository.fxGrowthNs]) against the
  /// processing left ([LooperRepository.fxRoomNs]), into
  /// [FxState.fitsRoom] by each addition's key.
  void weighAdditions(
    FxAddress address,
    List<TrackEffect> chain,
    Map<String, List<TrackEffect>> additions,
  ) {
    final room = _repository.fxRoomNs;
    emit(
      state.copyWith(
        fitsRoom: {
          for (final MapEntry(:key, value: added) in additions.entries)
            key:
                chain.length + added.length <= kTrackEffectMax &&
                _repository.fxGrowthNs({
                      address: [...chain, ...added],
                    }) <=
                    room,
        },
      ),
    );
  }

  /// Weighs what appending [added] to each of [chains] would cost there
  /// against the processing and the places left, into [FxState.fitsAt].
  void weighPlaces(
    Map<FxAddress, List<TrackEffect>> chains,
    List<TrackEffect> added,
  ) {
    final room = _repository.fxRoomNs;
    emit(
      state.copyWith(
        fitsAt: {
          for (final MapEntry(key: address, value: chain) in chains.entries)
            address:
                chain.length + added.length <= kTrackEffectMax &&
                _repository.fxGrowthNs({
                      address: [...chain, ...added],
                    }) <=
                    room,
        },
      ),
    );
  }

  /// Points the page at [destination] outright — for an entry from somewhere
  /// that already knows the target (an FX marker, a pedal assignment).
  void show(FxDestination destination) => emit(
    state.copyWith(
      kind: destination.kind,
      index: destination.index,
      part: destination.part,
    ),
  );
}
