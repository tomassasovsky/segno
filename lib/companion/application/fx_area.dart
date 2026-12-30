import 'package:companion_protocol/companion_protocol.dart'
    hide BoardRun, BoardSound;
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/edit_undo.dart';
import 'package:segno/companion/application/effect_boards.dart';
import 'package:segno/companion/application/effect_sounds.dart';
import 'package:segno/l10n/gen/app_localizations_en.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/model/board_control.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/shelf_pedal.dart';
import 'package:segno/looper/model/sound_board.dart' show BoardTrails;
import 'package:settings_repository/settings_repository.dart';

/// The effect pedals, for the companion app: boards, knobs, the shelf and the
/// commands on them.
class FxArea extends BridgeArea {
  /// Creates a [FxArea].
  new({
    required this._looper,
    required SettingsRepository settings,
    required this._fxPersistence,
    required this._fxEdits,
    required FxCatalogueRepository fxCatalogue,
    required this._undo,
    required this._shutsDown,
    required LogSink log,
  }) : _sounds = EffectSounds(
         settings: settings,
         catalogue: fxCatalogue,
         log: log,
       );

  final LooperRepository _looper;
  final FxChainPersistence _fxPersistence;
  final FxEdits _fxEdits;
  final EffectSounds _sounds;
  final EditUndo _undo;
  final bool Function() _shutsDown;
  late final _boards = EffectBoards(
    looper: _looper,
    fxPersistence: _fxPersistence,
    sounds: _sounds,
  );

  @override
  Iterable<Stream<Object?>> get wakes => [
    _sounds.changes,
    // The console keeps a pedal it tried out: nothing changes on the rig.
    _fxEdits.trialsEnded,
  ];

  @override
  void addTo(Map<String, StateValue> view, ViewAsk ask) {
    final (:boards, :l10n, :shelf) = ask;
    if (shelf || boards.isNotEmpty) _sounds.follow();
    for (final text in boards) {
      final spot = BoardPlace.tryParse(text);
      final shown = spot == null ? null : _boards.boardOf(spot, l10n);
      if (shown == null) continue;
      view[StateKeys.board(text)] = shown.board;
      view[StateKeys.knobs(text)] = shown.knobs;
    }
    if (shelf) {
      if (_sounds.info(l10n) case final info?) view[StateKeys.shelf] = info;
    }
  }

  /// The small pictures of the pedals of [place].
  List<LookInfo> looksOf(BoardPlace place) => _boards.looksOf(place);

  /// Switches a pedal, and no other.
  Future<CommandAnswer> setPedalOn(
    SetPedalOn command, {
    required String deviceId,
  }) => _onSettledChain(
    command.chain,
    slot: command.slot,
    (chain, _) async => _switched(
      _fxEdits.setPedalOn(chain.address, command.slot, on: command.on),
      [chain.address],
      deviceId: deviceId,
    ),
  );

  /// Turns a control of a pedal.
  Future<CommandAnswer> setKnob(SetKnob command) =>
      _onSettledChain(command.chain, slot: command.slot, (chain, _) async {
        final SetKnob(:slot, :index, :setting) = command;
        final entry = chain.entries.firstWhere((each) => each.slotId == slot);
        // Only the names of the controls are in a language.
        final control = boardControls(
          AppLocalizationsEn(),
          entry,
        ).where((control) => control.index == index).firstOrNull;
        if (control == null) {
          return const CommandAnswer.refused(CommandReason.notFound);
        }
        // Also refuses what is no number.
        if (!(setting >= 0 && setting <= 1)) {
          return const CommandAnswer.refused(CommandReason.invalid);
        }
        final param = control.param;
        final to = param.isStepped
            ? param.positionOf(setting) / (param.steps - 1)
            : setting;
        final result = _fxEdits.setParameter(
          chain.address,
          slot,
          index,
          control.written(to),
        );
        return _answerOf(result.status);
      });

  /// Puts a pedal on a board.
  Future<CommandAnswer> addPedal(
    AddPedal command, {
    required String deviceId,
  }) => _onChain(command.chain, (chain, cables) async {
    final AddPedal(:index, :look) = command;
    final pedal = shelfPedal(look);
    final refused = pedal == null
        ? CommandReason.notFound
        : index < 0 || index > chain.entries.length
        ? CommandReason.invalid
        : chain.entries.length == kTrackEffectMax
        ? CommandReason.noRoom
        : null;
    if (refused != null) return CommandAnswer.refused(refused);
    return await _edited(
      () async => _ofOne(
        chain.address,
        await _fxEdits.insertChoice(
          chain.destination,
          pedal!.choice,
          at: index,
          placement: _placementOn(cables),
        ),
      ),
      deviceId: deviceId,
    );
  });

  /// Takes a pedal off a board.
  Future<CommandAnswer> removePedal(
    RemovePedal command, {
    required String deviceId,
  }) => _onChain(
    command.chain,
    slot: command.slot,
    (chain, _) => _edited(
      () async => _ofOne(
        chain.address,
        await _fxEdits.removeEntry(chain.address, command.slot),
      ),
      deviceId: deviceId,
    ),
  );

