import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/audio_setup/cubit/alias_rename_result.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';

/// Which board is on show: the spot, and the input open in its box.
typedef BoardPlaceShown = ({ChainSpot spot, int open, bool? shared});

/// Everything the Sound page changes, and the way back from each change.
///
/// Every edit goes to the cubit that owns the setting, and leaves one undo
/// step for the page's life, up to [most]. Notifies when a step is added or
/// taken.
class BoardEdits extends ChangeNotifier {
  /// Creates [BoardEdits] over the cubits that own what it changes. `report`
  /// tells the player about an edit that did not land.
  new({
    required this._fx,
    required this._looper,
    required this._monitors,
    required this._tempo,
    required this._backing,
    required this._inputs,
    required this._report,
  });

  /// The most steps kept.
  static const int most = 30;

  final FxCubit _fx;
  final LooperBloc _looper;
  final MonitorCubit _monitors;
  final TempoCubit _tempo;
  final BackingMixCubit _backing;
  final InputsCubit _inputs;
  final void Function(FxEditResult result, FxEditAction action) _report;

  final List<_Step> _steps = [];

  /// The levels being turned: the last one written, and for a live input what
  /// it, or each of its pair, had when the turn began.
  final Map<SoundSpot, ({double to, Map<int, double> live})> _turns = {};

  /// The live levels written and not yet confirmed.
  final Map<int, double> _writing = {};
  bool _gone = false;

  int? _throughRefused;

  /// The track whose Monitor through track was refused for lack of processing
  /// room, until the next edit or [forgetRefusal].
  int? get throughRefused => _throughRefused;

  /// Which run of steps is kept: [forget] starts another.
  int _life = 0;

  /// The board the player is looking at, which an undo returns to.
  late BoardPlaceShown here;

  /// Whether there is anything to undo.
  bool get canUndo => _steps.isNotEmpty;

  /// The board the next undo is about.
  BoardPlaceShown? get undoAt => _steps.lastOrNull?.at;

  /// Takes back the last edit. One that is refused stays to be tried again,
  /// once: whatever it was about can be gone, and must not hold the ones
  /// before it.
  Future<void> undo() async {
    if (_steps.isEmpty) return;
    final step = _steps.removeLast();
    final (place, life) = (_steps.length, _life);
    notifyListeners();
    if (await step.back() || step.refused || _gone || life != _life) return;
    _steps.insert(math.min(place, _steps.length), (
      at: step.at,
      back: step.back,
      refused: true,
    ));
    notifyListeners();
  }

  /// Forgets every step: another session or another engine is on.
  void forget() {
    _life++;
    _turns.clear();
    forgetRefusal();
    if (_steps.isEmpty) return;
    _steps.clear();
    notifyListeners();
  }

  /// Takes [throughRefused] down: the player went on to something else.
  void forgetRefusal() {
    if (_throughRefused == null) return;
    _throughRefused = null;
    notifyListeners();
  }

  /// Adds a step. [back] answers whether it was let through.
  void _push(FutureOr<bool> Function() back, {BoardPlaceShown? at}) {
    if (_gone) return;
    _throughRefused = null;
    _steps.add((at: at ?? here, back: back, refused: false));
    if (_steps.length > most) _steps.removeAt(0);
    notifyListeners();
  }

