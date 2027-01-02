import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/command_answers.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/looper/model/owned_setting.dart';
import 'package:segno/looper/model/record_length.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/model/record_timing.dart';

/// The console's Loop page, for the companion app: how loops record.
class LoopArea extends BridgeArea {
  /// Creates a [LoopArea].
  new({
    required this._looper,
    required this._fxPersistence,
    required this._tempo,
    required this._timing,
    required this._record,
    required this._playback,
    required this._takeLocked,
  });

  final LooperRepository _looper;
  final FxChainPersistence _fxPersistence;
  final TempoSettings _tempo;
  final RecordTimingSettings _timing;
  final RecordSettings _record;
  final PlaybackSettings _playback;
  final bool Function() _takeLocked;

  static const _mostBars = 64;

  @override
  Iterable<Stream<Object?>> get wakes => [
    _tempo.stream,
    _timing.stream,
    _record.stream,
    _playback.stream,
    _looper.looperState.map(_follows).distinct(),
  ];

  static (bool, bool) _follows(LooperState state) => (
    state.transport.syncTempo,
    state.transport.tempoSource != TempoSource.none,
  );

  @override
  void addTo(Map<String, StateValue> view, ViewAsk ask) {
    final state = _looper.lastState;
    final channels = {for (final track in state.tracks) track.channel};
    Map<int, V> shown<V>(Map<int, V> own) => {
      for (final MapEntry(key: channel, :value) in own.entries)
        if (channels.contains(channel)) channel: value,
    };
    final start = _tempo.recordStartOwner.live;
    final length = _record.owner.live;
    final decay = _playback.decayOwner.live;
    final (follows, timed) = _follows(state);
    view[StateKeys.recording] = RecordingInfo(
      ownTimings: shown(_timing.owner.live.trackOverrides),
      countIn: start.countInBars,
      onSound: start.soundStart,
      overdubs: state.transport.recDub,
      bars: length.defaultBars,
      ownBars: shown(length.trackOverrides),
      end: FirstLoopEnd.of(
        follows: follows,
        timed: timed,
        click: _tempo.clickModeOwner.value,
      ),
      fade: decay.defaultPercent,
      ownFades: shown(decay.trackOverrides),
    );
  }

  /// Sets when a take starts on one track.
  Future<CommandAnswer> setTrackTiming(SetTrackTiming command) {
    final address = RecordTimingAddress.track(command.channel);
    return _set(
      _timing.owner,
      () => _timing.owner.update(
        (live) => live.withValue(address, command.timing),
        address: address,
        edit: address,
      ),
      channel: command.channel,
    );
  }

  /// Sets what comes before a recording: bars that are counted, the first
  /// sound, or neither.
  Future<CommandAnswer> setTakeStart(SetTakeStart command) {
    final SetTakeStart(:countIn, :onSound) = command;
    final owner = _tempo.recordStartOwner;
    return _set(
      owner,
      () => owner.set(
        RecordStartSettings(countInBars: countIn, soundStart: onSound),
        // As the console's own two settings: one calls off a count that runs,
        // the other a track that waits for a sound.
        edit: onSound || (countIn == 0 && owner.live.soundStart)
            ? RecordStartEditKind.sound
            : RecordStartEditKind.countIn,
      ),
      refusal: !kCountInBarOptions.contains(countIn) || (onSound && countIn > 0)
          ? CommandReason.invalid
          : null,
    );
  }

  /// Sets what the press that ends a first loop does.
  Future<CommandAnswer> setSecondPress(SetSecondPress command) async {
    final refused =
        _busyRefusal() ?? (_looper.captureLocked ? CommandReason.locked : null);
    return refused == null
        ? answerOfSetting(await _record.setRecDub(value: command.overdubs))
        : CommandAnswer.refused(refused);
  }

  /// Sets how long a first loop is, for one track or for those without a
  /// length of their own.
  Future<CommandAnswer> setLoopLength(SetLoopLength command) async {
    final SetLoopLength(:channel, :bars) = command;
    final address = channel == null
        ? const RecordLengthAddress.defaults()
        : RecordLengthAddress.track(channel);
    var isShared = false;
    final answer = await _set(
      _record.owner,
      () => _record.owner.update(
        (live) {
          // Asked when it has its turn: the mode may have changed until then.
          isShared = live.sharesDefault(address);
          return isShared ? null : live.withBars(address, bars);
        },
        address: address,
        edit: address,
      ),
      channel: channel,
      refusal: _refusalOf(channel, bars, most: _mostBars),
    );
    return isShared
        ? const CommandAnswer.refused(CommandReason.locked)
        : answer;
  }

  /// Sets how much older layers fade, on one track or on those without a
  /// setting of their own.
  Future<CommandAnswer> setLayerFade(SetLayerFade command) {
    final SetLayerFade(:channel, :percent) = command;
    final address = channel == null
        ? const DecayAddress.defaults()
        : DecayAddress.track(channel);
    return _set(
      _playback.decayOwner,
      () => _playback.decayOwner.update(
        (live) => live.withValue(address, percent),
        address: address,
      ),
      channel: channel,
      refusal: _refusalOf(channel, percent, most: 100),
    );
  }

  /// Why [value] is none that [channel] can have. Only a track can go without
  /// one of its own.
  static CommandReason? _refusalOf(
    int? channel,
    int? value, {
    required int most,
  }) => (value == null ? channel != null : value >= 0 && value <= most)
      ? null
      : CommandReason.invalid;

  Future<CommandAnswer> _set(
    SettingsOwner<Object, Object?> owner,
    Future<SettingOutcome> Function() write, {
    int? channel,
    CommandReason? refusal,
  }) => editSetting(
    owner,
    fxPersistence: _fxPersistence,
    refusal: channel != null && !_hasTrack(channel)
        ? CommandReason.notFound
        : refusal ?? _busyRefusal(),
    write: write,
  );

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
