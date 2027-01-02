import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/command_answers.dart';
import 'package:segno/companion/application/rig_shows.dart';
import 'package:segno/companion/application/session_turns.dart';
import 'package:segno/control/foot_reverse_actions.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/settings_families.dart';

/// How the tracks play, for the companion app: how long they fade, and which
/// way they run.
class PlayingArea extends BridgeArea {
  /// Creates a [PlayingArea].
  new({
    required this._looper,
    required this._fxPersistence,
    required this._fade,
    required this._takeLocked,
  }) : _reverse = FootReverseActions(repository: _looper),
       _turns = SessionTurns(_looper);

  final LooperRepository _looper;
  final FxChainPersistence _fxPersistence;
  final FadeSettings _fade;
  final bool Function() _takeLocked;
  final FootReverseActions _reverse;
  final SessionTurns _turns;

  @override
  Iterable<Stream<Object?>> get wakes => [_looper.looperState, _fade.changes];

  @override
  void addTo(Map<String, StateValue> view, ViewAsk ask) {
    final state = _looper.lastState;
    final channels = [for (final track in state.tracks) track.channel];
    if (!_fade.needsRecovery) {
      final durations = _fade.live;
      view[StateKeys.fade] = FadeInfo(
        unit: durations.unit,
        time: durations.valueOf(null).toDouble(),
        own: {
          for (final channel in channels)
            channel: ?durations.customOf(channel)?.toDouble(),
        },
      );
    }
    final directions = _reverse.project(bank: 0, looper: state).tracks;
    view[StateKeys.directions] = DirectionsInfo([
      for (final channel in channels)
        TrackDirection(
          reversed: directions[channel].reversed,
          canTurn: directions[channel].usable,
        ),
    ]);
  }

  /// Sets how long Fade takes, for one track or for those without a time of
  /// their own.
  Future<CommandAnswer> setFadeTime(SetFadeTime command) async {
    final SetFadeTime(:channel, :time) = command;
    var isTime = true;
    final answer = await editSetting(
      _fade.owner,
      fxPersistence: _fxPersistence,
      refusal: channel != null && !_hasTrack(channel)
          ? CommandReason.notFound
          : _busyRefusal(),
      write: () => _fade.owner.update((live) {
        // Asked when it has its turn: the unit may have changed until then.
        isTime = time == null ? channel != null : live.unit.has(time);
        return isTime ? live.withValue(channel, time) : null;
      }, address: channel),
    );
    return isTime ? answer : const CommandAnswer.refused(CommandReason.invalid);
  }

  /// Sets what every Fade time counts in.
  Future<CommandAnswer> setFadeUnit(SetFadeUnit command) => editSetting(
    _fade.owner,
    fxPersistence: _fxPersistence,
    refusal: _busyRefusal(),
    write: () => _fade.owner.update(
      (live) => live.unit == command.unit
          ? null
          : _fade.owner.durable.withUnit(command.unit),
      address: FadeFamily.unitAddress,
    ),
  );

  /// Turns a track around, unless it plays that way already.
  Future<CommandAnswer> setReversed(SetTrackReversed command) =>
      _turns.run(command.channel, () => _turn(command));

  Future<CommandAnswer> _turn(SetTrackReversed command) async {
    final SetTrackReversed(:channel, :reversed) = command;
    if (!_hasTrack(channel)) {
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    if (_busyRefusal() case final refusal?) {
      return CommandAnswer.refused(refusal);
    }
    bool isThere(LooperState state) => state.tracks.any(
      (track) => track.channel == channel && track.reversed == reversed,
    );
    if (isThere(_looper.state)) return const CommandAnswer.ok();
    final shown = rigShows(_looper, isThere);
    final result = await _reverse.toggle(channel);
    if (!result.isOk) return answerOf(result);
    return await shown
        ? const CommandAnswer.ok()
        : const CommandAnswer.refused(CommandReason.notReady);
  }

  /// Why nothing can be changed while a session loads, or while the console
  /// starts its audio or shuts down.
  CommandReason? _busyRefusal() => _fxPersistence.sessionTransitionActive
      ? CommandReason.sessionBusy
      : _takeLocked()
      ? CommandReason.notReady
      : null;

  bool _hasTrack(int channel) =>
      _looper.lastState.tracks.any((track) => track.channel == channel);
}
