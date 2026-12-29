import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/binding_scope.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/pedal_binding.dart';
import 'package:segno/control/binding/track_effects.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/model/foot_mixer.dart';

/// How what a pedal drives reads: its own switch, and whether it is heard
/// (an effect that is on in a chain that is off is not).
typedef FxTargetReading = ({bool on, bool sounds});

/// Whether what a pedal switches is on, which its light shows: full when true,
/// dim when false, dark when null. It is what the first of its Press and Hold
/// with something to switch reads; [press] and [hold] are null for one with
/// nothing to switch. FX and Custom both ask here.
bool? pedalSwitchIsOn({required bool? press, required bool? hold}) =>
    press ?? hold;

/// What a BOUND switch reads in FX mode: `lit` whether what it switches is on
/// ([pedalSwitchIsOn]), `stale` when
/// the binding no longer resolves (R25), and what its press and its hold
/// each drive, null when that is gone or the switch has no hold.
typedef FxSwitchReading = ({
  bool? lit,
  bool stale,
  FxTargetReading? press,
  FxTargetReading? hold,
});

/// Why a refused FX-mode stomp changed nothing.
enum FootFxRefusal {
  /// The bound effect or chain is no longer in the rig.
  unavailable,

  /// The chain is held off, and there is no room to switch it on.
  noRoom,

  /// The rig refused the write.
  failed,
}

/// What one switch does on the FX face (pen 10/03, #1229).
enum FootFxRole {
  /// Runs the FX binding the player gave it ([footFxAssigned]).
  binding,

  /// An unbound track switch: toggles the effects of its column's track or
  /// input.
  ownChain,

  /// Turns the page of tracks or inputs; its Hold switches between them.
  bank,

  /// Back to the mode FX was entered from.
  exit,

  /// Rec/Play, Stop or Undo: does its own looper job, as in Record
  /// (`FxPedals`: they keep their jobs in FX mode).
  looper,

  /// Does nothing in FX mode: an unbound Clear.
  inert,
}

/// What a press or a hold of a pedal drives on the FX face.
class FootFxTarget extends Equatable {
  /// Creates a [FootFxTarget].
  const new({
    required this.target,
    required this.entries,
    required this.reading,
    this.momentary = false,
  });

  /// The target as it resolves now (the selected track for a selected-scope
  /// binding), or null when it does not decode.
  final FxBindingTarget? target;

  /// The chain the target reaches, in signal order, or null when that chain
  /// does not exist. The face names the target from it.
  final List<TrackEffect>? entries;

  /// How it reads now, or null when it no longer resolves: the pedal stays
  /// pressable and is refused with a notice.
  final FxTargetReading? reading;

  /// Whether it is on only while the pedal is held.
  final bool momentary;

  /// The effect a slot target names, or null.
  TrackEffect? get slot => switch (target) {
    FxSlotTarget(:final slotId) =>
      entries?.where((entry) => entry.slotId == slotId).firstOrNull,
    _ => null,
  };

  @override
  List<Object?> get props => [target, entries, reading, momentary];
}

/// One switch on the FX face.
class FootFxPedal extends Equatable {
  /// Creates one switch's projection.
  const new({
    required this.button,
    required this.role,
    this.press,
    this.hold,
    this.isOn,
    this.channel,
    this.input,
    this.own,
    this.effects = const [],
  });

  /// The physical switch.
  final PedalButton button;

  /// What it does.
  final FootFxRole role;

  /// What a press drives: its binding's target, or an unbound track switch's
  /// own chain. Null for a switch that drives no effect, as one over an input
  /// with none.
  final FootFxTarget? press;

  /// What a hold drives, or null.
  final FootFxTarget? hold;

  /// Whether what it switches is on, or null when it has nothing to switch
  /// ([pedalSwitchIsOn]).
  final bool? isOn;

  /// The track a track switch's column shows in Tracks.
  final int? channel;

  /// The live input or instrument it shows in Inputs, or null past the last.
  final int? input;

  /// The chain of that track or input. A linked pair plays its left input's.
  final FxAddress? own;

  /// Its effects, in signal order (a track's from [trackChains]).
  final List<TrackEffect> effects;

  /// Whether [drives] is the whole chain this switch's column shows.
  bool isOwnChain(FootFxTarget drives) =>
      drives.target is FxChainTarget && isInOwnChain(drives);