  /// Adds a step for a change made elsewhere to what the board shows.
  void keepStep(FutureOr<bool> Function() back) => _push(back);

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }

  /// Tells the player about [result] of [action], and answers whether it was
  /// let through.
  bool _say(FxEditResult result, [FxEditAction action = FxEditAction.add]) {
    if (!_gone) _report(result, action);
    return result.status != FxEditStatus.refused &&
        result.status != FxEditStatus.overBudget;
  }

  Future<FxEditResult> _chain(
    FxAddress address,
    Future<FxEditResult> edit,
  ) async {
    final at = here;
    final result = await edit;
    _say(result);
    if (result.committed && result.before != null) {
      _push(() => _restore(address, result), at: at);
    }
    return result;
  }

  /// Takes back [edit] of the chain at [address].
  Future<bool> _restore(FxAddress address, FxEditResult edit) async =>
      _say(await _fx.restoreChain(address, edit.before!, after: edit.after!));

  /// The chains of the single track [channel]: its inputs', then its own.
  List<FxDestination> _homesOf(int channel) => [
    for (final each in boardInputs(
      _looper.state.tracks
          .where((track) => track.channel == channel)
          .firstOrNull,
    ))
      each.destination,
    FxDestination.recordedTrack(channel),
  ];

  /// Where a pedal new to [home] goes when it is the first of its chain: with
  /// the others on its board, or null where they do not agree or it is not a
  /// track's.
  FxPlacement? _placementOn(FxDestination home) {
    if (home.kind != FxDestinationKind.recordedTrack || home.isAllTracks) {
      return null;
    }
    return switch (BoardTrails.of([
      for (final each in _homesOf(home.index)) ..._entriesAt(each.address!),
    ])) {
      BoardTrails.on => FxPlacement.post,
      BoardTrails.off => FxPlacement.pre,
      BoardTrails.mixed || null => null,
    };
  }

  /// Lets the echoes of every pedal of track [channel] ring out after Stop, or
  /// ends them there, as one step.
  Future<void> setTrails(int channel, {required bool on}) async {
    final at = here;
    final done = <(FxAddress, FxEditResult)>[];
    Future<bool> back() async {
      var all = true;
      for (final (address, edit) in done.reversed) {
        all = await _restore(address, edit) && all;
      }
      return all;
    }

    for (final home in _homesOf(channel)) {
      final address = home.address!;
      if (_entriesAt(address).isEmpty) continue;
      final result = await _fx.setPlacement(
        address,
        on ? FxPlacement.post : FxPlacement.pre,
      );
      _say(result, FxEditAction.setting);
      if (result.committed && result.before != null) {
        done.add((address, result));
      } else if (result.status != FxEditStatus.unchanged) {
        // One setting for the whole board: what did change goes back.
        await back();
        return;
      }
    }
    if (done.isNotEmpty) _push(back, at: at);
  }

  /// Puts [choice] into [slot].
  Future<FxEditResult> insert(BoardSlot slot, FxLibraryChoice choice) => _chain(
    slot.destination.address!,
    _fx.insertChoice(
      slot.destination,
      choice,
      at: slot.at,
      placement: _placementOn(slot.destination),
    ),
  );

  /// Puts [choice] where [slotId] is.
  Future<FxEditResult> swap(
    FxDestination home,
    String slotId,
    FxLibraryChoice choice,
  ) => _chain(home.address!, _fx.swapEntry(home.address!, slotId, choice));

  /// Takes [slotId] off the board.
  Future<FxEditResult> remove(FxDestination home, String slotId) =>
      _chain(home.address!, _fx.removeEntry(home.address!, slotId));

  /// Puts a copy of [entry] at the end of [home].
  Future<FxEditResult> copy(FxDestination home, TrackEffect entry) => _chain(
    home.address!,
    _fx.copyEntry(home, entry, placement: _placementOn(home)),
  );

  /// Moves [slotId] from [home] to [slot], in the same chain or another, and
  /// answers its slot id there, or null when it did not move.
  Future<String?> move(
    FxDestination home,
    String slotId,
    BoardSlot slot,
  ) async {
    if (slot.destination == home) {
      final result = await _chain(
        home.address!,
        _fx.moveEntry(home.address!, slotId, slot.at),
      );
      return result.committed ? slotId : null;
    }
    final at = here;
    final (:into, :out) = await _fx.carryEntry(
      home,
      slotId,
      slot.destination,
      at: slot.at,
      placement: _placementOn(slot.destination),
    );
    _say(into);
    if (out != null && !out.committed) _say(out);
    if (!into.committed || into.before == null) return null;
    _push(() async {
      final back = out?.before == null || await _restore(home.address!, out!);
      return await _restore(slot.destination.address!, into) && back;
    }, at: at);
    return into.groupId;
  }

  /// Makes [choice] all of [home].
  Future<FxEditResult> load(FxDestination home, FxLibraryChoice choice) =>
      _chain(
        home.address!,
        _fx.replaceSound(home, choice, placement: _placementOn(home)),
      );

  /// Calls [home] what it was just saved as.
  Future<void> named(FxDestination home, String name, {String? art}) async =>
      _say(await _fx.nameSound(home.address!, name, art: art));

  /// Switches [entry] of [home] on or off. Switching one on also switches on
  /// what holds it off: its rack or the whole chain. The pedals that would come
  /// on with it are switched off by their own switches first, so a tap lights
  /// the pedal tapped and no other.
  void toggle(FxDestination home, TrackEffect entry, {required bool shownOn}) {
    final address = home.address!;
    final slotId = entry.slotId;
    if (slotId == null) return;
    if (shownOn) {
      final result = _fx.setEffectEnabled(address, slotId, enabled: false);
      _say(result);
      if (result.committed) {
        _push(
          () => _say(
            _fx.setEffectEnabled(address, slotId, enabled: true),
            FxEditAction.turnOn,
          ),
        );
      }
      return;
    }
    final back = <FxEditResult Function()>[];
    var refused = false;
    void step(FxEditResult result, FxEditResult Function() undo) {
      _say(result, FxEditAction.turnOn);
      if (result.committed) back.insert(0, undo);
      refused |= !result.committed && result.status != FxEditStatus.unchanged;
    }

    final chainOff = !_chainOn(address);
    if (chainOff && _chainSwitch(address)) {
      // Only held off for room. It has to fit with all its pedals, or an undo
      // could not switch them on again. Its own switch is on: undo leaves it.
      final result = _fx.setChainEnabled(address, enabled: true);
      _say(result, FxEditAction.turnOn);
      if (!result.committed) return;
    }
    final held = switch (entry.rack) {
      FxRack(:final id, bypassed: true) => id,
      _ => null,
    };
    for (final other in _entriesAt(address)) {
      final slot = other.slotId;
      if (!other.enabled || slot == null || slot == slotId) continue;
      final rack = other.rack;
      final wakes = rack != null && rack.bypassed ? rack.id == held : chainOff;
      if (!wakes) continue;
      step(
        _fx.setEffectEnabled(address, slot, enabled: false),
        () => _fx.setEffectEnabled(address, slot, enabled: true),
      );
    }
    if (!refused && chainOff && !_chainSwitch(address)) {
      step(
        _fx.setChainEnabled(address, enabled: true),
        () => _fx.setChainEnabled(address, enabled: false),
      );
    }
    if (!refused && held != null) {
      step(
        _fx.setGroupEnabled(address, held, enabled: true),
        () => _fx.setGroupEnabled(address, held, enabled: false),
      );
    }
    if (!refused && !entry.enabled) {
      step(
        _fx.setEffectEnabled(address, slotId, enabled: true),
        () => _fx.setEffectEnabled(address, slotId, enabled: false),
      );
    }
    if (refused) {
      // The pedal stays off, so everything else goes back as it was.
      for (final undo in back) {
        undo();
      }
      return;
    }
    if (back.isEmpty) return;
    _push(() => _all([for (final undo in back) () => _say(undo())]));
  }

  /// Does every one of [undos], and answers whether all were let through.
  static bool _all(List<bool Function()> undos) =>
      undos.fold(true, (all, undo) => undo() && all);

  List<TrackEffect> _entriesAt(FxAddress address) =>
      address.stage == FxStage.input
      ? _monitors.state.forInput(address.index).effects
      : fxChainAt(_looper.state, address);

  bool _chainOn(FxAddress address) =>
      !_looper.state.fxHeld.contains(address) && _chainSwitch(address);

  /// The chain's saved switch, whether or not it is held off for room.
  bool _chainSwitch(FxAddress address) =>
      fxChainSwitchAt(_looper.state, address) &&
      (address.stage != FxStage.input ||
          _monitors.state.forInput(address.index).chainEnabled);

  /// Switches every chain of [homes] on or off together. When it is their
  /// racks that keep every pedal dark, on switches those on too, so what was
  /// on comes back.
  void allEffects(Iterable<FxDestination> homes, {required bool on}) {
    final back = <FxEditResult Function()>[];
    // Whether a chain that is on has a pedal lit.
    var lit = false;
    for (final home in homes) {
      final address = home.address!;
      // Off is for good: a chain held off for room is switched off too, so
      // it does not come back when there is room.
      final saved = _chainSwitch(address);
      final sounds = _entriesAt(address).any((fx) => fx.effectiveEnabled);
      if ((on ? _chainOn(address) : saved) == on) {
        lit |= on && sounds;
        continue;
      }
      final result = _fx.setChainEnabled(address, enabled: on);
      _say(result, FxEditAction.turnOn);
      lit |= on && sounds && result.committed;
      // Undo leaves one that was only held off switched on, as it was.
      if (result.committed && saved != on) {
        back.add(() => _fx.setChainEnabled(address, enabled: !on));
      }
    }
    if (on && !lit) {
      for (final home in homes) {
        final address = home.address!;
        final racks = {
          for (final fx in _entriesAt(address))
            if (fx.enabled) ?fx.rack?.id,
        };
        for (final rack in racks) {
          final result = _fx.setGroupEnabled(address, rack, enabled: true);
          _say(result, FxEditAction.turnOn);
          if (!result.committed) continue;
          back.add(() => _fx.setGroupEnabled(address, rack, enabled: false));
        }
      }
    }
    if (back.isEmpty) return;
    _push(
      () => _all([
        for (final undo in back) () => _say(undo(), FxEditAction.turnOn),
      ]),
    );
  }

  /// Sets control [param] of [slotId]. [keepParams] makes it a step.
  void setParam(FxDestination home, String slotId, int param, double value) =>
      _say(
        _fx.setParameter(home.address!, slotId, param, value),
        FxEditAction.setting,
      );

  /// Puts pedal [slotId], now [pedal], back to how it comes, as one step.
  void reset(FxDestination home, String slotId, TrackEffect pedal) {
    if (pedal is! BuiltInEffect) return;
    final before = {
      for (final param in fxEntryResets(pedal).keys) param: pedal.params[param],
    };
    final result = _fx.resetEffect(home.address!, slotId);
    _say(result, FxEditAction.setting);
    if (result.committed) keepParams(home, slotId, before);
  }

  /// Keeps what the controls in [before] were as one step, of the board [at]
  /// when that is no longer the one on show.
  void keepParams(
    FxDestination home,
    String slotId,
    Map<int, double> before, {
    BoardPlaceShown? at,
  }) => _push(
    () => _all([
      for (final MapEntry(:key, :value) in before.entries)
        () => _say(
          _fx.setParameter(home.address!, slotId, key, value),
          FxEditAction.setting,
        ),
    ]),
    at: at,
  );

  /// Sets the level of [spot], as the setting's own number.
  void setLevel(SoundSpot spot, double value) {
    _turns[spot] = (to: value, live: _turns[spot]?.live ?? _liveLevels(spot));
    _writeLevel(spot, value);
  }

  void _writeLevel(SoundSpot spot, double value) {
    switch (spot) {
      case PlayerSpot(player: SoundPlayer.backing):
        _backing.setLevel(value);
      case PlayerSpot(player: SoundPlayer.click):
        unawaited(_tempo.setClickVolume(value));
      case ChainSpot(:final destination):
        final index = destination.index;
        switch (destination.kind) {
          case FxDestinationKind.liveInput:
            unawaited(
              _writeLive({
                for (final each in _membersOf(index)) each.input: value,
              }),
            );
          case FxDestinationKind.recordedTrack:
            if (!destination.isAllTracks) {
              _looper.add(LooperVolumeChanged(index, value));
            }
          case FxDestinationKind.output:
            _looper.add(LooperOutputLevelChanged(index, level: value));
        }
    }
  }

  /// How [input], or each input of the pair it is in, is heard.
  List<InputMonitor> _membersOf(int input) => [
    for (final member in _looper.state.inputSetup.membersOf(input))
      _monitors.state.forInput(member),
  ];

  /// What the live input [spot] is, or each of its pair, plays at. Empty for
  /// any other spot.
  Map<int, double> _liveLevels(SoundSpot spot) => switch (spot) {
    ChainSpot(:final destination)
        when destination.kind == FxDestinationKind.liveInput =>
      {
        for (final InputMonitor(:input, :volume) in _membersOf(
          destination.index,
        ))
          input: _writing[input] ?? volume,
      },
    _ => const {},
  };

  Future<void> _writeLive(Map<int, double> levels) async {
    _writing.addAll(levels);
    await _monitors.setVolumes(levels);
    _writing.removeWhere((input, level) => levels[input] == level);
  }

  /// Ends the turn of [spot]'s level, which was [before] when it began, and
  /// keeps it as one step, of the board [at] when that is no longer the one on
  /// show. A turn that moved nothing leaves none.
  void keepLevel(SoundSpot spot, double before, {BoardPlaceShown? at}) {
    final turn = _turns.remove(spot);
    if (turn == null) return;
    final (:to, :live) = turn;
    bool moved(double from) => (to - from).abs() > 0.004;
    if (!(live.isEmpty ? moved(before) : live.values.any(moved))) return;
    _push(() {
      if (live.isEmpty) {
        _writeLevel(spot, before);
      } else {
        unawaited(_writeLive(live));
      }
      return true;
    }, at: at);
  }

  /// Plays [spot] through the outputs of [mask], instead of through [before].
  /// An input that was never heard is heard from then on, once one is added.
  void setOutputs(ChainSpot spot, int mask, {required int before}) {
    final destination = spot.destination;
    if (destination.kind == FxDestinationKind.liveInput) {
      final input = destination.index;
      final shown = _membersOf(input).first;
      final heard = shown.mode == MonitorMode.off ? 0 : shown.outputMask;
      // One taken away makes nothing heard that was not.
      final hear = mask & ~heard != 0;
      _hear(input, () => _monitors.setOutputMask(input, mask, hear: hear));
      return;
    }
    _outputs(destination, mask);
    _push(() {
      _outputs(destination, before);
      return true;
    });
  }

  void _outputs(FxDestination home, int mask) {
    switch (home.kind) {
      case FxDestinationKind.recordedTrack:
        _looper.add(LooperTrackOutputChanged(home.index, mask));
      case FxDestinationKind.liveInput || FxDestinationKind.output:
        break;
    }
  }

  /// Hears [input] live as [mode] says.
  void setHeard(int input, MonitorMode mode) =>
      _hear(input, () => _monitors.setMode(input, mode));

  /// Does [edit] to how [input], or the pair it is in, is heard. Undo gives
  /// each input back what it had.
  void _hear(int input, Future<void> Function() edit) {
    final before = _membersOf(input);
    unawaited(edit());
    // Only what it changed goes back: nothing when it was not let through.
    final modes = <int, MonitorMode>{};
    final masks = <int, int>{};
    for (final InputMonitor(:input, :mode, :outputMask) in before) {
      final now = _monitors.state.forInput(input);
      if (now.mode != mode) modes[input] = mode;
      if (now.outputMask != outputMask) masks[input] = outputMask;
    }
    if (modes.isEmpty && masks.isEmpty) return;
    _push(() {
      unawaited(_monitors.setEach(modes: modes, masks: masks));
      return true;
    });
  }

  /// Hears the effects of track [channel] on the inputs it records when
  /// [mode] says. One refused for lack of room is told beside the setting
  /// ([throughRefused]).
  Future<void> setMonitorThrough(int channel, MonitorThrough mode) async {
    final at = here;
    final before = _looper.state.tracks
        .firstWhere((track) => track.channel == channel)
        .monitorThrough;
    if (!await _through(channel, mode) || before == mode) return;
    _push(() => _through(channel, before), at: at);
  }

  Future<bool> _through(int channel, MonitorThrough mode) async {
    final life = _life;
    final result = await _fx.setMonitorThrough(channel, mode);
    if (_gone || life != _life) return false;
    final refused = result.status == FxEditStatus.overBudget ? channel : null;
    if (_throughRefused != refused) {
      _throughRefused = refused;
      notifyListeners();
    }
    return refused == null && _say(result);
  }

  /// Records [input] into [channel], or no longer. One the rig does not have
  /// cannot be put back until it is there again, and the undo says so.
  void setRecords(int channel, int input, {required bool on}) {
    if (!TrackRoute.of(_looper.state, channel).canSwitch(input)) return;
    void set({required bool to}) =>
        _looper.add(LooperRecordingInputChanged(channel, input, selected: to));
    set(to: on);
    _push(() {
      if (!on && !SoundRig.of(_looper.state).has(input)) {
        return _say(const FxEditResult(FxEditStatus.refused));
      }
      set(to: !on);
      return true;
    });
  }

  /// Names [input] after what is plugged into it, one of the names on offer.
  Future<void> plugged(int input, String name) async {
    final lifetime = _inputs.state.lifetime;
    final result = await rename(input, name, lifetime: lifetime);
    if (result == AliasRenameResult.applied) return;
    _say(const FxEditResult(FxEditStatus.refused));
  }

  /// Calls [input] [name], on the device of [lifetime], and answers how that
  /// went. Only a name that was saved is a step.
  Future<AliasRenameResult> rename(
    int input,
    String name, {
    required int lifetime,
  }) async {
    final at = here;
    final before = _inputs.state.names[input] ?? '';
    if (before == name) return AliasRenameResult.applied;
    final result = await _rename(input, name, lifetime);
    if (result == AliasRenameResult.applied) {
      _push(() async {
        final back = await _rename(input, before, lifetime);
        return _say(
          FxEditResult(
            back == AliasRenameResult.applied
                ? FxEditStatus.applied
                : FxEditStatus.refused,
          ),
        );
      }, at: at);
    }
    return result;
  }

  Future<AliasRenameResult> _rename(
    int input,
    String name,
    int lifetime,
  ) async {
    var result = AliasRenameResult.storageFailed;
    await _inputs.rename(
      input,
      name,
      expectedLifetime: lifetime,
      onResult: (value) => result = value,
    );
    return result;
  }
}

/// One edit to take back: the board it was on, how, and whether it was
/// refused once already.
typedef _Step = ({
  BoardPlaceShown at,
  FutureOr<bool> Function() back,
  bool refused,
});
