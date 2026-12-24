import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';

/// Resolves a typed [ControlValueTarget] against the live rig — the app-side
/// half of the continuous binding model, and the twin of part 6b's
/// [FxBindingResolver] for values rather than `enabled` flags (VGV).
///
/// This is the ONLY place a continuous mapping meets `looper_repository`, which
/// is what keeps `controller_repository` free of a looper dependency: it
/// carries mappings as opaque strings, `ControlCubit` decodes them, and this
/// resolver lists the targets the rig offers. Whether a target exists and
/// what it holds is `RigRules`', over the looper (`LooperRigReads`) or over
/// the rig in `ControlState`.
///
/// ## Unresolvable targets go inert (A9)
///
/// Every method returns `null` / `false` rather than guessing when the target
/// does not name something that exists — a chain the rig has not configured, a
/// `slotId` no longer in the chain, a parameter index past the effect type's
/// own list. It NEVER falls back to the containing chain or to whatever now
/// sits at the old position: an expression pedal bound to a filter cutoff must
/// not start sweeping the delay that replaced it. A stale mapping is a no-op,
/// and its row says so.
extension ControlValueResolver on LooperRepository {
  /// Every effect parameter the live rig can currently offer, in signal
  /// order: each configured chain's built-in effects, one entry per
  /// parameter.
  ///
  /// Only slots carrying a stable `slotId` are offered — an entry without one
  /// cannot be re-found after a reorder (A9). Hosted plugins are not offered:
  /// their parameters are addressed by plugin-assigned id rather than position
  /// and have no setter at every stage, so v1 leaves them to the on-screen
  /// controls.
  List<FxParamTarget> availableFxParamTargets() {
    final targets = <FxParamTarget>[];
    void add(FxAddress address, List<TrackEffect> entries) {
      for (final fx in entries) {
        final slotId = fx.slotId;
        if (slotId == null || fx is! BuiltInEffect) continue;
        for (final param in fxEntryControls(fx).params) {
          targets.add(
            FxParamTarget(address: address, slotId: slotId, param: param),
          );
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

  /// Every Mixer control the live rig has, in signal order: each track's
  /// volume, pan and lanes, each input's volume and its pan or its pair's
  /// balance, each instrument's level and pan, and each output bus. A Mixer
  /// control exists exactly when it is listed here.
  List<MixValueTarget> availableMixValueTargets() {
    final targets = <MixValueTarget>[];
    final rig = state;
    final inputs = rig.status.inputChannels;
    final excluded = rig.status.excludedInputMask;
    final setup = inputSetup;
    for (final track in rig.tracks) {
      targets
        ..add(TrackVolumeTarget(track.channel))
        ..add(TrackPanTarget(track.channel));
      for (var lane = 0; lane < laneCount(track.channel); lane++) {
        targets.add(LaneVolumeTarget(track.channel, lane));
      }
    }
    for (var input = 0; input < inputs; input++) {
      if ((excluded & (1 << input)) != 0) continue;
      targets.add(MonitorVolumeTarget(input));
      if (setup.pairOf(input) == null) {
        targets.add(InputPanTarget(input));
      } else if (input.isEven &&
          input + 1 < inputs &&
          (excluded & (1 << (input + 1))) == 0) {
        targets.add(PairBalanceTarget(input));
      }
    }
    // An instrument's level and pan, keyed by the instrument (#1197, D7):
    // a removed instrument's are not listed, so its bindings are unavailable.
    for (final source in rig.liveSources) {
      final instrument = source.instrument;
      if (source.kind != LiveSourceKind.instrument || instrument == null) {
        continue;
      }
      targets
        ..add(InstrumentLevelTarget(instrument))
        ..add(InstrumentPanTarget(instrument));
    }
    for (var bus = 0; bus < rig.outputBusCount; bus++) {
      targets
        ..add(OutputLevelTarget(bus))
        ..add(OutputBalanceTarget(bus));
    }
    return targets;
  }

  /// A binding's value for [target], a setting of the parameter's shown range
  /// ([fxEntryParam]), as the chain's own setting for the same value.
  ///
  /// A binding's endpoints and a controller's value (MIDI, an expression
  /// pedal, an External button) are points of the range the rack shows, which
  /// for a rack variant can be narrower than the kind's (the Drum Rack's
  /// ER rooms, 15 of the Reverb's 19 modes), as is what `RigRules.value`
  /// reports. The control layer converts each controller value with this as
  /// it comes in; holders, persistence and the chain hold the kind's setting.
  /// A target that does not resolve passes through.
  double fxKindSettingFor(FxParamTarget target, double shown) =>
      switch (_paramSlot(target)) {
        final slot? => fxEntryKindSetting(slot.effect, target.param, shown),
        null => shown,
      };

  /// The parameter that moves with [target] because its rack variant ties the
  /// two ([fxEntryWrites]: the Dub EQ's Mid Freq sets its Mid Gain), or null.
  /// It takes the same setting. A controller's write names both, so what it
  /// holds, releases and saves covers both.
  FxParamTarget? fxTiedTarget(FxParamTarget target) {
    final slot = _paramSlot(target);
    if (slot == null) return null;
    for (final param in fxEntryWrites(slot.effect, target.param, 0).keys) {
      if (param != target.param) {
        return FxParamTarget(
          address: target.address,
          slotId: target.slotId,
          param: param,
        );
      }
    }
    return null;
  }

  /// [target] as the source-keyed control it drives now
  /// ([MixValueTarget.bySource]): an instrument's level or pan resolves
  /// against the live sources, and only then are they read; every other
  /// target is itself. Null for an instrument no slot holds (#1197, D7).
  MixValueTarget? resolveMixTarget(MixValueTarget target) => switch (target) {
    InstrumentLevelTarget() ||
    InstrumentPanTarget() => target.bySource(state.liveSources),
    _ => target,
  };

  /// The CURRENT position and entry [target] names, or `null` when the chain,
  /// the slot, or the parameter index is gone (A9).
  ({int index, BuiltInEffect effect})? _paramSlot(FxParamTarget target) =>
      fxParamSlotIn(chainEntriesAt(target.address), target);
}

/// The position and entry [target] names in the chain [entries], or `null`
/// when the chain (null), the slot, or the parameter is gone (A9). A
/// parameter the entry's surface does not show ([fxEntryControls]) is gone
/// too: a rack variant fixes it, so a binding saved on it before the variant
/// moved its controls (the Parametric EQ's bell, from the low-mid band's
/// rows to the high-mid's) would move a band nobody sees.
({int index, BuiltInEffect effect})? fxParamSlotIn(
  List<TrackEffect>? entries,
  FxParamTarget target,
) {
  if (entries == null) return null;
  for (var i = 0; i < entries.length; i++) {
    final fx = entries[i];
    if (fx.slotId != target.slotId) continue;
    if (fx is! BuiltInEffect) return null;
    if (!fxEntryControls(fx).params.contains(target.param)) return null;
    return (index: i, effect: fx);
  }
  return null;
}

/// The value the Mixer control [target] holds in [mix], normalized `0..1`
/// as a mapping reads it. The caller has resolved [target]
/// ([ControlValueResolver.resolveMixTarget]); an instrument's target that
/// was not resolved has no value here (null).
double? mixValueIn(MixSettingsSnapshot mix, MixValueTarget target) {
  final value = switch (target) {
    TrackVolumeTarget(:final channel) => mix.trackLevels[channel] ?? 1,
    LaneVolumeTarget(:final channel, :final lane) =>
      mix.laneLevels[(channel, lane)] ?? 1,
    MonitorVolumeTarget(:final input) => mix.monitorLevels[input] ?? 1,
    TrackPanTarget(:final channel) => mix.trackPans[channel] ?? 0,
    InputPanTarget(:final input) => mix.inputSetup.panOf(input),
    PairBalanceTarget(:final input) => mix.inputSetup.balanceOf(input),
    OutputLevelTarget(:final bus) => mix.outputSetup.of(bus).level,
    OutputBalanceTarget(:final bus) => mix.outputSetup.of(bus).balance,
    InstrumentLevelTarget() || InstrumentPanTarget() => null,
  };
  return value == null ? null : target.fromDomain(value);
}