  /// Whether [drives] is in the chain this switch's column shows.
  bool isInOwnChain(FootFxTarget drives) => switch (drives.target?.address) {
    null => false,
    final at => at.stage == own?.stage && at.index == own?.index,
  };

  /// Whether a press would switch the column's own chain with nothing in it.
  bool get emptyChain => switch (press) {
    null => false,
    final press => isOwnChain(press) && effects.isEmpty,
  };

  @override
  List<Object?> get props => [
    button,
    role,
    press,
    hold,
    isOn,
    channel,
    input,
    own,
    effects,
  ];
}

/// Every switch of the FX face. Equatable, so the face rebuilds only when
/// what it draws changes, not on every meter tick.
class FootFxProjection extends Equatable {
  /// Creates a complete projection.
  const new(
    this.pedals, {
    required this.view,
    required this.channelCount,
    required this.jackCount,
  });

  /// All ten switches.
  final Map<PedalButton, FootFxPedal> pedals;

  /// Tracks or Inputs, and the page in view.
  final FootMixerSelection view;

  /// How many tracks or inputs there are.
  final int channelCount;

  /// How many of the inputs' first positions are the device's jacks.
  final int jackCount;

  /// The read of [button].
  FootFxPedal operator [](PedalButton button) => pedals[button]!;

  @override
  List<Object?> get props => [pedals, view, channelCount, jackCount];
}

/// Reads one FX chain's entries, or null when the chain does not exist.
typedef FxChainLookup = List<TrackEffect>? Function(FxAddress address);

/// The binding the player gave [button] where the face is now, or null. In
/// Tracks the bank in view picks it. In Inputs the first page uses bank A's
/// and the second bank B's, and the pages after them have none: the plate has
/// two banks of assignments.
PedalBinding? footFxAssigned(ControlState control, PedalButton button) {
  final view = control.footFx;
  final paged =
      view.domain == FootMixerDomain.inputs &&
      PedalBindingKey.isBankKeyed(button);
  if (paged && view.page >= PedalBindingKey.bankCount) return null;
  return control.bindings.lookup(
    button,
    bank: paged ? view.page : control.activeBank,
  );
}

/// The binding [button] runs in FX mode: the player's ([footFxAssigned]), or
/// in Inputs the one that switches the effects of its column's input, so an
/// input is switched, saved and refused as one with a footswitch of its own
/// is. Null when it has neither, as over an input with no effects.
PedalBinding? footFxBinding(
  ControlState control,
  LooperState looper,
  PedalButton button, {
  required FxChainLookup chainAt,
}) {
  final assigned = footFxAssigned(control, button);
  if (assigned != null) return assigned;
  final own = _inputChain(looper, _inputOf(control, looper, button));
  if (own == null || (chainAt(own)?.isEmpty ?? true)) return null;
  return PedalBinding(
    key: PedalBindingKey(button: button, bank: 0),
    target: FxChainTarget(own).canonicalString(),
  );
}

/// The input over [button] in Inputs, or null.
int? _inputOf(ControlState control, LooperState looper, PedalButton button) =>
    control.footFx.domain == FootMixerDomain.inputs &&
        PedalBindingKey.isBankKeyed(button)
    ? footMixerSlotChannel(
        looper,
        control.footFx,
        button.index - PedalButton.track1.index,
      )
    : null;

/// The chain [input] plays, its pair's left one's when it is linked, or null
/// for one that cannot be worked on.
FxAddress? _inputChain(LooperState looper, int? input) =>
    input == null || !footMixerInputAvailable(looper, input)
    ? null
    : FxAddress(
        stage: FxStage.input,
        index: looper.inputSetup.pairOf(input) ?? input,
      );

/// Projects every switch of the FX face from Control's state and the rig.
///
/// Bound switches, and every track switch in Inputs, read
/// [ControlState.fxSwitches], the same values the LEDs
/// project, so the face and the plate cannot disagree. Pure.
/// [chainAt] reads the chains a binding reaches (`LooperRepository`'s
/// `chainEntriesAt`), so the face can name them.
FootFxProjection projectFootFx(
  ControlState control,
  LooperState looper, {
  required FxChainLookup chainAt,
}) {
  final view = control.footFx;
  final inputs = view.domain == FootMixerDomain.inputs;
  return FootFxProjection(
    Map.unmodifiable({
      for (final button in PedalButton.values)
        button: _project(control, looper, button, chainAt),
    }),
    view: inputs ? view : FootMixerSelection(page: control.activeBank),
    channelCount: footMixerChannels(looper, view.domain).length,
    jackCount: inputs ? footMixerJacks(looper) : 0,
  );
}

