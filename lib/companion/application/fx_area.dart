import 'package:companion_protocol/companion_protocol.dart'
    hide BoardRun, BoardSound;
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/board_infos.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/command_answers.dart';
import 'package:segno/companion/application/edit_undo.dart';
import 'package:segno/companion/application/effect_boards.dart';
import 'package:segno/companion/application/effect_sounds.dart';
import 'package:segno/companion/application/session_turns.dart';
import 'package:segno/control/application/footswitch_edits.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/l10n/gen/app_localizations_en.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/model/board_control.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/shelf_pedal.dart';
import 'package:segno/looper/model/sound_board.dart' show BoardTrails;
import 'package:segno/looper/model/tempo_step.dart';

/// The effect pedals, for the companion app: boards, knobs, the shelf and the
/// commands on them.
class FxArea extends BridgeArea {
  /// Creates a [FxArea].
  new({
    required this._looper,
    required this._fxPersistence,
    required this._fxEdits,
    required this._presets,
    required this._footswitches,
    required this._footswitchTurns,
    required FxCatalogueRepository fxCatalogue,
    required this._undo,
    required this._shutsDown,
    required LogSink log,
  }) : _sounds = EffectSounds(
         presets: _presets,
         catalogue: fxCatalogue,
         log: log,
       );

  final LooperRepository _looper;
  final FxChainPersistence _fxPersistence;
  final FxEdits _fxEdits;
  final FxPresetsCubit _presets;
  final FootswitchEdits _footswitches;

  /// Those of every change to [_footswitches] that an app asks for.
  final SessionTurns _footswitchTurns;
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
    view[StateKeys.sharedBoards] = _boards.sharedBoards();
    view[StateKeys.trails] = _boards.trails();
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

  /// Whether the rig has the [chain], and a pedal at [slot] in it when that is
  /// given.
  bool has(BoardPlace chain, {String? slot}) {
    final found = _chainsOf(_boards.cablesOf(_spotOf(chain)) ?? const [])
        .where((each) => each.text == chain.text)
        .firstOrNull;
    return found != null &&
        (slot == null || found.entries.any((each) => each.slotId == slot));
  }

  /// The board that [chain] is on.
  static BoardPlace _spotOf(BoardPlace chain) =>
      chain.stage == BoardStage.loop ? BoardPlace.track(chain.index) : chain;

