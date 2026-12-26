import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/track_effects.dart';

/// Resolves a typed [FxBindingTarget] against the live rig — the app-side
/// half of the binding model (VGV).
///
/// This is the ONLY place a binding meets `looper_repository`, which is what
/// keeps the repository packages free of a looper dependency: they carry
/// bindings as opaque strings, `ControlCubit` decodes them, and this resolver
/// turns the decoded target into the part 3a per-chain / per-slot `enabled`
/// calls.
///
/// ## Unresolvable targets go inert (A9)
///
/// Every method returns `null` / `false` rather than guessing when the target
/// does not name something that exists — a chain on a stage the rig has not
/// configured, a [FxSlotTarget] whose `slotId` is no longer in the chain, or a
/// [FxRackTarget] whose rack was removed or replaced.
/// It NEVER falls back to the containing chain or to the slot that now sits at
/// the old position: a stomp bound to a reverb must not start bypassing the
/// delay that replaced it. A stale binding is a no-op with an unlit LED, and
/// the assignment screen shows it as broken (R25).
extension FxBindingResolver on LooperRepository {
  /// Every target the live rig can currently offer a binding, in signal
  /// order: each configured chain, then each of its groups — a rack followed
  /// by its own modules, or a standalone effect.
  ///
  /// What the assignment screens' pickers list. Only slots carrying a stable
  /// `slotId` are offered — an entry without one cannot be re-found after a
  /// reorder, so binding to it would create a target that silently goes stale
  /// on the next edit (A9).
  ///
  /// Every rack INSTANCE is offered (#1711). A chain that is one rack end to
  /// end ([fxSoleRack]) offers that rack in place of its whole-chain row: to
  /// the player it IS the rack, and the rack's target switches what the
  /// rack's card on the Effects page switches, so the card and the pedal's
  /// LED always agree. A binding to such a chain made before still resolves.
  List<FxBindingTarget> availableBindingTargets() {
    final targets = <FxBindingTarget>[];
    void add(FxAddress address, List<TrackEffect> entries) {
      // A track whose recording brought effects is more than its own rack.
      if (fxSoleRack(entries) == null || chainsWith(address).length > 1) {
        targets.add(FxChainTarget(address));
      }
      for (final group in fxChainGroups(entries)) {
        final rack = group.rack;
        if (rack != null) {
          targets.add(FxRackTarget(address: address, rackId: rack.id));
        }
        for (final fx in group.entries) {
          final slotId = fx.slotId;
          if (slotId != null) {
            targets.add(FxSlotTarget(address: address, slotId: slotId));
          }
        }
      }
    }

    for (final input in allMonitors().keys.toList()..sort()) {
      if (inputChainRests(input)) continue; // not heard, nor shown
      add(FxAddress(stage: FxStage.input, index: input), monitorEffects(input));
    }
    final laneKeys = allLaneChains().keys.toList()
      ..sort(
        (a, b) => a.$1 == b.$1 ? a.$2.compareTo(b.$2) : a.$1.compareTo(b.$1),
      );
    for (final key in laneKeys) {
      add(
        FxAddress(stage: FxStage.loop, index: key.$1, lane: key.$2),
        laneEffects(key.$1, key.$2),
      );
    }
    for (final channel in allTrackChains().keys.toList()..sort()) {
      add(
        FxAddress(stage: FxStage.track, index: channel),
        trackEffects(channel),
      );
    }
    // The All tracks chain always exists, so it is always offerable.
    add(const FxAddress(stage: FxStage.allTracks), allTracksEffects);
    // Every destination the OPEN DEVICE has, not only the ones already
    // carrying a chain: a destination exists because the interface has the
    // jacks, and a picker that hid the empty ones would have nowhere to point
    // a binding at the chain the player is about to build there.
    for (var bus = 0; bus < state.outputBusCount; bus++) {
      add(FxAddress(stage: FxStage.output, index: bus), outputEffects(bus));
    }
    return targets;
  }

  /// The chains that switch with the one at [address]: a track's own takes
  /// those its recording brought from its inputs with it ([trackChains]).
  List<FxAddress> chainsWith(FxAddress address) {
    final track = address.stage != FxStage.track
        ? null
        : state.tracks
              .where((track) => track.channel == address.index)
              .firstOrNull;
    return track == null
        ? [address]
        : [for (final chain in trackChains(track)) chain.address];
  }