FootFxPedal _project(
  ControlState control,
  LooperState looper,
  PedalButton button,
  FxChainLookup chainAt,
) {
  switch (button) {
    case PedalButton.mode:
      return FootFxPedal(button: button, role: FootFxRole.exit);
    case PedalButton.bank:
      return FootFxPedal(button: button, role: FootFxRole.bank);
    case PedalButton.recPlay ||
        PedalButton.stop ||
        PedalButton.undo ||
        PedalButton.clear ||
        PedalButton.track1 ||
        PedalButton.track2 ||
        PedalButton.track3 ||
        PedalButton.track4:
      break;
  }
  final inputs = control.footFx.domain == FootMixerDomain.inputs;
  final onTrackPedal = PedalBindingKey.trackButtons.contains(button);
  final input = _inputOf(control, looper, button);
  final channel = onTrackPedal && !inputs
      ? control.bankBaseChannel + button.index - PedalButton.track1.index
      : null;
  final track = channel != null && channel < looper.tracks.length
      ? looper.tracks[channel]
      : null;
  // A chain the effects budget holds off is on by its own switch and silent.
  final chainOn = track != null && trackEffectsOn(track, looper.fxHeld);
  final own = channel == null
      ? _inputChain(looper, input)
      : FxAddress(stage: FxStage.track, index: channel);
  final effects = track != null
      ? _effectsOf(track)
      : own != null && inputs
      ? chainAt(own) ?? const <TrackEffect>[]
      : const <TrackEffect>[];
  final binding = footFxBinding(control, looper, button, chainAt: chainAt);
  if (binding != null) {
    final reading = control.fxSwitches[button];
    FootFxTarget drives(
      FxBindingTarget? decoded,
      BindingScope scope,
      BindingBehavior behavior,
      FxTargetReading? reading,
    ) {
      final target = decoded == null
          ? null
          : resolveBindingTarget(decoded, scope, control.cursor);
      return FootFxTarget(
        target: target,
        entries: switch (target) {
          null => null,
          FxChainTarget(:final address) => fxChainEntries(
            looper,
            address,
            chainAt: chainAt,
          ),
          _ => chainAt(target.address),
        },
        reading: reading,
        momentary: behavior == BindingBehavior.momentary,
      );
    }

    return FootFxPedal(
      button: button,
      role: footFxAssigned(control, button) == null
          ? FootFxRole.ownChain
          : FootFxRole.binding,
      press: drives(
        binding.decodeTarget(),
        binding.scope,
        binding.behavior,
        reading?.press,
      ),
      hold: binding.hasHold
          ? drives(
              binding.decodeHoldTarget(),
              binding.holdScope,
              binding.holdBehavior,
              reading?.hold,
            )
          : null,
      isOn: reading?.lit,
      channel: channel,
      input: input,
      own: own,
      effects: effects,
    );
  }
  if (PedalBindingKey.keepsItsJob.contains(button)) {
    return FootFxPedal(button: button, role: FootFxRole.looper);
  }
  if (!onTrackPedal) {
    return FootFxPedal(button: button, role: FootFxRole.inert);
  }
  return FootFxPedal(
    button: button,
    role: FootFxRole.ownChain,
    press: track == null || own == null
        ? null
        : FootFxTarget(
            target: FxChainTarget(own),
            entries: effects,
            reading: (on: chainOn, sounds: chainOn),
          ),
    isOn: effects.isEmpty ? null : chainOn,
    channel: channel,
    input: input,
    own: own,
    effects: effects,
  );
}

/// The effects a switch of the whole chain at [address] turns on and off, or
/// null when there is no such chain. A track's are all of [trackChains].
List<TrackEffect>? fxChainEntries(
  LooperState looper,
  FxAddress address, {
  required FxChainLookup chainAt,
}) => address.stage == FxStage.track && address.index < looper.tracks.length
    ? _effectsOf(looper.tracks[address.index])
    : chainAt(address);

List<TrackEffect> _effectsOf(Track track) => [
  for (final chain in trackChains(track)) ...chain.effects,
];
