import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/command_answers.dart';
import 'package:segno/companion/application/waiting_edits.dart';
import 'package:segno/looper/application/fx_edits.dart';

/// Which tracks play alone, and whose pedals the player hears live, for the
/// companion app.
class ListenArea extends BridgeArea {
  /// Creates a [ListenArea].
  new({
    required this._looper,
    required this._mix,
    required this._fxEdits,
    required FxChainPersistence fxPersistence,
    required bool Function() shutsDown,
  }) : _edits = WaitingEdits(
         mix: _mix,
         looper: _looper,
         fxPersistence: fxPersistence,
         shutsDown: shutsDown,
       );

  final LooperRepository _looper;
  final MixSettingsCoordinator _mix;
  final FxEdits _fxEdits;
  final WaitingEdits _edits;

  @override
  Iterable<Stream<Object?>> get wakes => [
    _looper.looperState,
    _looper.mixChanges,
    _looper.rigReplaced,
  ];

  @override
  void addTo(Map<String, StateValue> view, ViewAsk ask) {
    view[StateKeys.listen] = ListenInfo([
      for (final track in _looper.lastState.tracks)
        TrackListen(solo: track.solo, through: track.monitorThrough),
    ]);
  }

  /// Lets a track play alone, or with the others again.
  Future<CommandAnswer> setSolo(SetTrackSolo command) => _edits.run(
    command.control,
    refusal: () => _noTrack(command.channel),
    write: () async => answerOfMix(
      await _mix.setTrackSolo(channel: command.channel, solo: command.solo),
    ),
  );

  /// Sets when the pedals of a track are heard on the inputs it records.
  Future<CommandAnswer> setMonitorThrough(SetMonitorThrough command) =>
      _edits.run(
        command.control,
        refusal: () => _noTrack(command.channel),
        write: () async => answerOfFx(
          (await _fxEdits.setMonitorThrough(
            command.channel,
            command.mode,
          )).status,
        ),
      );

  CommandReason? _noTrack(int channel) =>
      _looper.lastState.tracks.any((track) => track.channel == channel)
      ? null
      : CommandReason.notFound;

  @override
  Future<void> close() => _edits.close();
}
