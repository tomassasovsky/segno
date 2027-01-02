import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/audio_setup/cubit/alias_rename_result.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/command_answers.dart';
import 'package:segno/companion/application/edit_undo.dart';
import 'package:segno/companion/application/session_turns.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/model/track_rename_result.dart';

/// What one input, track or output is called: how to read it, or null once it
/// is gone, and how to change it.
typedef _Name = ({
  String? Function() read,
  Future<CommandAnswer> Function(String name) write,
  bool canBeEmpty,
});

/// Names the inputs, the tracks and the outputs for the companion app. The
/// mix and the routing show what they are called.
class NamesArea extends BridgeArea {
  /// Creates a [NamesArea].
  new({
    required this._looper,
    required this._fxPersistence,
    required this._tracks,
    required this._inputs,
    required this._outputs,
    required this._instruments,
    required this._undo,
  }) : _turns = SessionTurns(_looper);

  final LooperRepository _looper;
  final FxChainPersistence _fxPersistence;
  final TracksCubit _tracks;
  final InputsCubit _inputs;
  final OutputsCubit _outputs;
  final InstrumentSettings? _instruments;
  final EditUndo _undo;
  final SessionTurns _turns;

  /// Sets what an input, a track or an output is called.
  Future<CommandAnswer> rename(RenameSpot command, {required String deviceId}) {
    final place = BoardPlace.tryParse(command.spot);
    // What is there now: another interface may be open once it has its turn.
    final name = place == null ? null : _nameOf(place);
    // The instruments are saved together, so their names share the turns.
    final thing = (place?.index ?? 0) >= kInstrumentSourceBase
        ? BoardStage.input
        : command.spot;
    return _turns.run(
      thing,
      () =>
          _rename(name, command.name.trim(), thing: thing, deviceId: deviceId),
    );
  }

  Future<CommandAnswer> _rename(
    _Name? name,
    String after, {
    required Object thing,
    required String deviceId,
  }) async {
    final before = name?.read();
    if (name == null || before == null) {
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    if (after.isEmpty && !name.canBeEmpty) {
      return const CommandAnswer.refused(CommandReason.invalid);
    }
    if (_fxPersistence.sessionTransitionActive) {
      return const CommandAnswer.refused(CommandReason.sessionBusy);
    }
    if (after == before) return const CommandAnswer.ok();
    final revision = _looper.sessionRevision;
    final answer = await name.write(after);
    if (answer.status != ResultStatus.ok) return answer;
    return CommandAnswer.ok(
      undo: _undo.keep(
        deviceId,
        EditStep(
          revision: revision,
          stands: () => name.read() == after,
          back: () => _turns.run(
            thing,
            () async => name.read() == after
                ? await name.write(before)
                : const CommandAnswer.refused(CommandReason.notFound),
          ),
        ),
      ),
    );
  }

  _Name? _nameOf(BoardPlace place) {
    final BoardPlace(:stage, :index) = place;
    final rig = SoundRig.of(_looper.lastState);
    return switch (stage) {
      BoardStage.input when rig.inputs.any((each) => each.input == index) =>
        _inputName(index),
      BoardStage.input
          when rig.instruments.any((each) => each.input == index) =>
        _instrumentName(index - kInstrumentSourceBase),
      BoardStage.track when rig.channels.contains(index) => (
        read: () => _tracks.state.names.elementAtOrNull(index),
        write: (name) => _renameTrack(index, name),
        canBeEmpty: false,
      ),
      BoardStage.output when index >= 0 && index < rig.buses => _outputName(
        index,
      ),
      BoardStage.input ||
      BoardStage.track ||
      BoardStage.output ||
      BoardStage.loop ||
      BoardStage.allTracks => null,
    };
  }

  /// The name that an input has on this interface, and only there.
  _Name _inputName(int input) {
    final lifetime = _inputs.state.lifetime;
    return (
      read: () => _inputs.state.lifetime == lifetime
          ? _inputs.state.names[input] ?? ''
          : null,
      write: (name) async {
        var result = AliasRenameResult.storageFailed;
        await _inputs.rename(
          input,
          name,
          expectedLifetime: lifetime,
          onResult: (value) => result = value,
        );
        return _answerOfAlias(result);
      },
      canBeEmpty: true,
    );
  }

  _Name _outputName(int bus) {
    final lifetime = _outputs.state.lifetime;
    return (
      read: () => _outputs.state.lifetime == lifetime
          ? _outputs.state.names[bus] ?? ''
          : null,
      write: (name) async {
        var result = AliasRenameResult.storageFailed;
        await _outputs.rename(
          bus,
          name,
          expectedLifetime: lifetime,
          onResult: (value) => result = value,
        );
        return _answerOfAlias(result);
      },
      canBeEmpty: true,
    );
  }

  _Name? _instrumentName(int slot) {
    final settings = _instruments;
    final id = settings?.owner.live.bySlot(slot)?.id;
    if (settings == null || id == null) return null;
    return (
      read: () => settings.owner.live.instruments
          .where((each) => each.id == id)
          .firstOrNull
          ?.name,
      write: (name) => editSetting(
        settings.owner,
        fxPersistence: _fxPersistence,
        write: () => settings.rename(id, name),
      ),
      canBeEmpty: false,
    );
  }

  Future<CommandAnswer> _renameTrack(int channel, String name) async {
    var result = TrackRenameResult.failed;
    await _tracks.rename(channel, name, onResult: (value) => result = value);
    return switch (result) {
      TrackRenameResult.saved => const CommandAnswer.ok(),
      TrackRenameResult.failed => const CommandAnswer.failed(
        CommandReason.notSaved,
      ),
      // Another session's names came in.
      TrackRenameResult.dropped => const CommandAnswer.refused(
        CommandReason.sessionBusy,
      ),
    };
  }

  static CommandAnswer _answerOfAlias(AliasRenameResult result) =>
      switch (result) {
        AliasRenameResult.applied => const CommandAnswer.ok(),
        // Another interface is open now.
        AliasRenameResult.refused => const CommandAnswer.refused(
          CommandReason.notReady,
        ),
        AliasRenameResult.storageFailed || AliasRenameResult.recoveryRequired =>
          const CommandAnswer.failed(CommandReason.notSaved),
      };
}
