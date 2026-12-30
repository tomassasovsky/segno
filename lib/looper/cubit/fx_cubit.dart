import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_trial.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_library_choice.dart';

export 'package:segno/looper/application/fx_edits.dart'
    show FxEditResult, FxEditStatus, FxSwitchResult;

part 'fx_state.dart';

/// Where the Effects page is pointed, and what each strip remembers.
///
/// Keeps the route's selection and the trial it plays, and no chain copy. The
/// edits themselves are the app-wide [FxEdits], which other owners share; this
/// adds only that one is stale for a page that has moved on.
///
/// Per-kind memory rather than one selection, because the pen's Sound type row
/// switches between three strips that each keep their place: coming back to
/// Live inputs after a look at Outputs lands on the input that was open, not
/// on the first one (accepted design, "Back and context switches preserve each
/// strip's position").
class FxCubit({
  required final LooperRepository _repository,
  required final FxEdits _edits,
  // The editor's bloc parser reads this nullable parameter as a method.
  // ignore: prefer_void_public_cubit_methods
  FxDestination? initial,
}) extends Cubit<FxState> {
  /// Creates an [FxCubit] pointed at [initial].
  this : super(initial == null ? const FxState() : FxState.at(initial)) {
    _trialsEnded = _edits.trialsEnded.listen(_showNoTrial);
  }

  late final StreamSubscription<FxAddress> _trialsEnded;

  /// Makes [edit] for this page. It is stale once the page is gone, or points
  /// elsewhere than at [on] when that is given.
  Future<FxEditResult> _edit(
    Future<FxEditResult> Function() edit, {
    FxDestination? on,
  }) async {
    bool left() => isClosed || (on != null && state.destination != on);
    if (left()) return const FxEditResult(FxEditStatus.stale);
    final result = await edit();
    if (result.status != FxEditStatus.applied || !left()) return result;
    return FxEditResult(
      FxEditStatus.stale,
      groupId: result.groupId,
      before: result.before,
      after: result.after,
      chainCommitted: true,
    );
  }

  /// Makes the immediate [edit], unless the page is gone.
  FxEditResult _set(FxEditResult Function() edit) =>
      isClosed ? const FxEditResult(FxEditStatus.refused) : edit();

  FxSwitchResult _switch(FxSwitchResult Function() edit) => isClosed
      ? const FxSwitchResult(outcomes: [FxEditResult(FxEditStatus.refused)])
      : edit();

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
    final addition = isClosed
        ? null
        : _edits.addition(
            address,
            choice,
            placement: placement,
            rackId: rackId,
          );
    if (addition == null) return const FxEditResult(FxEditStatus.refused);
    final trial = addition.trial;
    final before = _trial;
    _trial = (address: address, trial: trial, groupId: addition.groupId);
    // Before the write: the chain never shows the trial as its own.
    emit(state.copyWith(trialSlots: {...state.trialSlots, ...trial.added}));
    final result = await _edits.playTrial(address, addition);
    final newest = identical(_trial?.trial, trial);
    if (!result.committed) {
      // What played before plays on when the engine never took this one.
      if (newest && !_edits.trialsAt(address).contains(trial)) {
        _trial = before;
        if (!isClosed) {
          emit(state.copyWith(trialSlots: before?.trial.added ?? const {}));
        }
      }
      return result;
    }
    if (newest && !isClosed) {
      emit(state.withTrying(choice, trialSlots: trial.added));
    }
    return result;
  }

  /// Takes the trial off its chain, which is then as it was before. Nothing
  /// to do when none is playing.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> stopTrial() async {
    final address = _trial?.address;
    if (address == null || _edits.chainAt(address) == null) {
      _trial = null;
      if (!isClosed) emit(state.withTrying(null));
      return const FxEditResult(FxEditStatus.unchanged);
    }
    return await _edits.stopTrials(address);
  }

  /// Shows that no trial plays at [address], unless a newer one already does.
  void _showNoTrial(FxAddress address) {
    if (_trial?.address != address || _edits.trialsAt(address).isNotEmpty) {
      return;
    }
    _trial = null;
    if (!isClosed) emit(state.withTrying(null));
  }

  /// Makes the trial playing at [address] part of the chain when it is of
  /// [choice]; null when it is not.
  Future<FxEditResult>? _keepTrial(FxAddress? address, FxLibraryChoice choice) {
    final playing = _trial;
    if (isClosed ||
        address == null ||
        playing?.address != address ||
        state.trying != choice) {
      return null;
    }
    final kept = _edits.keepTrial(
      address,
      playing!.trial,
      groupId: playing.groupId,
    );
    return kept == null ? null : _edit(() => kept);
  }

  @override
  Future<void> close() {
    // Leaving Effects ends a trial. The write outlives this cubit: the edits
    // and what they write to belong to the app.
    if (_trial != null) unawaited(stopTrial());
    unawaited(_trialsEnded.cancel());
    return super.close();
  }

  /// Appends one library choice to [destination] as a new group.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> appendChoice(
    FxDestination destination,
    FxLibraryChoice choice,
  ) =>
      _keepTrial(destination.address, choice) ??
      _edit(() => _edits.appendChoice(destination, choice), on: destination);

  /// Appends a library choice into the rack named by [rackId].
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> appendToRack(
    FxAddress address,
    String rackId,
    FxLibraryChoice choice,
  ) =>
      _keepTrial(address, choice) ??
      _edit(() => _edits.appendToRack(address, rackId, choice));

  /// Re-adds the factory rack [rackId] was built from ([FxEdits.replaceRack]).
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> replaceRack(
    FxDestination destination,
    String rackId,
    FxRackChoice choice,
  ) =>
      _keepTrial(destination.address, choice) ??
      _edit(
        () => _edits.replaceRack(destination, rackId, choice),
        on: destination,
      );

  /// Renames a rack without changing its stable identity.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> renameRack(
    FxAddress address,
    String rackId,
    String name,
  ) => _edit(() => _edits.renameRack(address, rackId, name));

  /// Reorders the modules of one rack by their stable slot identities.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> reorderRack(
    FxAddress address,
    String rackId,
    List<String> slotIds,
  ) => _edit(() => _edits.reorderRack(address, rackId, slotIds));

  /// Reorders complete groups, refusing stale IDs or crossing Pre/Post.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> reorderGroups(
    FxAddress address,
    List<String> groupIds,
  ) => _edit(() => _edits.reorderGroups(address, groupIds));

  /// Removes one module from a rack, retaining its other modules.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> removeRackModule(
    FxAddress address,
    String rackId,
    String slotId,
  ) => _edit(() => _edits.removeRackModule(address, rackId, slotId));

  /// Removes an entire rack with the identity the user confirmed.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> removeRack(FxAddress address, String rackId) =>
      _edit(() => _edits.removeRack(address, rackId));

  /// Removes the one effect the user chose, even if the chain was reordered.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> removeEffect(FxAddress address, String slotId) =>
      _edit(() => _edits.removeEffect(address, slotId));

  /// Puts [choice] into the chain before the entry at [at]
  /// ([FxEdits.insertChoice]).
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> insertChoice(
    FxDestination destination,
    FxLibraryChoice choice, {
    required int at,
    FxPlacement? placement,
  }) => _edit(
    () =>
        _edits.insertChoice(destination, choice, at: at, placement: placement),
  );

  /// Puts a copy of [entry] at the end of [destination]'s chain
  /// ([FxEdits.copyEntry]).
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> copyEntry(
    FxDestination destination,
    TrackEffect entry, {
    FxPlacement? placement,
  }) => _edit(() => _edits.copyEntry(destination, entry, placement: placement));

  /// Moves one effect along the chain, in or out of a rack, so that [to]
  /// entries stand before it.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> moveEntry(FxAddress address, String slotId, int to) =>
      _edit(() => _edits.moveEntry(address, slotId, to));

  /// Puts [choice]'s first effect in the place of [slotId].
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> swapEntry(
    FxAddress address,
    String slotId,
    FxLibraryChoice choice,
  ) => _edit(() => _edits.swapEntry(address, slotId, choice));

  /// Removes one effect, whether it is in a rack or on its own.
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> removeEntry(FxAddress address, String slotId) =>
      _edit(() => _edits.removeEntry(address, slotId));

  /// Moves the entry [slotId] of [from]'s chain into [to]'s chain at [at]
  /// ([FxEdits.carryEntry]).
  // ignore: prefer_void_public_cubit_methods
  Future<FxBoardResult> carryEntry(
    FxDestination from,
    String slotId,
    FxDestination to, {
    required int at,
    FxPlacement? placement,
  }) async => isClosed
      ? (status: FxEditStatus.stale, changes: const <FxChainChange>[])
      : await _edits.carryEntry(from, slotId, to, at: at, placement: placement);

  /// Makes [choice] the whole chain of [destination] ([FxEdits.replaceSound]).
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> replaceSound(
    FxDestination destination,
    FxLibraryChoice choice, {
    FxPlacement? placement,
  }) => _edit(
    () => _edits.replaceSound(destination, choice, placement: placement),
  );

  /// Calls [address]'s whole chain [name], as one rack with [art].
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> nameSound(
    FxAddress address,
    String name, {
    String? art,
  }) => _edit(() => _edits.nameSound(address, name, art: art));

  /// Puts back [before], the chain an earlier edit of [address] replaced with
  /// [after] ([FxEdits.restoreChain]).
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> restoreChain(
    FxAddress address,
    List<TrackEffect> before, {
    required List<TrackEffect> after,
  }) => _edit(() => _edits.restoreChain(address, before, after: after));

  /// Puts [changes] of several chains back, all of them or none
  /// ([FxEdits.restoreChains]).
  // ignore: prefer_void_public_cubit_methods
  Future<FxBoardResult> restoreChains(List<FxChainChange> changes) async =>
      isClosed
      ? (status: FxEditStatus.stale, changes: const <FxChainChange>[])
      : await _edits.restoreChains(changes);

  /// Puts every effect of [address]'s chain at [placement].
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> setPlacement(FxAddress address, FxPlacement placement) =>
      _edit(() => _edits.setPlacement(address, placement));

  /// Changes one effect's power by stable identity, even after a reorder.
  // ignore: prefer_void_public_cubit_methods
  FxEditResult setEffectEnabled(
    FxAddress address,
    String slotId, {
    required bool enabled,
  }) => _set(() => _edits.setEffectEnabled(address, slotId, enabled: enabled));

  /// Switches one group on or off by its stable identity
  /// ([FxEdits.setGroupEnabled]).
  // ignore: prefer_void_public_cubit_methods
  FxEditResult setGroupEnabled(
    FxAddress address,
    String groupId, {
    required bool enabled,
  }) => _set(() => _edits.setGroupEnabled(address, groupId, enabled: enabled));

  /// Switches the whole chain at [address] in or out
  /// ([FxEdits.setChainEnabled]).
  // ignore: prefer_void_public_cubit_methods
  FxEditResult setChainEnabled(FxAddress address, {required bool enabled}) =>
      _set(() => _edits.setChainEnabled(address, enabled: enabled));

  /// Switches one pedal so that it is heard or not ([FxEdits.setPedalOn]).
  // ignore: prefer_void_public_cubit_methods
  FxSwitchResult setPedalOn(
    FxAddress address,
    String slotId, {
    required bool on,
  }) => _switch(() => _edits.setPedalOn(address, slotId, on: on));

  /// Switches every chain of [addresses] on or off together
  /// ([FxEdits.setAllOn]).
  // ignore: prefer_void_public_cubit_methods
  FxSwitchResult setAllOn(Iterable<FxAddress> addresses, {required bool on}) =>
      _switch(() => _edits.setAllOn(addresses, on: on));

  /// Sets when the effects of track [channel] are heard on the inputs it
  /// records ([FxEdits.setMonitorThrough]).
  // ignore: prefer_void_public_cubit_methods
  Future<FxEditResult> setMonitorThrough(
    int channel,
    MonitorThrough mode,
  ) async => isClosed
      ? const FxEditResult(FxEditStatus.refused)
      : await _edits.setMonitorThrough(channel, mode);

  /// Moves one built-in parameter without replacing the DSP chain.
  // ignore: prefer_void_public_cubit_methods
  FxEditResult setParameter(
    FxAddress address,
    String slotId,
    int parameter,
    double value,
  ) => _set(() => _edits.setParameter(address, slotId, parameter, value));

  /// Puts every setting of [slotId] back to how the pedal comes.
  // ignore: prefer_void_public_cubit_methods
  FxEditResult resetEffect(FxAddress address, String slotId) =>
      _set(() => _edits.resetEffect(address, slotId));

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
