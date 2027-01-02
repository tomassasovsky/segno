import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/settings_families.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/model/owned_setting.dart';
import 'package:segno/looper/model/record_length.dart';
import 'package:segno/looper/model/record_options.dart';
import 'package:settings_repository/settings_repository.dart';

/// Owns the global record-behavior options and presents the Record length
/// owner: ControlCubit's port, the page's edits and the [RecordOptions]
/// projection. The length transaction is the owner's. Defaults to rec → play
/// behavior.
class RecordSettings implements RecordLengthControl {
  /// Builds the length owner over [repository] and [settings].
  new({
    required LooperRepository repository,
    required SettingsRepository settings,
    required LogSink log,
  }) : _repository = repository,
       _settings = settings,
       _log = log,
       owner = SettingsOwner(
         log: log,
         repository: repository,
         family: RecordLengthFamily(repository: repository, settings: settings),
       ) {
    _subscriptions = [
      repository.looperState.listen(_onLooperState),
      owner.changes.listen((_) => _sync()),
    ];
  }

  final LooperRepository _repository;
  final SettingsRepository _settings;
  final LogSink _log;

  /// The Record length and looper mode transaction.
  final SettingsOwner<RecordLengthVector, int?> owner;

  /// The owners in the registry's fixed order.
  List<SettingsOwner<Object, Object?>> get owners => [owner];

  final _states = StreamController<RecordOptions>.broadcast(sync: true);
  late final List<StreamSubscription<void>> _subscriptions;
  RecordOptions _state = const RecordOptions();
  bool _published = false;
  Future<void>? _loadFuture;
  Future<void>? _otherLoad;
  Future<void>? _closeFuture;
  int _userEditRevision = 0;

  /// Ends with the last change of the second press that was asked for.
  Future<void> _recDubChanges = Future.value();

  /// The second press a restart brings back; a session has its own. The start
  /// reads it and each change replaces it, so that no change waits for a read.
  /// Null until then, as when nothing is saved.
  bool? _savedRecDub;

  /// Current accepted record settings and edit eligibility.
  RecordOptions get state => _state;

  /// Accepted values and readiness changes for borrowed presentation.
  Stream<RecordOptions> get stream => _states.stream;

  void _emit(RecordOptions next) {
    if (_states.isClosed || _published && next == _state) return;
    _published = true;
    _state = next;
    _states.add(next);
  }

  void _sync() {
    // Length is published once a load confirms it; until then only its
    // availability and the capture lock are.
    if (!owner.initialized) {
      _emit(
        state.copyWith(
          recordLengthCaptureLocked: owner.captureLocked,
          recordLengthReady: false,
        ),
      );
      return;
    }
    final live = owner.live;
    _emit(
      state.copyWith(
        defaultLengthBars: live.defaultBars,
        trackLengthPresetOverrides: live.trackOverrides,
        recordLengthMode: live.mode,
        recordLengthCaptureLocked: owner.captureLocked,
        recordLengthReady: owner.ready,
      ),
    );
  }

  void _onLooperState(LooperState looper) {
    _emit(state.copyWith(recDub: looper.transport.recDub));
    _sync();
  }

  /// Restores the stored length, the rec/dub option and Band's rhythm
  /// tracks.
  Future<void> load() => _loadFuture ??= Future.wait([
    _otherLoad ??= _restoreOther(),
    owner.load(),
  ]).then((_) {});

  Future<void> _restoreOther() async {
    final session = _repository.sessionRevision;
    final revision = _userEditRevision;
    final recDub = await _settings.loadRecDub();
    // A change made meanwhile is newer than what was read.
    _savedRecDub ??= recDub;
    final rhythm = await _settings.loadRhythmTracks();
    if (_states.isClosed) return;
    if (session != _repository.sessionRevision ||
        revision != _userEditRevision) {
      return;
    }
    if (_repository.setRecDub(enabled: recDub).isOk) {
      _emit(state.copyWith(recDub: recDub));
    }
    _repository.setRhythmTracks({
      for (var channel = 0; channel < 8; channel++)
        if (rhythm & 1 << channel != 0) channel,
    });
  }

  @override
  RecordLengthSnapshot? get recordLengthSnapshot => state.recordLengthSnapshot;

  @override
  RecordLengthSnapshot get durableRecordLengthSnapshot {
    final durable = owner.durable;
    return RecordLengthSnapshot(
      defaultBars: durable.defaultBars,
      trackOverrides: durable.trackOverrides,
      mode: durable.mode,
      captureLocked: owner.captureLocked,
    );
  }

  @override
  RecordLengthLifetime get recordLengthLifetime => owner.lifetime;

  @override
  int recordLengthRevision(RecordLengthAddress address) =>
      owner.revisionOf(address);

  /// A Multi entry reports every track as superseded (null bars): no track
  /// kept a choice of its own.
  @override
  Stream<({RecordLengthAddress address, int? bars})>
  get ordinaryRecordLengthChanges => owner.ordinaryChanges
      .where((change) => change.address is RecordLengthAddress)
      .map((change) {
        final address = change.address! as RecordLengthAddress;
        return (
          address: address,
          bars: change.superseded ? null : change.value.at(address),
        );
      });

  /// Changes the ordinary default preset.
  Future<RecordLengthOutcome> setDefaultLengthBars(int bars) =>
      _setBars(const RecordLengthAddress.defaults(), bars.clamp(0, 64));

  @override
  Future<RecordLengthOutcome> setTrackRecordLength({
    required int channel,
    required int? bars,
  }) => _setBars(RecordLengthAddress.track(channel), bars);

