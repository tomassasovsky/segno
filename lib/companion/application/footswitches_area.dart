import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/board_infos.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/edit_undo.dart';
import 'package:segno/companion/application/session_turns.dart';
import 'package:segno/control/application/footswitch_edits.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/fx_footswitches.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/l10n/gen/app_localizations.dart';

/// What the footswitches turn on and off in FX mode, for the companion app.
class FootswitchesArea extends BridgeArea {
  /// Creates a [FootswitchesArea].
  new({
    required this._looper,
    required this._fxPersistence,
    required this._control,
    required this._pedal,
    required this._undo,
    required this._has,
  }) : _edits = FootswitchEdits(_control),
       _turns = SessionTurns(_looper);

  final LooperRepository _looper;
  final FxChainPersistence _fxPersistence;
  final ControlCubit _control;
  final PedalRepository _pedal;
  final EditUndo _undo;

  /// Whether the rig has a chain, and a slot in it.
  final bool Function(BoardPlace chain, {String? slot}) _has;

  final FootswitchEdits _edits;
  final SessionTurns _turns;

  /// What was shown last in each language, and what it was made from.
  final _shown =
      <
        AppLocalizations,
        ({
          FxFootswitches among,
          List<PedalCtrlJack> plugged,
          FootswitchesInfo info,
        })
      >{};

  /// The [_plugged] that was shown last.
  List<PedalCtrlJack> _pluggedShown = const [];

  /// The jacks with a footswitch in them.
  List<PedalCtrlJack> get _plugged => [
    for (final jack in PedalCtrlJack.values)
      if (_pedal.ctrl.kindOn(jack) == PedalCtrlKind.switchPedal) jack,
  ];

  @override
  Iterable<Stream<Object?>> get wakes => [
    _control.stream.map((state) => state.footswitches).distinct(),
    _pedal.statusChanges,
    // A pedal that moves says so many times a second.
    _pedal.events.where(
      (event) => event is CtrlChanged && !listEquals(_plugged, _pluggedShown),
    ),
  ];

  @override
  void addTo(Map<String, StateValue> view, ViewAsk ask) {
    final l10n = ask.l10n;
    final among = _edits.now;
    final plugged = _pluggedShown = _plugged;
    final last = _shown[l10n];
    if (last != null &&
        identical(last.among.bindings, among.bindings) &&
        identical(last.among.external, among.external) &&
        listEquals(last.plugged, plugged)) {
      view[StateKeys.footswitches] = last.info;
      return;
    }
    final info = FootswitchesInfo([
      for (final on in among.all)
        FootswitchInfo(
          id: _idOf(on),
          name: footswitchName(l10n, on, among: among, short: true),
          plugged: switch (on) {
            ConsoleFootswitch() => true,
            JackFootswitch(:final jack) => plugged.contains(jack),
          },
          turns: [for (final target in among.reachedBy(on)) ?_turnOf(target)],
        ),
    ]);
    _shown[l10n] = (among: among, plugged: plugged, info: info);
    view[StateKeys.footswitches] = info;
  }

  static String _idOf(FxFootswitch on) => switch (on) {
    ConsoleFootswitch() => 'console:${ConsoleFootswitch.all.indexOf(on)}',
    JackFootswitch(:final jack, :final index) => '${jack.name}:$index',
  };

  /// How a message writes [target]. The app knows no racks.
  static FootswitchTurn? _turnOf(FxBindingTarget target) => switch (target) {
    FxChainTarget(:final address) => FootswitchTurn(
      chain: placeOfChain(address).text,
    ),
    FxSlotTarget(:final address, :final slotId) => FootswitchTurn(
      chain: placeOfChain(address).text,
      slot: slotId,
    ),
    FxRackTarget() => null,
  };

  /// Has one footswitch turn a pedal or a whole board, or none.
  Future<CommandAnswer> set(
    SetFootswitch command, {
    required String deviceId,
  }) =>
      // Each goes by what the one before it left.
      _turns.run(_edits, () => _set(command, deviceId: deviceId));

  Future<CommandAnswer> _set(
    SetFootswitch command, {
    required String deviceId,
  }) async {
    final SetFootswitch(:chain, :slot, to: id) = command;
    if (_fxPersistence.sessionTransitionActive) {
      return const CommandAnswer.refused(CommandReason.sessionBusy);
    }
    final target = _targetOf(chain, slot);
    final to = id == null
        ? null
        : _edits.now.all.where((on) => _idOf(on) == id).firstOrNull;
    if (target == null || (id != null && to == null)) {
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    // A track always has its own to go back to.
    if (to == null &&
        target is FxChainTarget &&
        target.address.stage == FxStage.track) {
      return const CommandAnswer.refused(CommandReason.invalid);
    }
    final revision = _looper.sessionRevision;
    final before = _edits.now;
    // What the step back writes again: those that turned it and the new one,
    // and what the new one turned until now gets it back.
    final switches = {...before.of(target), ?to}.whereType<ConsoleFootswitch>();
    final targets = {
      target,
      if (to is ConsoleFootswitch) ...before.reachedBy(to),
    };
    List<Object?> standing() => [
      for (final on in switches) _edits.now.putOn(on),
      for (final each in targets) ...[each, ..._edits.now.of(each)],
    ];
    final (:result, :back) = await _edits.move(target, to);
    final left = standing();
    bool stands() => listEquals(standing(), left);
    return switch (back) {
      null => _answerOf(result),
      final back => CommandAnswer.ok(
        undo: _undo.keep(
          deviceId,
          EditStep(
            revision: revision,
            stands: stands,
            // Another change may have had its turn first.
            back: () => _turns.run(
              _edits,
              () async => stands()
                  ? _answerOf(await back())
                  : const CommandAnswer.refused(CommandReason.notFound),
            ),
          ),
        ),
      ),
    };
  }

  static CommandAnswer _answerOf(FootswitchResult result) => switch (result) {
    FootswitchResult.done => const CommandAnswer.ok(),
    FootswitchResult.overBudget => const CommandAnswer.refused(
      CommandReason.noRoom,
    ),
    FootswitchResult.notSaved => const CommandAnswer.failed(
      CommandReason.notSaved,
    ),
  };

  /// What [chain], or the pedal at [slot] in it, is to a footswitch, or null
  /// when the rig lacks it. Only the board of one input, track or output is
  /// turned as a whole.
  FxBindingTarget? _targetOf(String chain, String? slot) {
    final place = BoardPlace.tryParse(chain);
    if (place == null || !_has(place, slot: slot)) return null;
    final address = chainAddressOf(place);
    if (slot != null) return FxSlotTarget(address: address, slotId: slot);
    return switch (place.stage) {
      BoardStage.input ||
      BoardStage.track ||
      BoardStage.output => FxChainTarget(address),
      BoardStage.loop || BoardStage.allTracks => null,
    };
  }
}