  /// The chains to write when the one at [address] is switched. Off leaves an
  /// empty chain as it is beside others with effects, so that what is added to
  /// it later is heard; on reaches it too.
  Set<FxAddress> chainsSwitchedWith(
    FxAddress address, {
    required bool enabled,
  }) => {...chainsWith(address), if (enabled) address};

  /// Whether the effects [target] switches are on by their own switch and
  /// silent for want of room.
  bool bindingHeld(FxBindingTarget target) =>
      (bindingEnabled(target) ?? false) && !bindingOn(target)!;

  /// The target's current `enabled` state, or `null` when it does not
  /// resolve. A track's effects are on while any of its chains is.
  bool? bindingEnabled(FxBindingTarget target) {
    switch (target) {
      case FxChainTarget(:final address):
        if (chainEnabledAt(address) == null) return null;
        return chainsWith(address).any((at) => chainEnabledAt(at) ?? false);
      case FxSlotTarget(:final address, :final slotId):
        final index = _slotIndex(address, slotId);
        if (index == null) return null;
        return chainEntriesAt(address)![index].enabled;
      case FxRackTarget(:final address, :final rackId):
        return fxRackGroupIn(chainEntriesAt(address), rackId)?.isOn;
    }
  }

  /// Whether [target] reads on to a pedal, or `null` when it does not resolve:
  /// what a press switches from. Its own switch ([bindingEnabled]), but a chain
  /// held off for room (#1515) reads off whatever its switch says, so a press
  /// asks for on.
  bool? bindingOn(FxBindingTarget target) {
    final enabled = bindingEnabled(target);
    return switch (target) {
      FxChainTarget(:final address) when enabled ?? false => chainsWith(
        address,
      ).any((at) => (chainEnabledAt(at) ?? false) && !fxChainHeld(at)),
      _ => enabled,
    };
  }

  /// Whether a pedal's LED for [target] is lit, or `null` when [target] does
  /// not resolve: what the Effects page shows for it.
  ///
  /// A chain or a rack lights with its own switch, as its power button reads;
  /// a chain held off for room is dark ([bindingOn]).
  /// An effect lights only while it sounds — its own switch, its rack's and
  /// its chain's all on, the chain not held off for room (#1515) — as the
  /// page dims a pedal whose rack or chain is off. Pressing still flips the
  /// effect's own switch ([bindingEnabled]). Nothing lights on a chain at
  /// rest: the own chain of a linked pair's right input (SEG-256).
  bool? bindingLit(FxBindingTarget target) {
    final on = bindingOn(target);
    if (on == null) return null;
    if (chainRests(target.address)) return false;
    return switch (target) {
      FxChainTarget() || FxRackTarget() => on,
      FxSlotTarget(:final address, :final slotId) =>
        chainEntriesAt(
              address,
            )![_slotIndex(address, slotId)!].effectiveEnabled &&
            chainEnabledAt(address)! &&
            !fxChainHeld(address),
    };
  }

  /// Whether the chain at [address] is kept but not heard.
  bool chainRests(FxAddress address) =>
      address.stage == FxStage.input && inputChainRests(address.index);

  /// Writes [enabled] to [target]. A no-op when the target does not resolve,
  /// or when it already holds that value. Switching a held chain on is never
  /// one: it asks for the room again.
  ///
  /// Returns whether anything was written, so a caller can skip the persist
  /// and the LED re-projection a no-op would not need.
  bool setBindingEnabled(FxBindingTarget target, {required bool enabled}) {
    final now = enabled ? bindingOn(target) : bindingEnabled(target);
    if (now != !enabled) return false;
    return switch (target) {
      FxChainTarget(:final address) => _setChainsWith(
        address,
        enabled: enabled,
      ),
      FxSlotTarget(:final address, :final slotId) => _setSlotEnabled(
        address,
        slotId,
        enabled: enabled,
      ),
      FxRackTarget(:final address, :final rackId) => setRackEnabled(
        address: address,
        rackId: rackId,
        enabled: enabled,
      ).isOk,
    };
  }