  Future<RecordLengthOutcome> _setBars(
    RecordLengthAddress address,
    int? bars,
  ) async => _convert(
    await owner.update(
      (live) => _editable(live, address).withBars(address, bars),
      address: address,
      edit: address,
    ),
  );

  @override
  Future<RecordLengthOutcome> setControllerRecordLength(
    RecordLengthAddress address,
    int bars, {
    required RecordLengthLifetime lifetime,
    required int revision,
    int? releasedBars,
  }) async => _convert(
    await owner.updateController(
      (live) => _editable(live, address).withBars(address, bars),
      address: address,
      edit: address,
      lifetime: lifetime,
      revision: revision,
      released: releasedBars == null
          ? null
          : (held) => held.withBars(address, releasedBars),
    ),
  );

  /// What switching to [mode] would do right now, and the tracks behind a
  /// refusal.
  LooperModeBlock looperModeBlock(LooperMode mode) =>
      _repository.looperModeBlock(mode);

  /// Runs the one action that clears what blocks [mode]: clears the tracks
  /// whose lengths do not fit, ends the take, or withdraws the armed action.
  /// Returns the block it acted on.
  LooperModeBlock clearLooperModeBlock(LooperMode mode) =>
      _repository.clearLooperModeBlock(mode);

  /// Entering Multi retires the held track presets to their Released values.
  @override
  Future<RecordLengthOutcome> setLooperMode(LooperMode mode) async =>
      _convert(await changeLooperMode(mode));

  /// [setLooperMode], with the outcome of a setting.
  Future<SettingOutcome> changeLooperMode(LooperMode mode) => owner.update(
    (live) => mode == LooperMode.multi && live.mode != LooperMode.multi
        ? live.withMode(mode, overrides: owner.durable.trackOverrides)
        : live.withMode(mode),
    address: const LooperModeAddress(),
    edit: const LooperModeAddress(),
  );

  /// Multi shares the default: a track preset is not editable there.
  static RecordLengthVector _editable(
    RecordLengthVector live,
    RecordLengthAddress address,
  ) {
    if (live.sharesDefault(address)) {
      throw StateError('Track presets are not editable in Multi');
    }
    return live;
  }

  static RecordLengthOutcome _convert(SettingOutcome outcome) =>
      RecordLengthOutcome(
        RecordLengthStatus.values.byName(outcome.status.name),
        deferred: outcome.deferred,
        engineResult: outcome.engineResult,
        error: outcome.error,
      );

  /// Drains admitted work and disposes the owner.
  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    // A failed startup preference read remains visible to its load caller,
    // but cannot skip resource cleanup.
    await _otherLoad?.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    await Future.wait([
      for (final subscription in _subscriptions) subscription.cancel(),
    ]);
    await _recDubChanges;
    await owner.close();
    await _states.close();
  }

  /// Saves the rec/dub second-press mode and applies it, after the changes
  /// that were asked for before it. A take in progress keeps the one it
  /// started with.
  Future<SettingOutcome> setRecDub({required bool value}) {
    final change = _recDubChanges.then((_) => _changeRecDub(value));
    _recDubChanges = change;
    return change;
  }

  /// Saves first: what cannot be saved is never heard, so there is nothing to
  /// take back from a take or a session that began meanwhile.
  Future<SettingOutcome> _changeRecDub(bool value) async {
    const locked = SettingOutcome(
      SettingStatus.rejected,
      engineResult: EngineResult.notReady,
    );
    if (owner.captureLocked) return locked;
    _userEditRevision++;
    final session = _repository.sessionRevision;
    try {
      await _settings.saveRecDub(value: value);
      final refused = session != _repository.sessionRevision
          ? const SettingOutcome(SettingStatus.superseded)
          : owner.captureLocked
          ? locked
          : switch (_repository.setRecDub(enabled: value)) {
              EngineResult.ok => null,
              final result => SettingOutcome(
                SettingStatus.rejected,
                engineResult: result,
              ),
            };
      if (refused != null) {
        await _settings.saveRecDub(value: _savedRecDub ?? false);
        return refused;
      }
      _savedRecDub = value;
    } on Object catch (error, stack) {
      _log.error('recDub: save failed', error: error, stack: stack);
      return SettingOutcome(SettingStatus.rejected, error: error);
    }
    _emit(state.copyWith(recDub: value));
    return const SettingOutcome(SettingStatus.applied);
  }

  /// Marks [channel] as one of Band's rhythm tracks (SEG-203), or as a
  /// section with [rhythm] off, and saves the marks. It starts and stops
  /// nothing.
  Future<SettingOutcome> setRhythmTrack(
    int channel, {
    required bool rhythm,
  }) async {
    _userEditRevision++;
    final before = _repository.state.transport.rhythmTracks;
    final channels = {...before.where((each) => each != channel)};
    if (rhythm) channels.add(channel);
    final result = _repository.setRhythmTracks(channels);
    if (!result.isOk) {
      return SettingOutcome(SettingStatus.rejected, engineResult: result);
    }
    try {
      await _settings.saveRhythmTracks(
        channels.fold(0, (mask, channel) => mask | 1 << channel),
      );
    } on Object catch (error, stack) {
      _log.error('rhythm tracks: save failed', error: error, stack: stack);
      // What is not saved stays as it was, unless it changed again meanwhile.
      if (setEquals(_repository.state.transport.rhythmTracks, channels)) {
        _repository.setRhythmTracks(before);
      }
      return SettingOutcome(SettingStatus.rejected, error: error);
    }
    return const SettingOutcome(SettingStatus.applied);
  }
}