  /// Moves a pedal along a board, as a drag on the Sound page does: alone, in
  /// or out of a rack, and into another chain of the same board.
  Future<CommandAnswer> movePedal(
    MovePedal command, {
    required String deviceId,
  }) => _onChain(command.chain, slot: command.slot, (chain, cables) async {
    final MovePedal(:slot, :to, :index) = command;
    final target = _chainsOf(cables)
        .where((chain) => chain.text == to)
        .firstOrNull;
    final isStaying = target?.address == chain.address;
    final others = (target?.entries.length ?? 0) - (isStaying ? 1 : 0);
    final refused = target == null
        ? CommandReason.notFound
        : index < 0 || index > others
        ? CommandReason.invalid
        : others == kTrackEffectMax
        ? CommandReason.noRoom
        : null;
    if (refused != null) return CommandAnswer.refused(refused);
    return await _edited(() async {
      if (isStaying) {
        return _ofOne(
          chain.address,
          await _fxEdits.moveEntry(chain.address, slot, index),
        );
      }
      return await _fxEdits.carryEntry(
        chain.destination,
        slot,
        target!.destination,
        at: index,
        placement: _placementOn(cables),
      );
    }, deviceId: deviceId);
  });

  /// Replaces what a board has with a sound, or takes every pedal off it.
  Future<CommandAnswer> loadSound(
    LoadSound command, {
    required String deviceId,
  }) async {
    FxLibraryChoice? choice;
    if (command.sound case final id?) {
      final revision = _looper.sessionRevision;
      // One that is known loads at once, before a command that comes after.
      choice = _sounds.readyMade(id) ?? await _sounds.find(id);
      if (choice == null) {
        return const CommandAnswer.refused(CommandReason.notFound);
      }
      if (revision != _looper.sessionRevision) {
        return const CommandAnswer.refused(CommandReason.sessionBusy);
      }
    }
    return await _onSpot(
      BoardPlace.tryParse(command.spot),
      (cables) => _edited(
        () => _fxEdits.replaceBoard(
          [for (final chain in _chainsOf(cables)) chain.address],
          sound: choice == null
              ? null
              : (
                  choice: choice,
                  placement:
                      _placementOn(cables) ??
                      cables.last.chains.last.destination.defaultPlacement,
                ),
        ),
        deviceId: deviceId,
      ),
    );
  }

  /// Switches every pedal of a board.
  Future<CommandAnswer> setEffectsOn(
    SetEffectsOn command, {
    required String deviceId,
  }) => _onSpot(BoardPlace.tryParse(command.spot), (cables) async {
    final chains = _chainsOf(cables);
    final addresses = [for (final chain in chains) chain.address];
    final dark = chains.every(
      (chain) => chain.entries.every((entry) => !entry.enabled),
    );
    return _switched(
      command.on && dark
          ? _eachOn(chains)
          : _fxEdits.setAllOn(addresses, on: command.on),
      addresses,
      deviceId: deviceId,
    );
  });

  /// Switches on each pedal of [chains]: when all are off by their own
  /// switches, there is none that the chains' switches would bring back.
  FxSwitchResult _eachOn(Iterable<BoardChain> chains) {
    final results = [
      for (final chain in chains)
        for (final entry in chain.entries)
          if (entry.slotId case final slot?)
            _fxEdits.setPedalOn(chain.address, slot, on: true),
    ];
    return FxSwitchResult(
      outcomes: [for (final result in results) ...result.outcomes],
      back: [for (final result in results.reversed) ...result.back],
    );
  }

  /// Runs [run] on the chain that a message calls [text] and the cables of its
  /// board, or says why not: the chain has to be on a board, and to have
  /// [slot] when that is given.
  Future<CommandAnswer> _onChain(
    String text,
    Future<CommandAnswer> Function(BoardChain chain, List<BoardCable> cables)
    run, {
    String? slot,
  }) {
    final place = BoardPlace.tryParse(text);
    final spot = place?.stage == BoardStage.loop
        ? BoardPlace.track(place!.index)
        : place;
    return _onSpot(spot, (cables) async {
      final chain = _chainsOf(cables)
          .where((chain) => chain.text == text)
          .firstOrNull;
      if (chain == null ||
          (slot != null && !chain.entries.any((each) => each.slotId == slot))) {
        return const CommandAnswer.refused(CommandReason.notFound);
      }
      return await run(chain, cables);
    });
  }

  /// [_onChain], once the audio plays the chains as they were edited last.
  /// Until then it takes no change to one pedal, such as a tap on one that was
  /// just moved.
  Future<CommandAnswer> _onSettledChain(
    String text,
    Future<CommandAnswer> Function(BoardChain chain, List<BoardCable> cables)
    run, {
    required String slot,
  }) async {
    if (!_looper.fxRecipesSettled) await _looper.settleFxRecipes();
    return await _onChain(text, run, slot: slot);
  }

