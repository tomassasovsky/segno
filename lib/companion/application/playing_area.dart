import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/command_answers.dart';
import 'package:segno/companion/application/rig_shows.dart';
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
  }) : _reverse = FootReverseActions(repository: _looper);

  final LooperRepository _looper;
  final FxChainPersistence _fxPersistence;
  final FadeSettings _fade;
  final bool Function() _takeLocked;
  final FootReverseActions _reverse;
  Future<void> _lastTurn = Future.value();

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
  Future<CommandAnswer> setFadeTime(SetFadeTime command) {
    final SetFadeTime(:channel, :time) = command;
    return editSetting(
      _fade.owner,
      fxPersistence: _fxPersistence,
      refusal: channel != null && !_hasTrack(channel)
          ? CommandReason.notFound
          : _isFadeTime(time, canBeNone: channel != null)
          ? _lockRefusal()
          : CommandReason.invalid,
      write: () => _fade.owner.update(
        // Counted in the other unit since, it is no time any more.
        (live) => _isFadeTime(time, canBeNone: channel != null)
            ? live.withValue(channel, time)
            : null,
        address: channel,
      ),
    );
  }

  bool _isFadeTime(double? time, {required bool canBeNone}) {
    if (time == null) return canBeNone;
    final unit = _fade.live.unit;
    return [for (var step = 0; step < unit.steps; step++) unit.at(step)]
        .contains(time);
  }

  /// Sets what every Fade time counts in.
  Future<CommandAnswer> setFadeUnit(SetFadeUnit command) => editSetting(
    _fade.owner,
    fxPersistence: _fxPersistence,
    refusal: _lockRefusal(),
    write: () => _fade.owner.update(
      (live) => live.unit == command.unit
          ? null
          : _fade.owner.durable.withUnit(command.unit),
      address: FadeFamily.unitAddress,
    ),
  );

  /// Turns a track around, unless it plays that way already.
  Future<CommandAnswer> setReversed(SetTrackReversed command) {
    // Each turn goes by the way that the one before it left.
    final done = _lastTurn.then((_) => _turn(command));
    _lastTurn = done.then((_) {}, onError: (_) {});
    return done;
  }

  Future<CommandAnswer> _turn(SetTrackReversed command) async {
    final SetTrackReversed(:channel, :reversed) = command;
    if (!_hasTrack(channel)) {
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    if (_lockRefusal() case final refusal?) {
      return CommandAnswer.refused(refusal);
    }
    bool isThere(LooperState state) => state.tracks.any(
      (track) => track.channel == channel && track.reversed == reversed,
    );
    if (isThere(_looper.state)) return const CommandAnswer.ok();
    final shown = rigShows(_looper, isThere);
    final result = await _reverse.toggle(channel);
    if (!result.isOk) return answerOf(result);
    await shown;
    return const CommandAnswer.ok();
  }

  /// Why nothing can be changed while a take is made or a session loads.
  CommandReason? _lockRefusal() => _fxPersistence.sessionTransitionActive
      ? CommandReason.sessionBusy
      : _takeLocked()
      ? CommandReason.locked
      : null;

  bool _hasTrack(int channel) =>
      _looper.lastState.tracks.any((track) => track.channel == channel);
}