  bool _setChainsWith(FxAddress address, {required bool enabled}) {
    var written = false;
    for (final at in chainsSwitchedWith(address, enabled: enabled)) {
      if (chainEnabledAt(at) == enabled && !(enabled && fxChainHeld(at))) {
        continue;
      }
      written = setChainEnabledAt(at, enabled: enabled).isOk || written;
    }
    return written;
  }

  /// The chain-level `enabled` flag at [address] (its effects power), or
  /// `null` when that chain does not exist in the rig. The one per-stage read
  /// both a pedal binding and the Effects page go through.
  bool? chainEnabledAt(FxAddress address) {
    if (chainEntriesAt(address) == null) return null;
    return switch (address.stage) {
      FxStage.input => monitorChainEnabled(address.index),
      // Non-null: `chainEntriesAt` above already rejected a lane-less Loop
      // address, so this branch is unreachable without one.
      FxStage.loop => laneChainEnabled(address.index, address.lane!),
      FxStage.track => trackChainEnabled(address.index),
      FxStage.allTracks => allTracksChainEnabled,
      FxStage.output => outputChainEnabled(address.index),
    };
  }

  /// Writes the chain-level `enabled` flag at [address] through its stage's
  /// own writer: the one per-stage write both a pedal binding and the Effects
  /// page go through. The caller has resolved [address] ([chainEnabledAt]).
  EngineResult setChainEnabledAt(FxAddress address, {required bool enabled}) {
    return switch (address.stage) {
      FxStage.input => setMonitorChainEnabled(
        input: address.index,
        enabled: enabled,
      ),
      FxStage.loop => setLaneChainEnabled(
        channel: address.index,
        lane: address.lane!, // resolved by the caller; see `chainEntriesAt`
        enabled: enabled,
      ),
      FxStage.track => setTrackChainEnabled(
        channel: address.index,
        enabled: enabled,
      ),
      FxStage.allTracks => setAllTracksChainEnabled(enabled: enabled),
      FxStage.output => setOutputChainEnabled(
        bus: address.index,
        enabled: enabled,
      ),
    };
  }

  bool _setSlotEnabled(
    FxAddress address,
    String slotId, {
    required bool enabled,
  }) {
    final index = _slotIndex(address, slotId);
    if (index == null) return false;
    return switch (address.stage) {
      FxStage.input => setMonitorEffectEnabled(
        input: address.index,
        index: index,
        enabled: enabled,
      ).isOk,
      FxStage.loop => setLaneEffectEnabled(
        channel: address.index,
        lane: address.lane!, // resolved above; see `chainEntriesAt`
        index: index,
        enabled: enabled,
      ).isOk,
      FxStage.track => setTrackEffectEnabled(
        channel: address.index,
        index: index,
        enabled: enabled,
      ).isOk,
      FxStage.allTracks => setAllTracksEffectEnabled(
        index: index,
        enabled: enabled,
      ).isOk,
      FxStage.output => setOutputEffectEnabled(
        bus: address.index,
        index: index,
        enabled: enabled,
      ).isOk,
    };
  }

  /// The CURRENT position of [slotId] within [address]'s chain, or `null` when
  /// no entry carries that id — the indirection that makes a binding survive
  /// inserts and reorders (A9).
  int? _slotIndex(FxAddress address, String slotId) =>
      fxSlotIndexIn(chainEntriesAt(address), slotId);
}

/// The position of the entry [slotId] in the chain [entries], or `null` when
/// the chain (null) or the slot is gone.
int? fxSlotIndexIn(List<TrackEffect>? entries, String slotId) {
  if (entries == null) return null;
  for (var i = 0; i < entries.length; i++) {
    if (entries[i].slotId == slotId) return i;
  }
  return null;
}

/// The rack [rackId] in the chain [entries], or `null` when the chain (null)
/// or the rack is gone.
FxChainGroup? fxRackGroupIn(List<TrackEffect>? entries, String rackId) {
  if (entries == null) return null;
  return fxChainGroups(entries)
      .where((group) => group.rack?.id == rackId)
      .firstOrNull;
}