  /// Runs [run] on the cables of the board of [spot], or says why not.
  Future<CommandAnswer> _onSpot(
    BoardPlace? spot,
    Future<CommandAnswer> Function(List<BoardCable> cables) run,
  ) async {
    // Asked here again: a sound may have been looked for since the bridge
    // did.
    if (_shutsDown()) {
      return const CommandAnswer.refused(CommandReason.notReady);
    }
    if (_fxPersistence.sessionTransitionActive) {
      return const CommandAnswer.refused(CommandReason.sessionBusy);
    }
    final cables = spot == null ? null : _boards.cablesOf(spot);
    if (cables == null) {
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    // Its saved pedals are not on the rig, so nothing may be saved over them.
    if (spot!.stage == BoardStage.input && _fxPersistence.inputRestoreFailed) {
      return const CommandAnswer.refused(CommandReason.sessionBusy);
    }
    return await run(cables);
  }

  static Iterable<BoardChain> _chainsOf(List<BoardCable> cables) =>
      cables.expand((cable) => cable.chains);

  /// Where the first pedal of a chain goes: with the others on its board, or
  /// null for an input and where they do not agree. The Sound page has the
  /// same rule.
  static FxPlacement? _placementOn(List<BoardCable> cables) {
    final chains = _chainsOf(cables);
    if (chains.last.destination.kind == FxDestinationKind.liveInput) {
      return null;
    }
    return switch (BoardTrails.of(chains.expand((chain) => chain.entries))) {
      BoardTrails.on => FxPlacement.post,
      BoardTrails.off => FxPlacement.pre,
      BoardTrails.mixed || null => null,
    };
  }

  static FxBoardResult _ofOne(FxAddress address, FxEditResult result) => (
    status: result.status,
    changes: [
      if ((result.before, result.after) case (final before?, final after?))
        (address: address, before: before, after: after),
    ],
  );

  /// Makes [edit] of whole chains and answers it. When the audio opened again
  /// while it was saved, it goes back, but not into another session.
  Future<CommandAnswer> _edited(
    Future<FxBoardResult> Function() edit, {
    required String deviceId,
  }) async {
    final session = _looper.sessionRevision;
    final (:status, :changes) = await edit();
    Future<FxEditStatus> back() async =>
        (await _fxEdits.restoreChains(changes)).status;

    if (!_isDone(status)) {
      if (changes.isNotEmpty && session == _looper.sessionRevision) {
        await back();
      }
      return _answerOf(status);
    }
    if (changes.isEmpty) return const CommandAnswer.ok();
    return _answerOf(
      status,
      undo: _keep(deviceId, {
        for (final (:address, before: _, :after) in changes)
          address: (
            // The rig keeps a chain in this order.
            entries: partitionByPlacement(after),
            on: _boards.chainAt(address).on,
          ),
      }, back),
    );
  }

  /// The answer to a [result] that switched pedals of the chains [addresses].
  /// When one was not let through, the others go back, as the app's switch
  /// does.
  CommandAnswer _switched(
    FxSwitchResult result,
    List<FxAddress> addresses, {
    required String deviceId,
  }) {
    FxEditStatus back() {
      var status = FxEditStatus.unchanged;
      for (final step in result.back) {
        final done = step().status;
        if (_isDone(status)) status = done;
      }
      return status;
    }

    if (!_isDone(result.status)) {
      back();
      return _answerOf(result.status);
    }
    if (result.back.isEmpty) return const CommandAnswer.ok();
    return _answerOf(
      result.status,
      undo: _keep(deviceId, {
        for (final address in addresses) address: _boards.chainAt(address),
      }, () async => back()),
    );
  }

  String _keep(
    String deviceId,
    Map<FxAddress, ChainState> left,
    Future<FxEditStatus> Function() back,
  ) => _undo.keep(
    deviceId,
    EditStep(
      revision: _looper.sessionRevision,
      stands: () => chainsStand(left, _boards.chainAt),
      back: () async => _answerOf(await back()),
    ),
  );

  static bool _isDone(FxEditStatus status) => switch (status) {
    FxEditStatus.applied ||
    FxEditStatus.unchanged ||
    FxEditStatus.unsaved => true,
    FxEditStatus.refused ||
    FxEditStatus.overBudget ||
    FxEditStatus.stale => false,
  };

  static CommandAnswer _answerOf(
    FxEditStatus status, {
    String? undo,
  }) => switch (status) {
    FxEditStatus.applied ||
    FxEditStatus.unchanged => CommandAnswer.ok(undo: undo),
    FxEditStatus.unsaved => CommandAnswer.ok(
      reason: CommandReason.notSaved,
      undo: undo,
    ),
    FxEditStatus.overBudget => const CommandAnswer.refused(
      CommandReason.noRoom,
    ),
    FxEditStatus.stale => const CommandAnswer.refused(CommandReason.notFound),
    FxEditStatus.refused => const CommandAnswer.refused(CommandReason.notReady),
  };

  @override
  Future<void> close() => _sounds.close();
}