  /// Switches a pedal, and no other.
  Future<CommandAnswer> setPedalOn(
    SetPedalOn command, {
    required String deviceId,
  }) => _onChain(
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
      _onChain(command.chain, slot: command.slot, (chain, _) async {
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
        return answerOfFx(result.status);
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

  /// Puts another pedal in the place of one, on the same footswitches.
  Future<CommandAnswer> swapPedal(
    SwapPedal command, {
    required String deviceId,
  }) => _onChain(command.chain, slot: command.slot, (chain, _) async {
    final pedal = shelfPedal(command.look);
    if (pedal == null) {
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    final address = chain.address;
    final old = FxSlotTarget(address: address, slotId: command.slot);
    FxSlotTarget? swapped;
    final answer = await _edited(
      () async {
        final result = await _fxEdits.swapEntry(
          address,
          command.slot,
          pedal.choice,
        );
        if (result.groupId case final slot? when result.committed) {
          swapped = FxSlotTarget(address: address, slotId: slot);
        }
        return _ofOne(address, result);
      },
      afterBack: () => _repoint(swapped!, old),
      deviceId: deviceId,
    );
    final undo = answer.undo;
    if (undo == null) return answer;
    final followed = await _repoint(old, swapped!);
    if (followed.status == ResultStatus.ok) return answer;
    // Nobody was told of the swap yet.
    final step = _undo.find(deviceId, undo);
    _undo.drop(deviceId, undo);
    if (step != null && step.revision == _looper.sessionRevision) {
      await step.back();
    }
    return followed;
  });

  /// Has the footswitches of [from] turn [to], after the changes to them that
  /// came before.
  Future<CommandAnswer> _repoint(FxSlotTarget from, FxSlotTarget to) =>
      _footswitchTurns.run(
        _footswitches,
        () async => answerOfFootswitch(await _footswitches.repoint(from, to)),
      );

  /// Puts a copy of a pedal at the end of a chain, of any board.
  Future<CommandAnswer> copyPedal(
    CopyPedal command, {
    required String deviceId,
  }) => _onChain(command.chain, slot: command.slot, (chain, _) {
    final entry = chain.entries.firstWhere(
      (each) => each.slotId == command.slot,
    );
    return _onChain(command.to, (target, cables) async {
      if (target.entries.length == kTrackEffectMax) {
        return const CommandAnswer.refused(CommandReason.noRoom);
      }
      return await _edited(
        () async => _ofOne(
          target.address,
          await _fxEdits.copyEntry(
            target.destination,
            entry,
            placement: _placementOn(cables),
          ),
        ),
        deviceId: deviceId,
      );
    });
  });

  /// Puts every control of a pedal back to how it comes.
  Future<CommandAnswer> resetPedal(
    ResetPedal command, {
    required String deviceId,
  }) => _onSettings(
    command.chain,
    command.slot,
    fxEntryResets,
    deviceId: deviceId,
  );

  /// Has the times of a pedal follow the beat, or run free and as long as
  /// they are now.
  Future<CommandAnswer> setPedalOnBeat(
    SetPedalOnBeat command, {
    required String deviceId,
  }) => _onSettings(command.chain, command.slot, (entry) {
    final times = fxNoteTimes(entry.type);
    if (times.isEmpty) return null;
    final state = _looper.lastState;
    return {
      for (final time in times)
        if (time.onTime(entry) == command.onBeat)
          ...time.settingsFor(
            entry,
            onTime: !command.onBeat,
            bpm: state.loopBpm ?? liveTempoOf(state),
            tsNum: state.transport.tsNum,
            tsDen: state.transport.tsDen,
          ),
    };
  }, deviceId: deviceId);

  /// Writes what [settings] gives for the pedal at [slot] of [chain], or says
  /// that it has no such setting when that is null.
  Future<CommandAnswer> _onSettings(
    String chain,
    String slot,
    Map<int, double>? Function(BuiltInEffect entry) settings, {
    required String deviceId,
  }) => _onChain(chain, slot: slot, (chain, _) async {
    final entry = chain.entries.firstWhere((each) => each.slotId == slot);
    final to = entry is BuiltInEffect ? settings(entry) : null;
    if (entry is! BuiltInEffect || to == null) {
      return const CommandAnswer.refused(CommandReason.invalid);
    }
    FxEditStatus write(Map<int, double> settings) =>
        _fxEdits.setParameters(chain.address, slot, (_) => settings).status;
    final status = write(to);
    return status == FxEditStatus.applied
        ? answerOfFx(
            status,
            undo: _keep(
              deviceId,
              {chain.address: _boards.chainAt(chain.address)},
              () async => answerOfFx(
                write({
                  for (final MapEntry(key: param, :value) in to.entries)
                    for (final index in fxEntryWrites(entry, param, value).keys)
                      index: entry.params[index],
                }),
              ),
            ),
          )
        : answerOfFx(status);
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

  /// Saves what a board plays as the player's own sound, and calls the board
  /// so.
  Future<CommandAnswer> saveSound(SaveSound command) =>
      _onSpot(BoardPlace.tryParse(command.spot), (cables) async {
        final home = EffectBoards.soundHomeOf(cables);
        if (home.entries.isEmpty || command.name.trim().isEmpty) {
          return const CommandAnswer.refused(CommandReason.invalid);
        }
        return await _saved(
          () => _presets.save(
            name: command.name,
            entries: home.entries,
            art: fxSoleRack(home.entries)?.art,
            replacing: command.replacing,
          ),
          // Under the name as it is written there.
          then: _naming(
            home,
            () => fxPresetNamed(_presets.state, command.name)?.name,
          ),
        );
      });

  /// Renames a sound that the player saved. The board it was renamed on still
  /// has it then.
  Future<CommandAnswer> renameSound(RenameSound command) =>
      _onSpot(BoardPlace.tryParse(command.spot), (cables) async {
        final RenameSound(sound: id, :name, :replacing) = command;
        final sound = await _sounds.saved(id);
        if (sound == null) {
          return const CommandAnswer.refused(CommandReason.notFound);
        }
        if (name.trim().isEmpty) {
          return const CommandAnswer.refused(CommandReason.invalid);
        }
        final home = EffectBoards.soundHomeOf(cables);
        final answer = await _saved(
          () => _presets.rename(id, name, replacing: replacing),
          then: _sounds.nameOf(home.entries).saved?.id == id
              // Not when it was deleted while the rename waited for its turn.
              ? _naming(
                  home,
                  () => _presets.state
                      .where((preset) => preset.id == id)
                      .firstOrNull
                      ?.name,
                )
              : null,
        );
        return answer.status == ResultStatus.ok &&
                !_presets.state.any((preset) => preset.id == id)
            ? const CommandAnswer.refused(CommandReason.notFound)
            : answer;
      });

  /// Deletes a sound that the player saved.
  Future<CommandAnswer> deleteSound(
    DeleteSound command, {
    required String deviceId,
  }) async {
    final sound = await _sounds.saved(command.sound);
    if (sound == null) {
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    final at = _presets.state.indexOf(sound);
    final answer = await _saved(() => _presets.remove(sound.id));
    if (answer.status != ResultStatus.ok) return answer;
    return CommandAnswer.ok(
      undo: _undo.keep(
        deviceId,
        EditStep(
          revision: _looper.sessionRevision,
          stands: () => fxPresetNamed(_presets.state, sound.name) == null,
          back: () => _saved(() => _presets.restore(sound, at: at)),
        ),
      ),
    );
  }

  /// Runs [change] on the saved sounds, and [then] once it is saved.
  static Future<CommandAnswer> _saved(
    Future<void> Function() change, {
    Future<void> Function()? then,
  }) async {
    try {
      await change();
    } on FxPresetNameTaken {
      return const CommandAnswer.refused(CommandReason.invalid);
    } on Object {
      return const CommandAnswer.failed(CommandReason.notSaved);
    }
    await then?.call();
    return const CommandAnswer.ok();
  }

  /// What calls [home] by [name] once that is saved, unless another session
  /// or another sound took the place of its pedals since.
  Future<void> Function() _naming(BoardChain home, String? Function() name) {
    final revision = _looper.sessionRevision;
    return () async {
      final sound = name();
      if (sound == null ||
          revision != _looper.sessionRevision ||
          _fxPersistence.sessionTransitionActive) {
        return;
      }
      final now = _boards.chainAt(home.address).entries;
      final slots = {for (final entry in now) entry.slotId};
      if (!home.entries.every((entry) => slots.contains(entry.slotId))) return;
      await _fxEdits.nameSound(
        home.address,
        sound,
        art: fxSoleRack(home.entries)?.art,
      );
    };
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

  /// Lets the echoes of every pedal on a board ring out after Stop, or ends
  /// them there.
  Future<CommandAnswer> setTrails(
    SetTrails command, {
    required String deviceId,
  }) async {
    final spot = BoardPlace.tryParse(command.spot);
    // The others are after the mix, where a Stop cuts nothing.
    final canBeSet = switch (spot?.stage) {
      BoardStage.input || BoardStage.track => true,
      BoardStage.loop ||
      BoardStage.allTracks ||
      BoardStage.output ||
      null => false,
    };
    if (!canBeSet) return const CommandAnswer.refused(CommandReason.notFound);
    return await _onSpot(
      spot,
      (cables) => _edited(
        () => _fxEdits.setPlacements([
          for (final chain in _chainsOf(cables))
            if (chain.entries.isNotEmpty) chain.address,
        ], command.on ? FxPlacement.post : FxPlacement.pre),
        deviceId: deviceId,
      ),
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
    return _onSpot(place == null ? null : _spotOf(place), (cables) async {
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

  /// Runs [run] on the cables of the board of [spot], or says why not.
  ///
  /// The audio takes no other change to a chain before it plays the last one,
  /// so a command that comes right after another waits its turn.
  Future<CommandAnswer> _onSpot(
    BoardPlace? spot,
    Future<CommandAnswer> Function(List<BoardCable> cables) run,
  ) async {
    final session = _looper.sessionRevision;
    while (!_looper.fxRecipesSettled) {
      if (!(await _looper.settleFxRecipes()).isOk) break;
    }
    if (session != _looper.sessionRevision) {
      return const CommandAnswer.refused(CommandReason.sessionBusy);
    }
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
  /// null where they do not agree or it is not a track's. The Sound page has
  /// the same rule.
  static FxPlacement? _placementOn(List<BoardCable> cables) {
    final chains = _chainsOf(cables);
    final FxDestination(:kind, :isAllTracks) = chains.last.destination;
    if (kind != FxDestinationKind.recordedTrack || isAllTracks) return null;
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
  ///
  /// [afterBack] is what the footswitches do once it is taken back. When they
  /// cannot, it is not taken back.
  Future<CommandAnswer> _edited(
    Future<FxBoardResult> Function() edit, {
    required String deviceId,
    Future<CommandAnswer> Function()? afterBack,
  }) async {
    final session = _looper.sessionRevision;
    final (:status, :changes) = await edit();
    Future<CommandAnswer> back() async {
      final status = (await _fxEdits.restoreChains(changes)).status;
      if (!_isDone(status) || afterBack == null) return answerOfFx(status);
      final followed = await afterBack();
      if (followed.status == ResultStatus.ok) return answerOfFx(status);
      // Not without its footswitch: the edit stands, and can be taken back
      // once more.
      if (session == _looper.sessionRevision) {
        await _fxEdits.restoreChains([
          for (final (:address, :before, :after) in changes)
            (address: address, before: after, after: before),
        ]);
      }
      return followed;
    }

    if (!_isDone(status)) {
      if (changes.isNotEmpty && session == _looper.sessionRevision) {
        await back();
      }
      return answerOfFx(status);
    }
    if (changes.isEmpty) return const CommandAnswer.ok();
    return answerOfFx(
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
      return answerOfFx(result.status);
    }
    if (result.back.isEmpty) return const CommandAnswer.ok();
    return answerOfFx(
      result.status,
      undo: _keep(deviceId, {
        for (final address in addresses) address: _boards.chainAt(address),
      }, () async => answerOfFx(back())),
    );
  }

  String _keep(
    String deviceId,
    Map<FxAddress, ChainState> left,
    Future<CommandAnswer> Function() back,
  ) => _undo.keep(
    deviceId,
    EditStep(
      revision: _looper.sessionRevision,
      stands: () => chainsStand(left, _boards.chainAt),
      back: back,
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

  @override
  Future<void> close() => _sounds.close();
}
