import 'dart:convert';

import 'package:local_storage_client/local_storage_client.dart';
import 'package:meta/meta.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:settings_repository/src/appearance_settings.dart';
import 'package:settings_repository/src/console_led_settings.dart';
import 'package:settings_repository/src/display_role.dart';
import 'package:settings_repository/src/fade_durations.dart';
import 'package:settings_repository/src/midi_sync_settings.dart';
import 'package:settings_repository/src/pedal_hold_time.dart';
import 'package:settings_repository/src/readout_view_setup.dart';
import 'package:settings_repository/src/visible_area.dart';

/// Exact recording timing scalars. Missing tracks inherit; zero does not.
typedef RecordTimingCheckpoint = ({
  bool? quantize,
  int? division,
  Map<int, int> trackOverrides,
});

/// A pedal setup Save that did not complete durably.
final class PedalSetupSaveException implements Exception {
  /// Keeps the original storage failure and any checkpoint-restore failure.
  const new({
    required this.cause,
    required this.checkpointRestored,
    this.restoreFailure,
  });

  /// The failure that interrupted the requested Save.
  final Object cause;

  /// A second failure while restoring the exact previous stored value.
  final Object? restoreFailure;

  /// Whether the previous stored value was confirmed after the failed Save.
  final bool checkpointRestored;

  @override
  String toString() => restoreFailure == null
      ? 'Pedal setup Save failed: $cause'
      : 'Pedal setup Save failed: $cause; checkpoint restoration failed: '
            '$restoreFailure';
}

/// A MIDI configuration Save that was not confirmed durable.
final class MidiSettingsSaveException implements Exception {
  /// Preserves the original refusal and exact-checkpoint recovery result.
  const new({
    required this.cause,
    required this.checkpointRestored,
    this.restoreFailure,
  });

  /// Original write/readback failure.
  final Object cause;

  /// Whether rollback was verified byte for byte.
  final bool checkpointRestored;

  /// Rollback or rollback-verification failure, if any.
  final Object? restoreFailure;

  @override
  String toString() =>
      'MIDI settings Save failed: $cause; '
      'checkpoint restored: $checkpointRestored; $restoreFailure';
}

/// A persisted audio device configuration, used to auto-start the engine on
/// launch with the user's last-used options.
@immutable
class StoredAudioConfig {
  /// Creates a [StoredAudioConfig].
  const new({
    required this.sampleRate,
    required this.bufferFrames,
    this.inputChannels = 0,
    this.outputChannels = 0,
    this.maxLoopMinutes = 0,
    this.playbackDeviceId = '',
    this.captureDeviceId = '',
    this.deviceName = '',
  });

  /// Requested sample rate in Hz.
  final int sampleRate;

  /// Requested buffer (period) size in frames.
  final int bufferFrames;

  /// Requested hardware capture channel count (`0` => device default).
  final int inputChannels;

  /// Requested hardware playback channel count (`0` => device default).
  final int outputChannels;

  /// Maximum loop length the engine allocates per track, in whole minutes.
  /// `0` defers to the engine default. Stored as minutes (not frames) so the
  /// user's intent survives a later sample-rate change.
  final int maxLoopMinutes;

  /// Pinned playback device id (empty => system default).
  final String playbackDeviceId;

  /// Pinned capture device id (empty => system default).
  final String captureDeviceId;

  /// The name the device list gave the pinned interface when it last opened,
  /// to show while it is unplugged. Never used to find it. Empty when its name
  /// was never saved.
  final String deviceName;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StoredAudioConfig &&
          runtimeType == other.runtimeType &&
          sampleRate == other.sampleRate &&
          bufferFrames == other.bufferFrames &&
          inputChannels == other.inputChannels &&
          outputChannels == other.outputChannels &&
          maxLoopMinutes == other.maxLoopMinutes &&
          playbackDeviceId == other.playbackDeviceId &&
          captureDeviceId == other.captureDeviceId &&
          deviceName == other.deviceName;

  @override
  int get hashCode => Object.hash(
    sampleRate,
    bufferFrames,
    inputChannels,
    outputChannels,
    maxLoopMinutes,
    playbackDeviceId,
    captureDeviceId,
    deviceName,
  );
}

/// Persists user/device settings via a [KeyValueStore].
///
/// The per-input capture setup as this repository stores it (accepted
/// design, Audio routing): capture trim per input in dB, pan per mono input,
/// and every stereo pair's balance keyed by the pair's lower member. A plain
/// record rather than the looper domain's `InputSetup`, so this repository
/// holds no domain dependency; the app builds the model from it. Absent
/// entries are unity, centre and unpaired.
typedef StoredInputSetup = ({
  Map<int, double> trimDb,
  Map<int, double> pan,
  Map<int, double> pairs,
});

/// The appliance-wide saved mix and the current device's capture setup.
typedef StoredMixSettings = ({
  Map<int, double> trackLevels,
  Map<int, double> trackPans,
  Map<(int, int), double> laneLevels,
  Map<int, double> monitorLevels,
  Map<(int, int), int> laneInputs,
  Map<(int, int), int> laneOutputs,
  Map<int, int> laneCounts,
  StoredInputSetup inputSetup,
  StoredOutputSetup outputSetup,
});

/// The output setup as this repository stores it (accepted design, Output
/// setup): per destination (bus, one per stereo pair of outputs) its level,
/// mute, Mono and balance, each map holding only the destinations off that
/// fact's default (unity, unmuted, Stereo, centre). A plain record like
/// [StoredInputSetup].
typedef StoredOutputSetup = ({
  Map<int, double> level,
  Map<int, bool> muted,
  Map<int, bool> mono,
  Map<int, double> balance,
});

/// Stores the per-device record-offset latency calibration, the last-used audio
/// device configuration (so the engine can auto-start on launch), per-track
/// display names, and big-picture view preferences.
class SettingsRepository {
  /// Creates a [SettingsRepository] backed by [_store].
  ///
  /// [_alsaPeriods] is the effective ALSA period count the engine runs with,
  /// or `null` where that knob is not engaged (any non-Linux platform, or
  /// Linux without `SEGNO_ALSA_PERIODS` set). Derive it with
  /// [alsaPeriodsFromEnvironment]; the composition root passes it in.
  new({required this._store, this._alsaPeriods});

  final KeyValueStore _store;

  /// Completes when every setting changed so far is on the drive, or throws.
  /// The changes hold for this run either way, and are written once they can
  /// be. A drive that hangs counts as one that refuses, after a moment.
  ///
  /// Only for a caller that tells the player of a failed save: the audio
  /// never waits for the drive.
  Future<void> flush() => _store.flush();

  Future<void> _serializedWrite = Future<void>.value();

  Future<void> _writeIntScalar(String key, int? value, String failure) async {
    if (value == null) {
      await _store.remove(key);
    } else {
      await _store.setInt(key, value);
    }
    if (await _store.getInt(key) != value) throw StateError(failure);
  }

  Future<void> _writeBoolScalar(String key, bool? value, String failure) async {
    if (value == null) {
      await _store.remove(key);
    } else {
      await _store.setBool(key, value: value);
    }
    if (await _store.getBool(key) != value) throw StateError(failure);
  }

  Future<void> _writeDoubleScalar(
    String key,
    double? value,
    String failure,
  ) async {
    if (value == null) {
      await _store.remove(key);
    } else {
      await _store.setDouble(key, value);
    }
    if (await _store.getDouble(key) != value) throw StateError(failure);
  }

  static const _fadeDurationsKey = 'looper.fade_durations';

  /// Exact stored bytes/absence, ordered after preceding settings writes.
  Future<String?> readFadeDurationsCheckpoint() =>
      _serialize(() => _store.getString(_fadeDurationsKey));

  /// Writes the complete vector and verifies its exact encoded record.
  Future<void> saveFadeDurations(FadeDurations value) =>
      restoreFadeDurationsCheckpoint(jsonEncode(value.toJson()));

  /// Restores exact bytes/absence and verifies even noncanonical valid JSON.
  Future<void> restoreFadeDurationsCheckpoint(String? record) =>
      _serialize(() async {
        if (record == null) {
          await _store.remove(_fadeDurationsKey);
        } else {
          await _store.setString(_fadeDurationsKey, record);
        }
        if (await _store.getString(_fadeDurationsKey) != record) {
          throw StateError('Fade duration persistence was not confirmed');
        }
      });

  static const _instrumentsKey = 'instruments.working_copy';

  /// The instruments family's stored record (#1197): exact bytes or
  /// absence, ordered after preceding settings writes. The record's shape is
  /// the instrument repository's; this store keeps it verbatim.
  Future<String?> readInstrumentsCheckpoint() =>
      _serialize(() => _store.getString(_instrumentsKey));

  /// Restores the instruments record's exact bytes or absence and verifies
  /// the write.
  Future<void> restoreInstrumentsCheckpoint(String? record) =>
      _serialize(() async {
        if (record == null) {
          await _store.remove(_instrumentsKey);
        } else {
          await _store.setString(_instrumentsKey, record);
        }
        if (await _store.getString(_instrumentsKey) != record) {
          throw StateError('Instruments persistence was not confirmed');
        }
      });

  static const _savedSoundsKey = 'instruments.saved_sounds';

  /// The sounds saved from the instrument editor: the record's exact
  /// bytes, or null. The record's shape is the instrument repository's.
  Future<String?> loadSavedSounds() =>
      _serialize(() => _store.getString(_savedSoundsKey));

  /// Stores the saved sounds' [record] and verifies the write.
  Future<void> saveSavedSounds(String record) async {
    await _store.save({_savedSoundsKey: record});
    if (await _store.getString(_savedSoundsKey) != record) {
      throw StateError('Saved sounds persistence was not confirmed');
    }
  }

  Future<T> _serialize<T>(Future<T> Function() write) {
    final operation = _serializedWrite.then((_) => write());
    _serializedWrite = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace stackTrace) {},
    );
    return operation;
  }

  /// The effective ALSA period count, part of the latency-calibration key.
  ///
  /// The period count changes the ALSA playback start threshold (#809), which
  /// changes real output latency — so a record-offset calibration measured
  /// under one period count is stale under another, for the same device /
  /// sample-rate / buffer triple. Folding it into the key separates those
  /// offsets. A pre-#809 calibration under the legacy (period-less) key is
  /// not discarded but **migrated** on first read — see
  /// [loadLatencyOffsetFrames] — because it was measured with a cable: the
  /// automatic measurement that fills a missing offset (#1541) runs through
  /// the interface's digital loopback, which leaves the converters out.
  ///
  /// `null` means "knob not engaged" and keeps the legacy key shape, so every
  /// desktop calibration (and Linux with the variable unset, where #809 is a
  /// no-op) stays valid.
  final int? _alsaPeriods;

  /// Derives the effective ALSA period count from the raw
  /// `SEGNO_ALSA_PERIODS` environment value, mirroring the engine's own
  /// parser (`le_alsa_periods_from_env` in engine_miniaudio.c) so the key
  /// records what the engine actually runs with, not what was typed.
  ///
  /// Returns `null` for unset/empty (the engine keeps its default — the knob
  /// is not engaged). Otherwise parses the leading integer the way `strtol`
  /// does (no digits => 0, overflow saturates) and clamps into `[2, 8]`.
  static int? alsaPeriodsFromEnvironment(String? value) {
    if (value == null || value.isEmpty) return null;
    final digits = RegExp('^[+-]?[0-9]+').firstMatch(value.trimLeft());
    if (digits == null) return 2;
    // A run of digits too long for a Dart int can only be far out of [2, 8]:
    // saturate to the bound on its sign, as the engine's strtol + clamp does.
    final parsed =
        int.tryParse(digits[0]!) ?? (digits[0]!.startsWith('-') ? 0 : 8);
    return parsed.clamp(2, 8);
  }

  String _legacyLatencyKey(String device, int sampleRate, int bufferFrames) =>
      'latency_offset.$device.$sampleRate.$bufferFrames';

  String _latencyKey(String device, int sampleRate, int bufferFrames) {
    final base = _legacyLatencyKey(device, sampleRate, bufferFrames);
    // Appended only when the ALSA periods knob is engaged, so desktop keys
    // keep their historical shape and stay valid (see [_alsaPeriods]).
    return _alsaPeriods == null ? base : '$base.p$_alsaPeriods';
  }

  /// How many frames #809 added to real output latency versus the legacy
  /// (pre-#809, period-less) configuration, for this period count and buffer.
  ///
  /// The patched ALSA start threshold (miniaudio.h, SEGNO PATCH #809) is
  /// `max(2 * period, (period * periods) ~/ 2)`; stock was `2 * period`. The
  /// steady-state output latency moves by exactly the threshold delta —
  /// that is the PR's own premise ("the steady-state cost is exactly the
  /// added frames in output latency") — so:
  ///
  ///   delta = max(0, (bufferFrames * periods) ~/ 2 - 2 * bufferFrames)
  ///
  /// which is 0 for periods <= 4 and, e.g., `2 * bufferFrames` at the
  /// appliance's shipped 8. `period` here is [bufferFrames]: the engine
  /// requests `periodSizeInFrames = buffer_frames` (engine_miniaudio.c) and
  /// the key stores that same requested value. Caveat, accepted: the
  /// threshold itself uses the NEGOTIATED internalPeriodSize/internalPeriods,
  /// while this uses the requested buffer and the clamped requested period
  /// count — they match on the appliance's Scarlett (per the launcher's
  /// hw_params note), which is the only place the knob ships engaged.
  int _startThresholdDeltaFrames(int bufferFrames) {
    final halfRing = bufferFrames * _alsaPeriods! ~/ 2;
    final legacyThreshold = 2 * bufferFrames;
    return halfRing > legacyThreshold ? halfRing - legacyThreshold : 0;
  }

  /// Loads the saved record-offset (frames) for the given device profile, or
  /// `null` if none has been stored.
  ///
  /// When the ALSA periods knob is engaged and the period-qualified key is
  /// empty, a calibration stored under the legacy key is migrated: returned
  /// shifted by [_startThresholdDeltaFrames] and persisted under the
  /// qualified key. Discarding it instead would replace a cable measurement
  /// with a loopback one that leaves the converters out (see [_alsaPeriods]),
  /// and the shift is exact because #809 changes output
  /// latency by precisely the threshold delta. This is a one-time value
  /// migration for calibrations on shipped hardware, not a compatibility
  /// code path (AGENTS.md): the legacy key is never read again once the
  /// qualified key exists. It runs even at delta 0 (periods <= 4, where #809
  /// is a no-op): the qualified key still materialises so the legacy entry
  /// stays a pristine pre-#809 baseline — subsequent saves land on the
  /// qualified key, never overwrite the legacy one, and a later period-count
  /// change migrates from the baseline again with its own delta. The legacy
  /// entry is left in place for exactly that reason, and so a downgrade to a
  /// pre-#809 build still finds its own correct value.
  Future<int?> loadLatencyOffsetFrames({
    required String device,
    required int sampleRate,
    required int bufferFrames,
  }) async {
    final key = _latencyKey(device, sampleRate, bufferFrames);
    final stored = await _store.getInt(key);
    if (stored != null || _alsaPeriods == null) return stored;
    final legacy = await _store.getInt(
      _legacyLatencyKey(device, sampleRate, bufferFrames),
    );
    if (legacy == null) return null;
    final migrated = legacy + _startThresholdDeltaFrames(bufferFrames);
    await _store.setInt(key, migrated);
    return migrated;
  }

  /// The record offset saved while every interface had one name (SEG-316),
  /// for a [device] that has none of its own at this profile and no loopback
  /// to measure one through; `null` when it has its own, a 0 included, or
  /// none was saved.
  Future<int?> loadSharedLatencyOffsetFrames({
    required String device,
    required int sampleRate,
    required int bufferFrames,
  }) async {
    final own = await loadLatencyOffsetFrames(
      device: device,
      sampleRate: sampleRate,
      bufferFrames: bufferFrames,
    );
    if (own != null) return null;
    return await loadLatencyOffsetFrames(
      device: _sharedInterface,
      sampleRate: sampleRate,
      bufferFrames: bufferFrames,
    );
  }

  /// Saves the record-offset (frames) for the given device profile.
  Future<void> saveLatencyOffsetFrames({
    required String device,
    required int sampleRate,
    required int bufferFrames,
    required int frames,
  }) => _store.setInt(_latencyKey(device, sampleRate, bufferFrames), frames);

  static const String _audioSampleRateKey = 'audio.sample_rate';
  static const String _audioBufferFramesKey = 'audio.buffer_frames';
  // Legacy global input-monitor flag. No longer part of [StoredAudioConfig]:
  // monitoring is now the per-input routing graph (the `monitor_input.N` keys).
  // Read only by the one-time monitor migration via [loadLegacyMonitorInput].
  static const String _audioMonitorKey = 'audio.monitor_input';
  static const String _audioInputChannelsKey = 'audio.input_channels';
  static const String _audioOutputChannelsKey = 'audio.output_channels';
  static const String _audioMaxLoopMinutesKey = 'audio.max_loop_minutes';
  static const String _audioPlaybackDeviceIdKey = 'audio.playback_device_id';
  static const String _audioCaptureDeviceIdKey = 'audio.capture_device_id';
  static const String _audioDeviceNameKey = 'audio.device_name';

  /// Loads the last-used audio configuration, or `null` if none has been saved
  /// yet (a first run, so the setup flow should be shown).
  Future<StoredAudioConfig?> loadAudioConfig() async {
    final sampleRate = await _store.getInt(_audioSampleRateKey);
    final bufferFrames = await _store.getInt(_audioBufferFramesKey);
    if (sampleRate == null || bufferFrames == null) return null;
    return StoredAudioConfig(
      sampleRate: sampleRate,
      bufferFrames: bufferFrames,
      inputChannels: await _store.getInt(_audioInputChannelsKey) ?? 0,
      outputChannels: await _store.getInt(_audioOutputChannelsKey) ?? 0,
      maxLoopMinutes: await _store.getInt(_audioMaxLoopMinutesKey) ?? 0,
      playbackDeviceId: await _store.getString(_audioPlaybackDeviceIdKey) ?? '',
      captureDeviceId: await _store.getString(_audioCaptureDeviceIdKey) ?? '',
      deviceName: await _store.getString(_audioDeviceNameKey) ?? '',
    );
  }

  /// Loads the legacy global input-monitor flag, or `null` if it was never set.
  /// Only the one-time monitor migration reads this — the live app no longer
  /// persists it (monitoring is the per-input routing graph). Nullable so the
  /// migration can tell "never configured" apart from an explicit choice.
  Future<bool?> loadLegacyMonitorInput() => _store.getBool(_audioMonitorKey);

  static const String _monitorMigratedV1Key = 'monitor.migrated_v1';

  /// Whether the one-time legacy-monitor migration has already run. Defaults to
  /// `false` so a fresh install runs (and no-ops) it once.
  Future<bool> loadMonitorMigratedV1() async =>
      await _store.getBool(_monitorMigratedV1Key) ?? false;

  /// Marks the one-time legacy-monitor migration done so it never re-runs.
  Future<void> saveMonitorMigratedV1() =>
      _store.setBool(_monitorMigratedV1Key, value: true);

  static const String _monitorMigratedV2Key = 'monitor.migrated_v2';

  /// Whether the one-time single-route → multi-lane monitor migration (v2) has
  /// already run. Defaults to `false` so a fresh install runs (and no-ops) it
  /// once. Runs after v1 (the global → per-input step) so a cold upgrade folds
  /// both in order.
  Future<bool> loadMonitorMigratedV2() async =>
      await _store.getBool(_monitorMigratedV2Key) ?? false;

  /// Marks the v2 monitor-lane migration done so it never re-runs.
  Future<void> saveMonitorMigratedV2() =>
      _store.setBool(_monitorMigratedV2Key, value: true);

  static const String _monitorMigratedV3Key = 'monitor.migrated_v3';

  /// Whether the one-time multi-lane → single-chain monitor fold (v3) has
  /// already run. Defaults to `false` so a fresh install runs (and no-ops) it
  /// once. Runs after v2 so a cold v1→v2→v3 upgrade folds in order.
  Future<bool> loadMonitorMigratedV3() async =>
      await _store.getBool(_monitorMigratedV3Key) ?? false;

  /// Marks the v3 single-chain monitor fold done so it never re-runs.
  Future<void> saveMonitorMigratedV3() =>
      _store.setBool(_monitorMigratedV3Key, value: true);

  /// Saves the audio [config] so the engine can auto-start with it next launch.
  Future<void> saveAudioConfig(StoredAudioConfig config) => _store.setAll({
    _audioSampleRateKey: config.sampleRate,
    _audioBufferFramesKey: config.bufferFrames,
    _audioInputChannelsKey: config.inputChannels,
    _audioOutputChannelsKey: config.outputChannels,
    _audioMaxLoopMinutesKey: config.maxLoopMinutes,
    _audioPlaybackDeviceIdKey: config.playbackDeviceId,
    _audioCaptureDeviceIdKey: config.captureDeviceId,
    _audioDeviceNameKey: config.deviceName,
  });

  /// Saves [name] as the pinned interface's ([StoredAudioConfig.deviceName]),
  /// for an interface that opened without [saveAudioConfig]: at a start, or
  /// when it was plugged in.
  // Nothing is read first: a config saved meanwhile would get the old name.
  Future<void> saveAudioDeviceName(String name) =>
      _store.setString(_audioDeviceNameKey, name);

  static const String _midiInputDeviceKey = 'midi.input_device';

  /// Loads the MIDI controller the MIDI page shows as `(id, name)`, or `null`
  /// when none has been chosen. The `id` is the per-OS stable device token;
  /// `name` is the human-readable label kept so the page can name the device
  /// even while it is absent. The pair is one durable record.
  Future<({String id, String name})?> loadMidiDevice() async {
    final raw = await _store.getString(_midiInputDeviceKey);
    if (raw == null) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const FormatException('Invalid saved MIDI input device');
    }
    if (decoded is! Map<String, dynamic> ||
        decoded.length != 2 ||
        decoded['id'] is! String ||
        (decoded['id'] as String).isEmpty ||
        decoded['name'] is! String) {
      throw const FormatException('Invalid saved MIDI input device');
    }
    return (id: decoded['id'] as String, name: decoded['name'] as String);
  }

  /// Saves [id]/[name] as the MIDI controller the MIDI page shows.
  Future<void> saveMidiDevice({
    required String id,
    required String name,
  }) async {
    if (id.isEmpty) throw ArgumentError.value(id, 'id', 'Must not be empty');
    final raw = jsonEncode({'id': id, 'name': name});
    await _store.setString(_midiInputDeviceKey, raw);
    if (await _store.getString(_midiInputDeviceKey) != raw) {
      throw StateError('Saved MIDI input device was not confirmed');
    }
  }

  static const String _midiConfigurationKey = 'midi.configuration';

  /// One atomic opaque envelope for Remote enable and all mappings.
  Future<String?> loadMidiConfiguration() async {
    await _serializedWrite;
    return await _store.getString(_midiConfigurationKey);
  }

  /// Confirms exact saved bytes; on refusal restores and verifies the
  /// checkpoint.
  Future<void> saveMidiConfiguration(String encoded) =>
      _saveConfirmed(_midiConfigurationKey, encoded);

  static const String _midiSyncKey = 'midi.sync';

  /// The MIDI clock settings; the defaults when none were saved. Throws a
  /// [FormatException] when the saved ones cannot be read.
  Future<MidiSyncSettings> loadMidiSync() async {
    await _serializedWrite;
    final raw = await _store.getString(_midiSyncKey);
    return raw == null
        ? const MidiSyncSettings()
        : MidiSyncSettings.decode(raw);
  }

  /// Saves the MIDI clock settings, confirmed as [saveMidiConfiguration]'s
  /// are.
  Future<void> saveMidiSync(MidiSyncSettings settings) =>
      _saveConfirmed(_midiSyncKey, settings.encode());

  Future<void> _saveConfirmed(String key, String encoded) =>
      _serialize(() async {
        final String? checkpoint;
        try {
          checkpoint = await _store.getString(key);
        } on Object catch (error, trace) {
          Error.throwWithStackTrace(
            MidiSettingsSaveException(cause: error, checkpointRestored: false),
            trace,
          );
        }
        try {
          await _store.setString(key, encoded);
          if (await _store.getString(key) != encoded) {
            throw StateError('$key write was not retained');
          }
        } on Object catch (error, trace) {
          try {
            if (checkpoint == null) {
              await _store.remove(key);
            } else {
              await _store.setString(key, checkpoint);
            }
            if (await _store.getString(key) != checkpoint) {
              throw StateError('$key checkpoint was not restored');
            }
          } on Object catch (restoreError, restoreTrace) {
            Error.throwWithStackTrace(
              MidiSettingsSaveException(
                cause: error,
                checkpointRestored: false,
                restoreFailure: restoreError,
              ),
              restoreTrace,
            );
          }
          Error.throwWithStackTrace(
            MidiSettingsSaveException(cause: error, checkpointRestored: true),
            trace,
          );
        }
      });

  static const String _pedalLongPressMsKey = 'pedal.long_press_ms';

  /// Loads how long a pedal is held for its Hold. A stored time that is not
  /// offered loads as the nearest one that is.
  Future<PedalHoldTime> loadPedalHoldTime() async =>
      PedalHoldTime.nearest(await _store.getInt(_pedalLongPressMsKey));

  /// Saves how long a pedal is held for its Hold.
  Future<void> savePedalHoldTime(PedalHoldTime time) =>
      _store.setInt(_pedalLongPressMsKey, time.milliseconds);

  static const String _tunerReferenceHzKey = 'tuner.reference_hz';
  static const String _tunerInputKey = 'tuner.input';

  /// The lowest A4 reference the tuner accepts, in Hz.
  static const int tunerReferenceMinHz = 420;

  /// The highest A4 reference the tuner accepts, in Hz.
  static const int tunerReferenceMaxHz = 460;

  /// The A4 reference the tuner starts from and resets to, in Hz.
  static const int tunerReferenceDefaultHz = 440;

  /// Loads the tuner's A4 reference in Hz: an appliance preference, not
  /// Session state (#1229). Defaults to 440, and a stored value outside
  /// 420–460 reads clamped into it.
  Future<int> loadTunerReferenceHz() async =>
      (await _store.getInt(_tunerReferenceHzKey) ?? tunerReferenceDefaultHz)
          .clamp(tunerReferenceMinHz, tunerReferenceMaxHz);

  /// Saves the tuner's A4 reference, clamped to 420–460 Hz.
  Future<void> saveTunerReferenceHz(int hz) => _store.setInt(
    _tunerReferenceHzKey,
    hz.clamp(tunerReferenceMinHz, tunerReferenceMaxHz),
  );

  /// Loads the hardware input the tuner listens to, or `-1` for "the first
  /// one available" (the default). An appliance preference, not Session
  /// state; a negative stored value reads as `-1`.
  Future<int> loadTunerInput() async {
    final input = await _store.getInt(_tunerInputKey) ?? -1;
    return input < 0 ? -1 : input;
  }

  /// Saves the tuner's input; any negative value stores `-1`.
  Future<void> saveTunerInput(int input) =>
      _store.setInt(_tunerInputKey, input < 0 ? -1 : input);

  static const String _trackStartKey = 'transport.track_start';
  static const String _trackStopKey = 'transport.track_stop';
  static const String _stopInTracksKey = 'transport.stop_in_tracks';

  /// Loads how a stopped track starts again, as the name the app saved, or
  /// null for its default. An appliance preference, not Session state
  /// (SEG-201), as the two below.
  Future<String?> loadTrackStart() => _store.getString(_trackStartKey);

  /// Saves how a stopped track starts again.
  Future<void> saveTrackStart(String name) =>
      _store.setString(_trackStartKey, name);

  /// Loads when a track that is stopped falls silent, or null.
  Future<String?> loadTrackStop() => _store.getString(_trackStopKey);

  /// Saves when a track that is stopped falls silent.
  Future<void> saveTrackStop(String name) =>
      _store.setString(_trackStopKey, name);

  /// Loads what STOP does in Tracks mode, or null.
  Future<String?> loadStopInTracks() => _store.getString(_stopInTracksKey);

  /// Saves what STOP does in Tracks mode.
  Future<void> saveStopInTracks(String name) =>
      _store.setString(_stopInTracksKey, name);

  static const String _pedalSetupKey = 'pedal.setup';

  /// Loads the persisted built-in footswitch setup blob, or `null` if unset.
  ///
  /// Opaque here on purpose: the setup names actions in a vocabulary the
  /// presentation layer owns, and a repository that could read it would be a
  /// second place able to decide what a footswitch means.
  Future<String?> loadPedalSetup() async {
    await _serializedWrite;
    return await _store.getString(_pedalSetupKey);
  }

  /// Saves the built-in footswitch setup blob, restoring the exact prior value
  /// if a store reports failure after writing.
  Future<void> savePedalSetup(String encoded) => _serialize(() async {
    final String? checkpoint;
    try {
      checkpoint = await _store.getString(_pedalSetupKey);
    } on Object catch (readError, readStackTrace) {
      Error.throwWithStackTrace(
        PedalSetupSaveException(cause: readError, checkpointRestored: false),
        readStackTrace,
      );
    }
    try {
      await _store.setString(_pedalSetupKey, encoded);
      if (await _store.getString(_pedalSetupKey) != encoded) {
        throw Exception('pedal setup write was not retained');
      }
    } on Object catch (saveError, saveStackTrace) {
      try {
        if (checkpoint == null) {
          await _store.remove(_pedalSetupKey);
        } else {
          await _store.setString(_pedalSetupKey, checkpoint);
        }
        if (await _store.getString(_pedalSetupKey) != checkpoint) {
          throw Exception('pedal setup checkpoint was not restored');
        }
      } on Object catch (restoreError, restoreStackTrace) {
        Error.throwWithStackTrace(
          PedalSetupSaveException(
            cause: saveError,
            checkpointRestored: false,
            restoreFailure: restoreError,
          ),
          restoreStackTrace,
        );
      }
      Error.throwWithStackTrace(
        PedalSetupSaveException(cause: saveError, checkpointRestored: true),
        saveStackTrace,
      );
    }
  });

  static const String _pedalClearFadeMsKey = 'pedal.clear_fade_ms';

  /// Loads the pedal clear-all fade/guard window in milliseconds (`0` disables
  /// the guard — Clear erases immediately). Defaults to `1000` when unset.
  Future<int> loadPedalClearFadeMs() async =>
      await _store.getInt(_pedalClearFadeMsKey) ?? 1000;

  /// Saves the pedal clear-all fade/guard window in milliseconds.
  Future<void> savePedalClearFadeMs(int ms) =>
      _store.setInt(_pedalClearFadeMsKey, ms);

  static const String _showWaveformWindowKey = 'ui.waveform_window';

  /// Whether the secondary output-waveform window should open. Defaults to
  /// `true` when unset.
  Future<bool> loadShowWaveformWindow() async =>
      await _store.getBool(_showWaveformWindowKey) ?? true;

  /// Saves whether the secondary output-waveform window should open.
  Future<void> saveShowWaveformWindow({required bool value}) =>
      _store.setBool(_showWaveformWindowKey, value: value);

  static const String _readoutViewsKey = 'ui.readout_views';

  /// Which readout views are on, their order and the one the readout starts
  /// on (SEG-237). A missing or unreadable record reads as the defaults:
  /// the selected track alone.
  Future<ReadoutViewSetup> loadReadoutViews() async {
    final raw = await _store.getString(_readoutViewsKey);
    if (raw == null) return ReadoutViewSetup.defaults;
    try {
      return ReadoutViewSetup.fromJson(jsonDecode(raw));
    } on FormatException {
      return ReadoutViewSetup.defaults;
    }
  }

  /// Saves the readout views.
  Future<void> saveReadoutViews(ReadoutViewSetup setup) =>
      _store.setString(_readoutViewsKey, jsonEncode(setup.toJson()));

  static const String _companionKey = 'companion.settings';

  /// The phones and tablets paired with the console and whether they may
  /// connect (SEG-295), as `companion_repository` writes them, or null when
  /// nothing readable is saved.
  Future<Map<String, Object?>?> loadCompanionSettings() async {
    final raw = await _store.getString(_companionKey);
    if (raw == null) return null;
    try {
      return switch (jsonDecode(raw)) {
        final Map<String, Object?> settings => settings,
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }

  /// Saves the paired phones and tablets.
  Future<void> saveCompanionSettings(Map<String, Object?> settings) =>
      _store.setString(_companionKey, jsonEncode(settings));

  static const String _fxStopNoticeKey = 'fx.stop_change_notice_shown';

  /// Whether the one-time notice that FX mode's Stop no longer switches every
  /// track's effects off has been shown (#1229). Defaults to `false`.
  Future<bool> loadFxStopChangeNoticeShown() async =>
      await _store.getBool(_fxStopNoticeKey) ?? false;

  /// Records that the FX Stop change notice has been shown.
  Future<void> saveFxStopChangeNoticeShown() =>
      _store.setBool(_fxStopNoticeKey, value: true);

  static const String _appearanceKey = 'ui.appearance';

  /// The Setup › Appearance choices (SEG-229). A choice never saved, or one
  /// this build does not know, reads as its default.
  Future<AppearanceSettings> loadAppearance() async {
    Future<T> read<T extends Enum>(
      List<T> values,
      String name,
      T fallback,
    ) async {
      final saved = await _store.getString('$_appearanceKey.$name');
      for (final value in values) {
        if (value.name == saved) return value;
      }
      return fallback;
    }

    const d = AppearanceSettings();
    return AppearanceSettings(
      trackView: await read(TrackView.values, 'trackView', d.trackView),
      overdubColour: await read(
        OverdubColour.values,
        'overdubColour',
        d.overdubColour,
      ),
      textSize: await read(StageTextSize.values, 'textSize', d.textSize),
      mixerMode: await read(MixerModeShows.values, 'mixerMode', d.mixerMode),
      motion: await read(StageMotion.values, 'motion', d.motion),
      setupOpensAs: await read(
        SetupOpensAs.values,
        'setupOpensAs',
        d.setupOpensAs,
      ),
      footModeColours: await read(
        FootModeColours.values,
        'footModeColours',
        d.footModeColours,
      ),
    );
  }

  /// Saves the Setup › Appearance choices. Given [previous], writes only the
  /// choices that differ from it, so a choice made before the saved ones
  /// were read never writes defaults over the others.
  Future<void> saveAppearance(
    AppearanceSettings value, {
    AppearanceSettings? previous,
  }) async {
    final before = previous == null ? null : _appearanceNames(previous);
    for (final MapEntry(:key, :value) in _appearanceNames(value).entries) {
      if (before?[key] == value) continue;
      await _store.setString('$_appearanceKey.$key', value);
    }
  }

  static Map<String, String> _appearanceNames(AppearanceSettings value) => {
    'trackView': value.trackView.name,
    'overdubColour': value.overdubColour.name,
    'textSize': value.textSize.name,
    'mixerMode': value.mixerMode.name,
    'motion': value.motion.name,
    'setupOpensAs': value.setupOpensAs.name,
    'footModeColours': value.footModeColours.name,
  };

  static const String _highContrastKey = 'ui.high_contrast';

  /// Whether the manual high-contrast theme override is on. Defaults to
  /// `false`. Desktop platforms (macOS / Windows / Linux) do not deliver the OS
  /// high-contrast flag to Flutter, so this toggle is the only way to enable
  /// the high-contrast palette there.
  Future<bool> loadHighContrast() async =>
      await _store.getBool(_highContrastKey) ?? false;

  /// Saves the high-contrast override.
  Future<void> saveHighContrast({required bool value}) =>
      _store.setBool(_highContrastKey, value: value);

  /// The one brightness the console kept for both panels before each panel
  /// had its own. Read as each panel's starting value and never written, so
  /// a downgrade still finds it.
  static const String _legacyBrightnessKey = 'ui.brightness';

  static String _displayBrightnessKey(DisplayRole role) =>
      'ui.brightness.${role.name}';

  /// The dimmest a panel can be set to (`0..1`): 20%, the accepted range's
  /// floor.
  static const double minDisplayBrightness = 0.2;

  /// A panel's brightness before it was ever set: 80%.
  static const double defaultDisplayBrightness = 0.8;

  /// [role]'s panel brightness, in
  /// `[minDisplayBrightness, 1]`.
  ///
  /// A panel never set starts from the single brightness older builds kept
  /// for both, clamped into the range (a 10% setting becomes 20%), and
  /// otherwise from [defaultDisplayBrightness].
  Future<double> loadDisplayBrightness(DisplayRole role) async {
    final value =
        await _store.getDouble(_displayBrightnessKey(role)) ??
        await _store.getDouble(_legacyBrightnessKey) ??
        defaultDisplayBrightness;
    return value.clamp(minDisplayBrightness, 1.0);
  }

  /// Saves [role]'s panel brightness, clamped into the range.
  Future<void> saveDisplayBrightness(DisplayRole role, double value) async {
    await _store.setDouble(
      _displayBrightnessKey(role),
      value.clamp(minDisplayBrightness, 1.0),
    );
    await _store.flush();
  }

  static String _visibleAreaKey(DisplayRole role) =>
      'ui.visible_area.${role.name}';

  /// How much of [role]'s panel the metal covers; [kWholePanel] when it was
  /// never set, or when what is stored is not a valid area.
  Future<VisibleArea> loadVisibleArea(DisplayRole role) async =>
      decodeVisibleArea(await _store.getString(_visibleAreaKey(role)));

  /// Saves how much of [role]'s panel the metal covers, each side clamped
  /// into range. A drive that does not take it leaves the old area.
  Future<void> saveVisibleArea(DisplayRole role, VisibleArea area) => _store
      .save({_visibleAreaKey(role): encodeVisibleArea(clampVisibleArea(area))});

  /// Puts [area] back as what the metal covers of [role]'s panel. It holds
  /// whether or not the drive takes it now.
  Future<void> restoreVisibleArea(DisplayRole role, VisibleArea area) =>
      _store.setString(
        _visibleAreaKey(role),
        encodeVisibleArea(clampVisibleArea(area)),
      );

  static const String _idleDimKey = 'ui.idle_dim_seconds';

  /// How long the console may sit idle before both panels dim, in seconds.
  static const List<int> idleDimChoices = [0, 120, 300, 600];

  /// The idle period before dimming, one of [idleDimChoices]; `0` (never,
  /// the default) for an unset or unknown value.
  Future<int> loadIdleDimSeconds() async {
    final seconds = await _store.getInt(_idleDimKey) ?? 0;
    return idleDimChoices.contains(seconds) ? seconds : 0;
  }

  /// Saves the idle period; a value outside [idleDimChoices] is refused.
  Future<void> saveIdleDimSeconds(int seconds) async {
    if (!idleDimChoices.contains(seconds)) {
      throw ArgumentError.value(seconds, 'seconds', 'not an idle-dim choice');
    }
    await _store.setInt(_idleDimKey, seconds);
    await _store.flush();
  }

  static const String _ledBrightnessKey = 'console_leds.brightness';
  static const String _ledAutomaticKey = 'console_leds.automatic';
  static const String _ledOffsetKey = 'console_leds.offset';

  /// The console's LED brightness and its automatic setting (#1564). Unset
  /// fields read as [ConsoleLedSettings]' defaults: full brightness, manual,
  /// as the console has always been. Stored values are clamped into range.
  Future<ConsoleLedSettings> loadConsoleLeds() async {
    const defaults = ConsoleLedSettings();
    return ConsoleLedSettings(
      brightness:
          (await _store.getDouble(_ledBrightnessKey) ?? defaults.brightness)
              .clamp(
                ConsoleLedSettings.minBrightness,
                ConsoleLedSettings.maxBrightness,
              ),
      automatic: await _store.getBool(_ledAutomaticKey) ?? defaults.automatic,
      offset: (await _store.getDouble(_ledOffsetKey) ?? defaults.offset).clamp(
        -1.0,
        1.0,
      ),
    );
  }

  /// Saves [settings].
  Future<void> saveConsoleLeds(ConsoleLedSettings settings) async {
    await _store.setAll({
      _ledBrightnessKey: settings.brightness,
      _ledAutomaticKey: settings.automatic,
      _ledOffsetKey: settings.offset,
    });
    await _store.flush();
  }

  static const String _ledReadingKey = 'console_leds.last_reading';

  /// The last light-sensor reading the console saw (#1564), or `null` for
  /// none: Automatic holds it at launch until the board reports.
  Future<int?> loadConsoleLedReading() async {
    final reading = await _store.getInt(_ledReadingKey);
    return reading != null && reading >= 0 && reading <= 255 ? reading : null;
  }

  /// Saves the last light-sensor reading.
  Future<void> saveConsoleLedReading(int reading) =>
      _store.setInt(_ledReadingKey, reading);

  static const String _bluetoothRetiredNoticeKey = 'bluetooth.retired_notice';

  /// Whether the app has told this install that its Bluetooth pairings will
  /// not reconnect. Defaults to `false`.
  Future<bool> loadBluetoothRetiredNoticeShown() async =>
      await _store.getBool(_bluetoothRetiredNoticeKey) ?? false;

  /// Records that the Bluetooth retirement notice was shown, so it is shown
  /// once.
  Future<void> saveBluetoothRetiredNoticeShown() =>
      _store.setBool(_bluetoothRetiredNoticeKey, value: true);

  static const String _defaultInteractionModeKey = 'looper.default_mode';

  /// Returns the boot-default interaction mode an earlier build stored (an
  /// opaque token, e.g. `'record'` or `'mute'`), or `null` when none was, and
  /// removes it.
  ///
  /// The console no longer has a boot-default mode: it always starts in
  /// Record. This read exists once, so an install that booted into another
  /// mode can be told; after it the key is gone and the answer is `null`.
  Future<String?> takeRetiredDefaultInteractionMode() async {
    final token = await _store.getString(_defaultInteractionModeKey);
    if (token != null) await _store.remove(_defaultInteractionModeKey);
    return token;
  }

  static const String _pedalBindingsKey = 'pedal.bindings';

  /// Loads the GLOBAL pedal remap as its opaque encoded string, or `null` when
  /// none was ever saved (every footswitch keeps its contextual default).
  ///
  /// Opaque here on purpose: the binding model lives app-side next to
  /// `ControlCubit`, so this package persists the string without knowing its
  /// shape — the same treatment the FX chain envelopes get. A session may
  /// carry its own set, which overrides this one wholesale (A12); that copy
  /// rides the session bundle, not this key.
  Future<String?> loadPedalBindings() => _store.getString(_pedalBindingsKey);

  /// Saves the global pedal remap as its [encoded] string.
  Future<void> savePedalBindings(String encoded) =>
      _store.setString(_pedalBindingsKey, encoded);

  /// The key the recent-plugin order lives under.
  ///
  /// Visible so a test can fail THIS read specifically without copying the
  /// string — a copy stops matching the day the key is renamed, and the test
  /// then passes because nothing threw at all. The only key here that is not
  /// private, and annotated so production code does not start depending on
  /// one storage detail out of fifty.
  @visibleForTesting
  static const String recentPluginsKey = 'fx.recent_plugins';

  /// The plugin ids most recently added to a chain, newest first.
  ///
  /// A convenience, not a source of truth: the add dialog offers a short
  /// shelf so the four plugins someone actually uses are one tap away rather
  /// than behind a search of a hundred. An id that no longer scans is simply
  /// not drawn — the catalog decides what exists, this only remembers an
  /// order.
  Future<String?> loadRecentPlugins() => _store.getString(recentPluginsKey);

  /// Saves the recent-plugin ids as a newline-separated list.
  Future<void> saveRecentPlugins(String encoded) =>
      _store.setString(recentPluginsKey, encoded);

  static const String _refreshHzKey = 'ui.refresh_hz';

  /// Loads the UI snapshot-poll rate in Hz. Defaults to `60` when unset.
  Future<int> loadRefreshHz() async => await _store.getInt(_refreshHzKey) ?? 60;

  /// Saves the UI snapshot-poll rate in [hz].
  Future<void> saveRefreshHz(int hz) => _store.setInt(_refreshHzKey, hz);

  static const String _quantizeKey = 'looper.quantize';

  static const String _recDubKey = 'looper.rec_dub';

  /// Whether a record press finalizing a recording continues into overdub
  /// (rec/dub) instead of playback. Defaults to `false`.
  Future<bool> loadRecDub() async => await _store.getBool(_recDubKey) ?? false;

  /// Saves the rec/dub second-press mode.
  Future<void> saveRecDub({required bool value}) =>
      _store.setBool(_recDubKey, value: value);

  static const String _autoLoopDetectionKey = 'looper.auto_loop_detection';

  /// Whether a first loop stopped a little early or late is trimmed to its
  /// beat (SEG-226). Defaults to `true`.
  Future<bool> loadAutoLoopDetection() async =>
      await _store.getBool(_autoLoopDetectionKey) ?? true;

  /// Saves Auto loop detection.
  Future<void> saveAutoLoopDetection({required bool value}) =>
      _store.setBool(_autoLoopDetectionKey, value: value);

  static const String _rhythmTracksKey = 'looper.rhythm_tracks';

  /// Band's rhythm tracks (SEG-203), bit n for track n. Defaults to track 1.
  Future<int> loadRhythmTracks() async =>
      await _store.getInt(_rhythmTracksKey) ?? 1;

  /// Saves Band's rhythm tracks as a [mask].
  Future<void> saveRhythmTracks(int mask) =>
      _store.setInt(_rhythmTracksKey, mask);

  static const String _autoRecordKey = 'looper.auto_record';

  // ---- tempo grid (A1) + click/count-in (A2) ----
  //
  // Timing checkpoints preserve missing keys; the application decodes their
  // tempo-free/grid-off defaults.

  static const String _tempoBpmKey = 'tempo.bpm';

  /// Loads the saved tempo in beats per minute. Defaults to `0` (never set)
  /// when unset.
  Future<double> loadTempoBpm() async =>
      await _store.getDouble(_tempoBpmKey) ?? 0;

  /// Saves the tempo in beats per minute.
  Future<void> saveTempoBpm(double bpm) => _store.setDouble(_tempoBpmKey, bpm);

  static const String _timeSignatureNumKey = 'tempo.ts_num';
  static const String _timeSignatureDenKey = 'tempo.ts_den';

  /// Loads the saved time signature as `(num, den)`. Defaults to `(4, 4)`
  /// when unset.
  Future<(int num, int den)> loadTimeSignature() async => (
    await _store.getInt(_timeSignatureNumKey) ?? 4,
    await _store.getInt(_timeSignatureDenKey) ?? 4,
  );

  /// Saves the time signature.
  Future<void> saveTimeSignature(int num, int den) async {
    await _store.setAll({_timeSignatureNumKey: num, _timeSignatureDenKey: den});
  }

  static const String _quantizeDivKey = 'tempo.quantize_div';

  static const String _clickModeKey = 'tempo.click_mode';

  /// Reads the exact saved native enum, preserving absence and invalid data.
  Future<int?> readClickModeCheckpoint() async {
    await _serializedWrite;
    final value = await _store.getInt(_clickModeKey);
    if (value != null && (value < 0 || value > 3)) {
      throw FormatException('Invalid Hear click setting', value);
    }
    return value;
  }

  /// Writes and verifies a native mode, or restores the exact absent scalar.
  Future<void> restoreClickModeCheckpoint(int? code) {
    if (code != null && (code < 0 || code > 3)) {
      throw const FormatException('Invalid Hear click setting');
    }
    return _serialize(() async {
      await _writeIntScalar(
        _clickModeKey,
        code,
        'Hear click checkpoint was not restored',
      );
    });
  }

  static const String _clickOutputMaskKey = 'tempo.click_output_mask';

  /// Loads the click output routing bitmask. Defaults to `0` (no outputs)
  /// when unset.
  Future<int> loadClickOutputMask() async =>
      await _store.getInt(_clickOutputMaskKey) ?? 0;

  /// Saves the click output routing bitmask.
  Future<void> saveClickOutputMask(int mask) =>
      _store.setInt(_clickOutputMaskKey, mask);

  static const String _clickVolumeKey = 'tempo.click_volume';

  /// Reads the exact Click scalar, preserving absence for rollback.
  Future<double?> readClickVolumeCheckpoint() async {
    await _serializedWrite;
    return await _store.getDouble(_clickVolumeKey);
  }

  /// Writes and verifies the exact scalar, including an absent preference.
  Future<void> restoreClickVolumeCheckpoint(double? checkpoint) =>
      _serialize(() async {
        await _writeDoubleScalar(
          _clickVolumeKey,
          checkpoint,
          'Click volume checkpoint was not restored',
        );
      });

  static const String _clickPanKey = 'tempo.click_pan';

  /// Reads the exact click pan scalar (#1200), preserving absence.
  Future<double?> readClickPanCheckpoint() async {
    await _serializedWrite;
    return await _store.getDouble(_clickPanKey);
  }

  /// Writes and verifies the exact click pan, including an absent one.
  Future<void> restoreClickPanCheckpoint(double? checkpoint) =>
      _serialize(() async {
        await _writeDoubleScalar(
          _clickPanKey,
          checkpoint,
          'Click pan checkpoint was not restored',
        );
      });

  static const String _backingMixKey = 'backing.mix';

  /// Exact stored bytes or absence of the backing's level, pan, outputs and
  /// End (#1200), ordered after preceding settings writes. The application
  /// owns the record's shape.
  Future<String?> readBackingMixCheckpoint() =>
      _serialize(() => _store.getString(_backingMixKey));

  /// Restores exact bytes or absence and verifies them.
  Future<void> restoreBackingMixCheckpoint(String? record) =>
      _serialize(() async {
        if (record == null) {
          await _store.remove(_backingMixKey);
        } else {
          await _store.setString(_backingMixKey, record);
        }
        if (await _store.getString(_backingMixKey) != record) {
          throw StateError('Backing mix persistence was not confirmed');
        }
      });

  static const String _countInBarsKey = 'tempo.count_in_bars';

  /// Reads both exact scalar memberships under the shared storage barrier.
  /// Absence is left undecoded; the application owns its default choice.
  Future<({int? countInBars, bool? soundStart})> readRecordStartCheckpoint() =>
      _serialize(_readRecordStartCheckpoint);

  Future<({int? countInBars, bool? soundStart})>
  _readRecordStartCheckpoint() async {
    final bars = await _store.getInt(_countInBarsKey);
    final sound = await _store.getBool(_autoRecordKey);
    _validateRecordStart(bars, sound);
    return (countInBars: bars, soundStart: sound);
  }

  void _validateRecordStart(int? bars, bool? sound) {
    if (bars != null && !const [0, 1, 2, 4].contains(bars) ||
        bars != null && bars > 0 && sound == true) {
      throw const FormatException('Invalid recording-start pair');
    }
  }

  /// Saves and verifies the complete ordinary recording-start choice.
  Future<void> saveRecordStartSettings({
    required int countInBars,
    required bool soundStart,
  }) => restoreRecordStartCheckpoint((
    countInBars: countInBars,
    soundStart: soundStart,
  ));

  /// Restores both scalars, including their exact independent absence.
  Future<void> restoreRecordStartCheckpoint(
    ({int? countInBars, bool? soundStart}) checkpoint,
  ) {
    _validateRecordStart(checkpoint.countInBars, checkpoint.soundStart);
    return _serialize(() async {
      final bars = checkpoint.countInBars;
      final sound = checkpoint.soundStart;
      if (bars == null) {
        await _store.remove(_countInBarsKey);
      } else {
        await _store.setInt(_countInBarsKey, bars);
      }
      if (sound == null) {
        await _store.remove(_autoRecordKey);
      } else {
        await _store.setBool(_autoRecordKey, value: sound);
      }
      if (await _readRecordStartCheckpoint() != checkpoint) {
        throw StateError('Recording-start checkpoint was not restored');
      }
    });
  }

  // ---- looper mode (B2a, D4) ----

  static const String _looperModeKey = 'looper.mode';

  /// Loads the five-mode axis as the native `le_looper_mode` enum code (see
  /// `LooperMode.code` / `LooperMode.fromCode`). Defaults to `0`
  /// (`LooperMode.multi`) when unset — the int-code convention matches this
  /// enum's siblings ([readRecordTimingCheckpoint] /
  /// [readClickModeCheckpoint]).
  Future<int> loadLooperMode() async => await readLooperModeCheckpoint() ?? 0;

  /// Saves the looper mode as its enum [code].
  Future<void> saveLooperMode(int code) => restoreLooperModeCheckpoint(code);

  // ---- track length presets (A6, D17) ----

  String _trackLengthPresetKey(int channel) => 'tempo.length_preset.$channel';
  static const String _defaultLengthPresetKey = 'looper.default_length_bars';

  String _recordLengthKey(int? channel) {
    if (channel != null && (channel < 0 || channel >= 8)) {
      throw ArgumentError.value(channel, 'channel');
    }
    return channel == null
        ? _defaultLengthPresetKey
        : _trackLengthPresetKey(channel);
  }

  /// Reads exact membership and refuses malformed saved bars without repair.
  Future<int?> readRecordLengthCheckpoint({required int? channel}) async {
    final key = _recordLengthKey(channel);
    await _serializedWrite;
    final value = await _store.getInt(key);
    if (value != null && (value < 0 || value > 64)) {
      throw const FormatException('Invalid Record length');
    }
    return value;
  }

  /// Writes and verifies one scalar, preserving absence versus explicit Auto.
  Future<void> restoreRecordLengthCheckpoint({
    required int? channel,
    required int? bars,
  }) {
    final key = _recordLengthKey(channel);
    if (bars != null && (bars < 0 || bars > 64)) {
      throw ArgumentError.value(bars, 'bars');
    }
    return _serialize(() async {
      await _writeIntScalar(
        key,
        bars,
        'Record length scalar was not confirmed',
      );
    });
  }

  /// Reads the exact saved mode, refusing an unknown enum code.
  Future<int?> readLooperModeCheckpoint() async {
    await _serializedWrite;
    final value = await _store.getInt(_looperModeKey);
    if (value != null && (value < 0 || value > 4)) {
      throw const FormatException('Invalid loop mode');
    }
    return value;
  }

  /// Restores and verifies the exact saved mode, including absence.
  Future<void> restoreLooperModeCheckpoint(int? mode) {
    if (mode != null && (mode < 0 || mode > 4)) {
      throw ArgumentError.value(mode, 'mode');
    }
    return _serialize(() async {
      await _writeIntScalar(
        _looperModeKey,
        mode,
        'Loop mode scalar was not confirmed',
      );
    });
  }

  /// Reads a track override; null inherits and zero is explicit Auto.
  Future<int?> loadTrackLengthPreset(int channel) =>
      readRecordLengthCheckpoint(channel: channel);

  /// Writes a verified track override or removes it to inherit.
  Future<void> saveTrackLengthPreset(int channel, int? bars) =>
      restoreRecordLengthCheckpoint(channel: channel, bars: bars);

  /// Reads the default preset, using Auto only when absent.
  Future<int> loadDefaultLengthPreset() async =>
      await readRecordLengthCheckpoint(channel: null) ?? 0;

  /// Writes and verifies the default preset.
  Future<void> saveDefaultLengthPreset(int bars) =>
      restoreRecordLengthCheckpoint(channel: null, bars: bars);

  // Legacy single-route monitor keys (one route per input). No longer written
  // by the live app; read once by the v2 lane migration and then cleared. The
  // v1 courtesy migration still writes monitor_input.N (global flag →
  // per-input) before v2 converts it to lanes.
  String _monitorInputKey(int input) => 'monitor_input.$input';
  String _monitorInputDryKey(int input) => 'monitor_input_dry.$input';
  String _monitorInputVolKey(int input) => 'monitor_input_vol.$input';
  String _monitorInputFxKey(int input) => 'monitor_input_fx.$input';

  // Per-input single-chain monitor keys (the model the live app uses after the
  // v3 fold). The enable flag is shared with the prior model.
  String _monitorInputModeKey(int input) => 'monitor_input_mode.$input';
  String _monitorOutKey(int input) => 'monitor_out.$input';
  String _monitorMuteKey(int input) => 'monitor_mute.$input';
  String _monitorFxKey(int input) => 'monitor_fx.$input';

  // Per-(input, lane) monitor keys — the prior multi-lane model. No longer
  // written by the live app; read once by the v3 single-chain fold and then
  // cleared.
  String _monitorLaneCountKey(int input) => 'monitor_lane_count.$input';
  String _monitorLaneOutKey(int input, int lane) =>
      'monitor_lane_out.$input.$lane';
  String _monitorLaneVolKey(int input, int lane) =>
      'monitor_lane_vol.$input.$lane';
  String _monitorLaneMuteKey(int input, int lane) =>
      'monitor_lane_mute.$input.$lane';
  String _monitorLaneFxKey(int input, int lane) =>
      'monitor_lane_fx.$input.$lane';

  // Structural output gate. Keyed per DEVICE and socket, like [_inputNameKey]
  // and [_latencyKey]: the flag is a fact about a physical socket, and sockets
  // belong to devices — Out 3/4 disabled as one interface's phones pair must
  // not silence another interface whose Out 3/4 feed the PA. Absence of a key
  // means ENABLED (default-on); only explicitly-disabled outputs are written,
  // so no fixed bound is needed and the set is self-cleaning when devices
  // change.
  String _outputEnabledKey(String device, int output) =>
      'output_enabled.$device.$output';

  // The pre-device-keyed shape (#569). Never written any more; read once by
  // [loadOutputEnabled]'s adoption migration and then removed.
  String _legacyOutputEnabledKey(int output) => 'output_enabled.$output';

  /// Loads hardware [input]'s LEGACY single-route monitor routing as
  /// `(enabled, outputMask)`, or `null` if it was never saved. Read only by the
  /// v1 courtesy migration and the v2 lane migration; the live app reads the
  /// per-(input, lane) keys.
  ///
  /// Packed into one int: a negative value means disabled; a non-negative value
  /// is the output bitmask of an enabled monitor.
  Future<(bool enabled, int outputMask)?> loadMonitorInput(int input) async {
    final value = await _store.getInt(_monitorInputKey(input));
    if (value == null) return null;
    return value < 0 ? (false, 0x3) : (true, value);
  }

  /// Saves hardware [input]'s legacy single-route monitor routing. Written only
  /// by the v1 courtesy migration (global flag → per-input); the v2 migration
  /// then converts it to lanes.
  Future<void> saveMonitorInput(
    int input, {
    required bool enabled,
    required int outputMask,
  }) => _store.setInt(_monitorInputKey(input), enabled ? outputMask : -1);

  /// Loads hardware [input]'s legacy monitor dry-send output bitmask
  /// (`0` = off). Read only by the v2 lane migration.
  Future<int> loadMonitorInputDry(int input) async =>
      await _store.getInt(_monitorInputDryKey(input)) ?? 0;

  /// Loads hardware [input]'s legacy monitor output gain (`0..LE_MAX_GAIN`,
  /// 2.0, +6.02 dB headroom above unity), or `null` if it was never saved.
  /// Read only by the v2 lane migration.
  Future<double?> loadMonitorInputVolume(int input) =>
      _store.getDouble(_monitorInputVolKey(input));

  /// Loads hardware [input]'s legacy monitor effect chain as an opaque encoded
  /// string (see `encodeTrackEffects`), or `null`. Read only by the v2 lane
  /// migration.
  Future<String?> loadMonitorInputEffects(int input) =>
      _store.getString(_monitorInputFxKey(input));

  /// Clears hardware [input]'s legacy single-route monitor keys once the v2
  /// lane migration has converted them to lane keys.
  Future<void> clearLegacyMonitorInput(int input) => _store.setAll({
    _monitorInputKey(input): null,
    _monitorInputDryKey(input): null,
    _monitorInputVolKey(input): null,
    _monitorInputFxKey(input): null,
  });

  /// Loads hardware [input]'s monitor mode name, or `null` if never saved.
  ///
  /// Stored as the enum's name rather than an index so the on-disk value stays
  /// readable and survives any reordering of the enum. The caller maps an
  /// absent or unrecognised value to `off`, which is the model's default
  /// anyway — the same answer the old boolean key gave when it was missing.
  Future<String?> loadMonitorInputMode(int input) =>
      _store.getString(_monitorInputModeKey(input));

  /// Saves hardware [input]'s monitor mode (the input-level gate).
  Future<void> saveMonitorInputMode(int input, {required String mode}) =>
      _store.setString(_monitorInputModeKey(input), mode);

  // ---- single-chain monitor (the live model after the v3 fold) ----

  /// Loads hardware [input]'s monitor output bitmask, or `null` if never saved
  /// (the caller defaults to full stereo `0x3`).
  Future<int?> loadMonitorOutput(int input) =>
      _store.getInt(_monitorOutKey(input));

  /// Saves hardware [input]'s monitor output bitmask.
  Future<void> saveMonitorOutput(int input, int mask) =>
      _store.setInt(_monitorOutKey(input), mask);

  /// Loads hardware [input]'s monitor output gain (silence to unity), or `null`
  /// if never saved (the caller defaults to unity `1.0`).
  Future<double?> loadMonitorVolume(int input) async {
    await _serializedWrite;
    return (await _readMixSettings()).monitorLevels[input];
  }

  /// Saves hardware [input]'s monitor output gain (silence to unity).
  Future<void> saveMonitorVolume(int input, double volume) =>
      _serialize(() async {
        _validateMonitorLevels({input: volume});
        final saved = await _readMixSettings();
        if (volume == 1) {
          saved.monitorLevels.remove(input);
        } else {
          saved.monitorLevels[input] = volume;
        }
        await _writeMixSettings(saved);
      });

  /// Loads hardware [input]'s monitor mute flag, or `null` if never saved.
  Future<bool?> loadMonitorMute(int input) =>
      _store.getBool(_monitorMuteKey(input));

  /// Saves hardware [input]'s monitor mute flag.
  Future<void> saveMonitorMute(int input, {required bool muted}) =>
      _store.setBool(_monitorMuteKey(input), value: muted);

  /// Loads hardware [input]'s monitor effect chain as an opaque encoded string
  /// (see `encodeTrackEffects`), or `null` if none is saved.
  Future<String?> loadMonitorEffects(int input) =>
      _store.getString(_monitorFxKey(input));

  /// Saves hardware [input]'s [encoded] monitor effect chain.
  Future<void> saveMonitorEffects(int input, String encoded) =>
      _store.setString(_monitorFxKey(input), encoded);

  /// Forgets [input]'s saved live monitor: its mode, outputs, mute and
  /// effect chain, so a restore finds nothing saved for it. The level is the
  /// mix settings' and is not touched here.
  Future<void> clearMonitor(int input) => _store.setAll({
    _monitorInputModeKey(input): null,
    _monitorOutKey(input): null,
    _monitorMuteKey(input): null,
    _monitorFxKey(input): null,
  });

  // ---- the setup saved under a name every interface had ----

  /// The name miniaudio gave every interface chosen on ALSA until SEG-316,
  /// so whatever was set up for one was saved for all of them.
  static const _sharedInterface = 'Playback Device';

  /// In [_mixSettingsKey]: an interface took over the shared setup.
  static const _sharedTakenKey = 'sharedSetupTaken';

  /// How many inputs, and outputs, a setup can name.
  static const _maxPorts = 32;

  /// Gives [device], the first interface to open under its own name, what was
  /// saved under [_sharedInterface]: input trims, pans and pairs, output
  /// settings, outputs switched off, and the inputs' and outputs' names. All
  /// in one write, in place of anything older [device] had. Not the record
  /// offset, which is measured again; an interface that cannot measure it
  /// reads the old one ([loadSharedLatencyOffsetFrames]).
  ///
  /// The mix says itself that this is done, so putting an earlier mix back
  /// also puts this back. The old values stay: an update that is rolled back
  /// reads them, and without them an output turned down would play at full
  /// level. A mix saved by that older version does not say it is done, so the
  /// next update takes over what was changed there.
  Future<void> _adoptSharedSetup(String device) async {
    if (const {
      '',
      _sharedInterface,
      'Default Playback Device',
    }.contains(device)) {
      return;
    }
    // Nothing writes under the shared name any more, so this first look needs
    // no turn in the write queue. Mostly there is nothing to take.
    if ((await _sharedSetupFor(device)).isEmpty) return;
    await _serialize(() async {
      final values = await _sharedSetupFor(device);
      if (values.isNotEmpty) await _store.setAll(values);
    });
  }

  /// What to write for [device] to take over the shared setup; empty when it
  /// was taken over, there is none, or the mix is damaged. That last one is
  /// [loadMixSettings]'s to say.
  Future<Map<String, Object>> _sharedSetupFor(String device) async {
    final Object? mix;
    try {
      mix = jsonDecode(await _store.getString(_mixSettingsKey) ?? '{}');
    } on FormatException {
      return const {};
    }
    if (mix is! Map<String, dynamic> || mix[_sharedTakenKey] == true) {
      return const {};
    }
    var found = false;
    for (final kind in const ['inputSetups', 'outputSetups']) {
      if (mix[kind] case final Map<String, dynamic> setups) {
        if (setups[_sharedInterface] case final Object setup) {
          setups[device] = setup;
          found = true;
        }
      }
    }
    final ports = <String, Object>{};
    for (var port = 0; port < _maxPorts; port++) {
      for (final keyFor in [_inputNameKey, _outputNameKey]) {
        if (await _store.getString(keyFor(_sharedInterface, port))
            case final name?) {
          ports[keyFor(device, port)] = name;
        }
      }
      if (await _store.getBool(_outputEnabledKey(_sharedInterface, port))
          case final enabled?) {
        ports[_outputEnabledKey(device, port)] = enabled;
      }
    }
    if (!found && ports.isEmpty) return const {};
    mix[_sharedTakenKey] = true;
    return {...ports, _mixSettingsKey: jsonEncode(mix)};
  }

  // ---- structural output gate ----

  /// Loads hardware [output]'s gate flag on [device]. `null` means the key was
  /// never written, which (default-on) the caller reads as ENABLED; `false` is
  /// the only value ever stored (an explicitly-disabled output).
  ///
  /// A value stored under the legacy global key (`output_enabled.N`, pre
  /// device keying) is adopted by the first device that reads it: written
  /// under that device's key and removed. One-way and once — the global flag
  /// described whichever rig was patched when it was written, and the device
  /// in front of the player when the migration runs is the best owner it has.
  /// Any other interface starts default-on, which is the per-device point.
  Future<bool?> loadOutputEnabled({
    required String device,
    required int output,
  }) async {
    await _adoptSharedSetup(device);
    final stored = await _store.getBool(_outputEnabledKey(device, output));
    if (stored != null) return stored;
    final legacy = await _store.getBool(_legacyOutputEnabledKey(output));
    if (legacy == null) return null;
    await _store.setAll({
      _outputEnabledKey(device, output): legacy,
      _legacyOutputEnabledKey(output): null,
    });
    return legacy;
  }

  /// Persists hardware [output]'s gate on [device]. Default-on: an enabled
  /// output REMOVES the key (so absence == enabled and the set self-cleans);
  /// a disabled output writes `false`.
  Future<void> saveOutputEnabled({
    required String device,
    required int output,
    required bool enabled,
  }) async {
    if (enabled) {
      await _store.remove(_outputEnabledKey(device, output));
    } else {
      await _store.setBool(_outputEnabledKey(device, output), value: false);
    }
  }

  // ---- prior multi-lane monitor keys ----
  //
  // Written only by the v2 single-route → lanes migration (a cold-upgrade
  // stepping stone) and read once by the v3 single-chain fold, which then
  // clears them. The live app never touches these.

  /// Loads hardware [input]'s prior active monitor lane count, or `null`.
  Future<int?> loadMonitorLaneCount(int input) =>
      _store.getInt(_monitorLaneCountKey(input));

  /// Saves hardware [input]'s prior active monitor lane count (v2 migration).
  Future<void> saveMonitorLaneCount(int input, int count) =>
      _store.setInt(_monitorLaneCountKey(input), count);

  /// Loads monitor [input]'s prior lane [lane] output bitmask, or `null`.
  Future<int?> loadMonitorLaneOutput(int input, int lane) =>
      _store.getInt(_monitorLaneOutKey(input, lane));

  /// Saves monitor [input]'s prior lane [lane] output bitmask (v2 migration).
  Future<void> saveMonitorLaneOutput(int input, int lane, int mask) =>
      _store.setInt(_monitorLaneOutKey(input, lane), mask);

  /// Loads monitor [input]'s prior lane [lane] output gain, or `null`.
  Future<double?> loadMonitorLaneVolume(int input, int lane) =>
      _store.getDouble(_monitorLaneVolKey(input, lane));

  /// Saves monitor [input]'s prior lane [lane] output gain (v2 migration).
  Future<void> saveMonitorLaneVolume(int input, int lane, double volume) =>
      _store.setDouble(_monitorLaneVolKey(input, lane), volume);

  /// Loads monitor [input]'s prior lane [lane] mute flag, or `null`.
  Future<bool?> loadMonitorLaneMute(int input, int lane) =>
      _store.getBool(_monitorLaneMuteKey(input, lane));

  /// Loads monitor [input]'s prior lane [lane] effect chain (encoded), or
  /// `null`.
  Future<String?> loadMonitorLaneEffects(int input, int lane) =>
      _store.getString(_monitorLaneFxKey(input, lane));

  /// Saves monitor [input]'s lane [lane] [encoded] effect chain (v2 migration).
  Future<void> saveMonitorLaneEffects(int input, int lane, String encoded) =>
      _store.setString(_monitorLaneFxKey(input, lane), encoded);

  /// Clears hardware [input]'s prior multi-lane monitor keys for lanes
  /// `[0, laneCount)` (count + per-lane out/vol/mute/fx) once the v3 fold has
  /// converted them, so a later restore cannot resurrect multi-lane state.
  Future<void> clearMonitorLaneKeys(int input, int laneCount) => _store.setAll({
    _monitorLaneCountKey(input): null,
    for (var lane = 0; lane < laneCount; lane++) ...{
      _monitorLaneOutKey(input, lane): null,
      _monitorLaneVolKey(input, lane): null,
      _monitorLaneMuteKey(input, lane): null,
      _monitorLaneFxKey(input, lane): null,
    },
  });

  /// Keyed per SERIAL, the same shape [saveInputName] and
  /// [saveLatencyOffsetFrames] use. The name is a name for *this box*, and a
  /// profile carried to a second console would otherwise arrive claiming to
  /// be the first one.
  String _consoleNameKey(String serial) => 'console_name.$serial';

  /// Loads the name given to the console with [serial], or `null` when it
  /// still answers to the name the appliance shipped with.
  Future<String?> loadConsoleName(String serial) =>
      _store.getString(_consoleNameKey(serial));

  /// Saves the given [name] for the console with [serial].
  Future<void> saveConsoleName(String serial, String name) =>
      _store.save({_consoleNameKey(serial): name});

  /// Forgets the given name, handing the box back the one it shipped with.
  Future<void> clearConsoleName(String serial) =>
      _store.save({_consoleNameKey(serial): null});

  static const String _mixSettingsKey = 'mix_settings';

  /// Reads the exact durable mix value before a coordinated edit.
  Future<String?> readMixSettingsCheckpoint() async {
    await _serializedWrite;
    return await _store.getString(_mixSettingsKey);
  }

  /// Restores an exact previously read durable mix value in one operation.
  Future<void> restoreMixSettingsCheckpoint(String? checkpoint) => _serialize(
    () => checkpoint == null
        ? _store.remove(_mixSettingsKey)
        : _store.setString(_mixSettingsKey, checkpoint),
  );

  Future<_SavedMixSettings> _readMixSettings() async {
    final raw = await _store.getString(_mixSettingsKey);
    if (raw == null) return _SavedMixSettings();
    final json = jsonDecode(raw) as Map<String, dynamic>;
    Map<int, double> values(Object? source) => {
      for (final entry in (source as Map<String, dynamic>? ?? const {}).entries)
        int.parse(entry.key): (entry.value as num).toDouble(),
    };
    final levels = <(int, int), double>{};
    for (final entry
        in (json['levels'] as Map<String, dynamic>? ?? const {}).entries) {
      final address = entry.key.split('.');
      if (address.length != 2) throw const FormatException('bad mixer lane');
      levels[(int.parse(address[0]), int.parse(address[1]))] =
          (entry.value as num).toDouble();
    }
    Map<(int, int), int> laneValues(Object? source) {
      final result = <(int, int), int>{};
      for (final entry
          in (source as Map<String, dynamic>? ?? const {}).entries) {
        final address = entry.key.split('.');
        if (address.length != 2 || entry.value is! int) {
          throw const FormatException('bad routing lane');
        }
        result[(int.parse(address[0]), int.parse(address[1]))] =
            entry.value as int;
      }
      return result;
    }

    final devices = <String, StoredInputSetup>{};
    for (final entry
        in (json['inputSetups'] as Map<String, dynamic>? ?? const {}).entries) {
      final setup = entry.value as Map<String, dynamic>;
      devices[entry.key] = (
        trimDb: values(setup['trimDb']),
        pan: values(setup['pan']),
        pairs: values(setup['pairs']),
      );
    }
    final outputs = <String, StoredOutputSetup>{};
    for (final entry
        in (json['outputSetups'] as Map<String, dynamic>? ?? const {})
            .entries) {
      final setup = entry.value as Map<String, dynamic>;
      Map<int, bool> flags(Object? source) => {
        for (final e in (source as Map<String, dynamic>? ?? const {}).entries)
          int.parse(e.key): e.value as bool,
      };
      outputs[entry.key] = (
        level: values(setup['level']),
        muted: flags(setup['muted']),
        mono: flags(setup['mono']),
        balance: values(setup['balance']),
      );
    }
    // Live-input gain was 0–2 before it narrowed to 0–1. A finite stored gain
    // in (1, 2] reads as unity (owner decision, 2026-10-05) instead of making
    // the whole mix unreadable; anything else malformed still fails closed.
    bool legacy(double gain) => gain.isFinite && gain > 1 && gain <= 2;
    final stored = values(json['monitorLevels']);
    final legacyMonitorGain = stored.values.any(legacy);
    final monitors = {
      for (final entry in stored.entries)
        entry.key: legacy(entry.value) ? 1.0 : entry.value,
    };
    if (!_validMonitorLevels(monitors)) {
      throw const FormatException('invalid saved monitor levels');
    }
    return _SavedMixSettings(
      legacyMonitorGain: legacyMonitorGain,
      sharedSetupTaken: json[_sharedTakenKey] == true,
      trackLevels: values(json['trackLevels']),
      pans: values(json['pans']),
      levels: levels,
      monitorLevels: monitors,
      laneInputs: laneValues(json['laneInputs']),
      laneOutputs: laneValues(json['laneOutputs']),
      laneCounts: {
        for (final entry
            in (json['laneCounts'] as Map<String, dynamic>? ?? const {})
                .entries)
          int.parse(entry.key): entry.value as int,
      },
      inputSetups: devices,
      outputSetups: outputs,
    );
  }

  Future<void> _writeMixSettings(_SavedMixSettings saved) {
    Map<String, double> encoded(Map<int, double> values) => {
      for (final entry in values.entries) '${entry.key}': entry.value,
    };
    final setups = <String, Object>{};
    for (final entry in saved.inputSetups.entries) {
      final setup = entry.value;
      if (setup.trimDb.isEmpty && setup.pan.isEmpty && setup.pairs.isEmpty) {
        continue;
      }
      setups[entry.key] = {
        'trimDb': encoded(setup.trimDb),
        'pan': encoded(setup.pan),
        'pairs': encoded(setup.pairs),
      };
    }
    final outputs = <String, Object>{};
    for (final entry in saved.outputSetups.entries) {
      final setup = entry.value;
      if (setup.level.isEmpty &&
          setup.muted.isEmpty &&
          setup.mono.isEmpty &&
          setup.balance.isEmpty) {
        continue;
      }
      outputs[entry.key] = {
        'level': encoded(setup.level),
        'muted': {for (final e in setup.muted.entries) '${e.key}': e.value},
        'mono': {for (final e in setup.mono.entries) '${e.key}': e.value},
        'balance': encoded(setup.balance),
      };
    }
    if (saved.trackLevels.isEmpty &&
        saved.pans.isEmpty &&
        saved.levels.isEmpty &&
        saved.monitorLevels.isEmpty &&
        saved.laneInputs.isEmpty &&
        saved.laneOutputs.isEmpty &&
        saved.laneCounts.isEmpty &&
        setups.isEmpty &&
        outputs.isEmpty &&
        !saved.sharedSetupTaken) {
      return _store.remove(_mixSettingsKey);
    }
    return _store.setString(
      _mixSettingsKey,
      jsonEncode({
        'trackLevels': encoded(saved.trackLevels),
        'pans': encoded(saved.pans),
        'levels': {
          for (final entry in saved.levels.entries)
            '${entry.key.$1}.${entry.key.$2}': entry.value,
        },
        'monitorLevels': encoded(saved.monitorLevels),
        'laneInputs': {
          for (final e in saved.laneInputs.entries)
            '${e.key.$1}.${e.key.$2}': e.value,
        },
        'laneOutputs': {
          for (final e in saved.laneOutputs.entries)
            '${e.key.$1}.${e.key.$2}': e.value,
        },
        'laneCounts': {
          for (final e in saved.laneCounts.entries) '${e.key}': e.value,
        },
        'inputSetups': setups,
        'outputSetups': outputs,
        if (saved.sharedSetupTaken) _sharedTakenKey: true,
      }),
    );
  }

  /// Reads one consistent mix and the selected device's setup.
  Future<StoredMixSettings> loadMixSettings(String device) async {
    await _adoptSharedSetup(device);
    await _serializedWrite;
    final saved = await _readMixSettings();
    if (saved.legacyMonitorGain) {
      // Persist the repaired unity gain once, so storage stops carrying it.
      // Best effort: the repaired value is already what every reader sees,
      // and a failing store must not abort startup; a later mix write
      // repairs it.
      try {
        await _serialize(
          () async => await _writeMixSettings(await _readMixSettings()),
        );
      } on Object {
        // Retried implicitly by the next mix write.
      }
    }
    return (
      trackLevels: saved.trackLevels,
      trackPans: saved.pans,
      laneLevels: saved.levels,
      monitorLevels: saved.monitorLevels,
      laneInputs: saved.laneInputs,
      laneOutputs: saved.laneOutputs,
      laneCounts: saved.laneCounts,
      inputSetup: saved.inputSetups[device] ?? _emptyInputSetup(),
      outputSetup: saved.outputSetups[device] ?? _emptyOutputSetup(),
    );
  }

  /// Replaces all mix controls in one durable write, retaining other devices.
  Future<void> replaceMixSettings({
    required String device,
    required StoredMixSettings mix,
  }) {
    final detached = (
      trackLevels: Map<int, double>.of(mix.trackLevels),
      trackPans: Map<int, double>.of(mix.trackPans),
      laneLevels: Map<(int, int), double>.of(mix.laneLevels),
      monitorLevels: Map<int, double>.of(mix.monitorLevels),
      laneInputs: Map<(int, int), int>.of(mix.laneInputs),
      laneOutputs: Map<(int, int), int>.of(mix.laneOutputs),
      laneCounts: Map<int, int>.of(mix.laneCounts),
      inputSetup: (
        trimDb: Map<int, double>.of(mix.inputSetup.trimDb),
        pan: Map<int, double>.of(mix.inputSetup.pan),
        pairs: Map<int, double>.of(mix.inputSetup.pairs),
      ),
      outputSetup: (
        level: Map<int, double>.of(mix.outputSetup.level),
        muted: Map<int, bool>.of(mix.outputSetup.muted),
        mono: Map<int, bool>.of(mix.outputSetup.mono),
        balance: Map<int, double>.of(mix.outputSetup.balance),
      ),
    );
    return _serialize(() async {
      _validateMixerSettings(
        detached.trackLevels,
        detached.trackPans,
        detached.laneLevels,
      );
      _validateMonitorLevels(detached.monitorLevels);
      _validateRouting(
        detached.laneInputs,
        detached.laneOutputs,
        detached.laneCounts,
      );
      _validateInputSetup(detached.inputSetup);
      _validateOutputSetup(detached.outputSetup);
      final saved = await _readMixSettings();
      saved.trackLevels
        ..clear()
        ..addAll(detached.trackLevels);
      saved.pans
        ..clear()
        ..addAll(detached.trackPans);
      saved.levels
        ..clear()
        ..addAll(detached.laneLevels);
      saved.monitorLevels
        ..clear()
        ..addAll(detached.monitorLevels);
      saved.laneInputs
        ..clear()
        ..addAll(detached.laneInputs);
      saved.laneOutputs
        ..clear()
        ..addAll(detached.laneOutputs);
      saved.laneCounts
        ..clear()
        ..addAll(detached.laneCounts);
      saved.inputSetups[device] = detached.inputSetup;
      saved.outputSetups[device] = detached.outputSetup;
      await _writeMixSettings(saved);
    });
  }

  void _validateMixerSettings(
    Map<int, double> trackLevels,
    Map<int, double> pans,
    Map<(int, int), double> levels,
  ) {
    if (trackLevels.entries.any(
          (e) =>
              e.key < 0 ||
              e.key >= 8 ||
              !e.value.isFinite ||
              e.value < 0 ||
              e.value > 2,
        ) ||
        pans.entries.any(
          (e) =>
              e.key < 0 ||
              e.key >= 8 ||
              !e.value.isFinite ||
              e.value < -1 ||
              e.value > 1,
        ) ||
        levels.entries.any(
          (e) =>
              e.key.$1 < 0 ||
              e.key.$1 >= 8 ||
              e.key.$2 < 0 ||
              e.key.$2 >= 8 ||
              !e.value.isFinite ||
              e.value < 0 ||
              e.value > 2,
        )) {
      throw ArgumentError('invalid mixer settings');
    }
  }

  /// Device channels: trim and stereo pairs key these (the engine's
  /// `LE_MAX_CHANNELS`).
  static const int _channelCount = 32;

  /// Every source a route, a live level or a pan can name: the device
  /// channels, then the eight instrument slots (#1197, the engine's
  /// `LE_MAX_SOURCES`).
  static const int _sourceCount = 40;

  bool _validMonitorLevels(Map<int, double> levels) => levels.entries.every(
    (e) =>
        e.key >= 0 &&
        e.key < _sourceCount &&
        e.value.isFinite &&
        e.value >= 0 &&
        e.value <= 1,
  );

  void _validateMonitorLevels(Map<int, double> levels) {
    if (!_validMonitorLevels(levels)) {
      throw ArgumentError('invalid monitor levels');
    }
  }

  void _validateRouting(
    Map<(int, int), int> inputs,
    Map<(int, int), int> outputs,
    Map<int, int> counts,
  ) {
    bool lane((int, int) key) =>
        key.$1 >= 0 && key.$1 < 8 && key.$2 >= 0 && key.$2 < 8;
    if (inputs.entries.any(
          (e) => !lane(e.key) || e.value < -1 || e.value >= _sourceCount,
        ) ||
        outputs.entries.any(
          (e) => !lane(e.key) || e.value < 0 || e.value > 0xffffffff,
        ) ||
        counts.entries.any(
          (e) => e.key < 0 || e.key >= 8 || e.value < 1 || e.value > 8,
        )) {
      throw ArgumentError('invalid routing settings');
    }
  }

  void _validateInputSetup(StoredInputSetup setup) {
    bool inRange(
      Map<int, double> values,
      double min,
      double max, {
      int keys = _channelCount,
    }) => values.entries.every(
      (e) =>
          e.key >= 0 &&
          e.key < keys &&
          e.value.isFinite &&
          e.value >= min &&
          e.value <= max,
    );
    if (!inRange(setup.trimDb, -24, 12) ||
        !inRange(setup.pan, -1, 1, keys: _sourceCount) ||
        !inRange(setup.pairs, -1, 1) ||
        setup.pairs.keys.any((input) => input.isOdd || input >= 31)) {
      throw ArgumentError('invalid input setup');
    }
  }

  void _validateOutputSetup(StoredOutputSetup setup) {
    bool inRange(Map<int, double> values, double min, double max) =>
        values.entries.every(
          (e) =>
              e.key >= 0 &&
              e.key < 16 &&
              e.value.isFinite &&
              e.value >= min &&
              e.value <= max,
        );
    bool flags(Map<int, bool> values) =>
        values.entries.every((e) => e.key >= 0 && e.key < 16 && e.value);
    if (!inRange(setup.level, 0, 1) ||
        !inRange(setup.balance, -1, 1) ||
        !flags(setup.muted) ||
        !flags(setup.mono)) {
      throw ArgumentError('invalid output setup');
    }
  }

  static const _trackNamesKey = 'track_names';

  /// Loads the names of the tracks on the stage, by channel, or `null` when
  /// none were written yet: the names are then [loadConsoleTrackNames].
  Future<Map<int, String>?> loadTrackNames() async {
    final raw = await _store.getString(_trackNamesKey);
    if (raw == null) return null;
    try {
      return {
        for (final MapEntry(:key, :value)
            in (jsonDecode(raw) as Map<String, dynamic>).entries)
          int.parse(key): value as String,
      };
    } on Object {
      return null;
    }
  }

  /// Saves the names of the tracks on the stage, by channel, in one write.
  Future<void> saveTrackNames(Map<int, String> names) =>
      _store.setString(_trackNamesKey, _encodeTrackNames(names));

  /// [saveTrackNames] for a name the player gave: completes when the names are
  /// on the drive, or throws and has the old ones back.
  Future<void> saveTrackRename(Map<int, String> names) =>
      _store.save({_trackNamesKey: _encodeTrackNames(names)});

  static String _encodeTrackNames(Map<int, String> names) => jsonEncode({
    for (final MapEntry(:key, :value) in names.entries) '$key': value,
  });

  /// Loads the names the console gave its first [trackCount] tracks before a
  /// session carried its own (SEG-252). They are never written again, so a
  /// session saved before then always opens with them.
  Future<Map<int, String>> loadConsoleTrackNames(int trackCount) async {
    final names = <int, String>{};
    for (var channel = 0; channel < trackCount; channel++) {
      final name = await _store.getString('track_name.$channel');
      if (name != null && name.isNotEmpty) names[channel] = name;
    }
    return names;
  }

  /// Keyed per DEVICE and socket, the same shape [saveLatencyOffsetFrames]
  /// uses. Input 1 on a Scarlett and input 1 on the built-in pair are different
  /// jacks with different things plugged into them; one name for both would
  /// describe whichever rig was patched last.
  String _inputNameKey(String device, int input) => 'input_name.$device.$input';

  /// Loads the given name for [input] on [device], or `null` if it has none.
  Future<String?> loadInputName({
    required String device,
    required int input,
  }) async {
    await _adoptSharedSetup(device);
    return await _store.getString(_inputNameKey(device, input));
  }

  /// Saves the given [name] for [input] on [device].
  Future<void> saveInputName({
    required String device,
    required int input,
    required String name,
  }) => _store.save({_inputNameKey(device, input): name});

  /// Forgets [input]'s given name on [device], handing the socket back its
  /// ordinal.
  ///
  /// Removed rather than stored as an empty string: an input's fallback is not
  /// a name it was given, and a stored `''` would be a name the next reader has
  /// to know to ignore. A track has no equivalent — its fallback IS a name.
  Future<void> clearInputName({required String device, required int input}) =>
      _store.save({_inputNameKey(device, input): null});

  // Every control shares the single durable mix value. _serialize keeps rapid
  // read/modify/write gestures from overwriting one another.
  StoredInputSetup _emptyInputSetup() =>
      (trimDb: <int, double>{}, pan: <int, double>{}, pairs: <int, double>{});

  /// Keyed per DEVICE and DESTINATION, the pair-shaped twin of
  /// [_inputNameKey].
  ///
  /// The unit is the destination (bus `k` = hardware outputs `2k` and
  /// `2k+1`), not the jack, because that is what the player patches and names:
  /// "monitor" is a pair of sockets, not one of them. The output GATE is per
  /// jack and keeps its own key; a name and a gate are different facts about
  /// different units and sharing a key would force one of them to lie.
  String _outputNameKey(String device, int bus) => 'output_name.$device.$bus';

  /// Loads the given name for destination [bus] on [device], or `null` if it
  /// has none.
  Future<String?> loadOutputName({
    required String device,
    required int bus,
  }) async {
    await _adoptSharedSetup(device);
    return await _store.getString(_outputNameKey(device, bus));
  }

  /// Saves the given [name] for destination [bus] on [device].
  Future<void> saveOutputName({
    required String device,
    required int bus,
    required String name,
  }) => _store.save({_outputNameKey(device, bus): name});

  /// Forgets [bus]'s given name on [device], handing the destination back its
  /// jack numbers.
  Future<void> clearOutputName({required String device, required int bus}) =>
      _store.save({_outputNameKey(device, bus): null});

  StoredOutputSetup _emptyOutputSetup() => (
    level: <int, double>{},
    muted: <int, bool>{},
    mono: <int, bool>{},
    balance: <int, double>{},
  );

  Future<StoredInputSetup> _readInputSetup(String device) async =>
      (await _readMixSettings()).inputSetups[device] ?? _emptyInputSetup();

  /// Loads the first [inputCount] inputs of [device]. Pair keys must name an
  /// even lower member whose partner exists in the negotiated device.
  Future<StoredInputSetup> loadInputSetup({
    required String device,
    required int inputCount,
  }) async {
    await _adoptSharedSetup(device);
    await _serializedWrite;
    final setup = await _readInputSetup(device);
    return (
      trimDb: {
        for (final e in setup.trimDb.entries)
          if (e.key >= 0 && e.key < inputCount && e.value != 0) e.key: e.value,
      },
      pan: {
        for (final e in setup.pan.entries)
          if (e.key >= 0 && e.key < inputCount && e.value != 0)
            e.key: e.value.clamp(-1.0, 1.0),
      },
      pairs: {
        for (final e in setup.pairs.entries)
          if (e.key >= 0 && e.key.isEven && e.key + 1 < inputCount)
            e.key: e.value.clamp(-1.0, 1.0),
      },
    );
  }

  void _validateRecordTimingCheckpoint(RecordTimingCheckpoint checkpoint) {
    if ((checkpoint.division != null &&
            (checkpoint.division! < 0 || checkpoint.division! > 5)) ||
        checkpoint.trackOverrides.entries.any(
          (entry) =>
              entry.key < 0 ||
              entry.key >= 8 ||
              entry.value < 0 ||
              entry.value > 6,
        )) {
      throw const FormatException('Invalid Record timing');
    }
  }

  /// Stages all ten exact scalars before returning any usable startup intent.
  Future<RecordTimingCheckpoint> readRecordTimingCheckpoint() async {
    await _serializedWrite;
    final quantize = await _store.getBool(_quantizeKey);
    final division = await _store.getInt(_quantizeDivKey);
    final overrides = <int, int>{};
    for (var c = 0; c < 8; c++) {
      final value = await _store.getInt(_trackRecordTimingKey(c));
      if (value != null) overrides[c] = value;
    }
    final checkpoint = (
      quantize: quantize,
      division: division,
      trackOverrides: Map<int, int>.unmodifiable(overrides),
    );
    _validateRecordTimingCheckpoint(checkpoint);
    return checkpoint;
  }

  /// Restores the exact tuple, verifying changes and preserving absence.
  Future<void> restoreRecordTimingCheckpoint(
    RecordTimingCheckpoint checkpoint,
  ) {
    _validateRecordTimingCheckpoint(checkpoint);
    return _serialize(() async {
      if (await _store.getBool(_quantizeKey) != checkpoint.quantize) {
        await _writeBoolScalar(
          _quantizeKey,
          checkpoint.quantize,
          'Record timing gate was not confirmed',
        );
      }
      Future<void> write(String key, int? value) async {
        if (await _store.getInt(key) == value) return;
        await _writeIntScalar(
          key,
          value,
          'Record timing scalar was not confirmed',
        );
      }

      await write(_quantizeDivKey, checkpoint.division);
      for (var c = 0; c < 8; c++) {
        await write(_trackRecordTimingKey(c), checkpoint.trackOverrides[c]);
      }
    });
  }

  String _trackRecordTimingKey(int channel) => 'track_record_timing.$channel';

  /// The stored Record timing gate alone, so one unreadable timing key can
  /// be repaired without the others.
  Future<bool?> readRecordTimingGateCheckpoint() async {
    await _serializedWrite;
    return await _store.getBool(_quantizeKey);
  }

  /// The stored Record timing division alone; see
  /// [readRecordTimingGateCheckpoint].
  Future<int?> readRecordTimingDivisionCheckpoint() async {
    await _serializedWrite;
    final division = await _store.getInt(_quantizeDivKey);
    if (division != null && (division < 0 || division > 5)) {
      throw FormatException('Invalid Record timing division', division);
    }
    return division;
  }

  /// One track's stored Record timing override alone; see
  /// [readRecordTimingGateCheckpoint].
  Future<int?> readRecordTimingOverrideCheckpoint(int channel) async {
    await _serializedWrite;
    final timing = await _store.getInt(_trackRecordTimingKey(channel));
    if (timing != null && (timing < 0 || timing > 6)) {
      throw FormatException('Invalid Record timing override', timing);
    }
    return timing;
  }

  /// Writes and verifies the gate alone, including absence.
  Future<void> restoreRecordTimingGateCheckpoint({required bool? quantize}) =>
      _serialize(
        () => _writeBoolScalar(
          _quantizeKey,
          quantize,
          'Record timing gate was not confirmed',
        ),
      );

  /// Writes and verifies the division alone, including absence.
  Future<void> restoreRecordTimingDivisionCheckpoint(int? division) {
    if (division != null && (division < 0 || division > 5)) {
      throw FormatException('Invalid Record timing division', division);
    }
    return _serialize(
      () => _writeIntScalar(
        _quantizeDivKey,
        division,
        'Record timing scalar was not confirmed',
      ),
    );
  }

  /// Writes and verifies one track's override alone, including absence.
  Future<void> restoreRecordTimingOverrideCheckpoint({
    required int channel,
    required int? timing,
  }) {
    if (channel < 0 ||
        channel >= 8 ||
        (timing != null && (timing < 0 || timing > 6))) {
      throw FormatException('Invalid Record timing override', timing);
    }
    return _serialize(
      () => _writeIntScalar(
        _trackRecordTimingKey(channel),
        timing,
        'Record timing scalar was not confirmed',
      ),
    );
  }

  static const String _overdubDecayKey = 'looper.overdub_decay';
  String _trackOverdubDecayKey(int channel) => 'track_overdub_decay.$channel';

  String _decayKey(int? channel) {
    if (channel != null && (channel < 0 || channel >= 8)) {
      throw ArgumentError.value(channel, 'channel');
    }
    return channel == null ? _overdubDecayKey : _trackOverdubDecayKey(channel);
  }

  void _validateDecay(int? percent) {
    if (percent != null && (percent < 0 || percent > 100)) {
      throw const FormatException(
        'Decay must be an integer percent from 0 to 100',
      );
    }
  }

  /// Reads an exact nullable decay scalar; malformed values are not repaired.
  Future<int?> readDecayCheckpoint({required int? channel}) async {
    final key = _decayKey(channel);
    await _serializedWrite;
    final value = await _store.getInt(key);
    _validateDecay(value);
    return value;
  }

  /// Restores an exact scalar checkpoint, including absence and explicit zero.
  Future<void> restoreDecayCheckpoint({
    required int? channel,
    required int? percent,
  }) {
    final key = _decayKey(channel);
    _validateDecay(percent);
    return _serialize(() async {
      await _writeIntScalar(key, percent, 'Decay scalar was not confirmed');
    });
  }

  static const String _defaultOneShotKey = 'looper.default_one_shot';
  String _trackOneShotKey(int channel) => 'track_one_shot.$channel';

  String _oneShotKey(int? channel) {
    if (channel != null && (channel < 0 || channel >= 8)) {
      throw ArgumentError.value(channel, 'channel');
    }
    return channel == null ? _defaultOneShotKey : _trackOneShotKey(channel);
  }

  /// Reads an exact nullable playback scalar without repairing malformed data.
  Future<bool?> readOneShotCheckpoint({required int? channel}) async {
    final key = _oneShotKey(channel);
    await _serializedWrite;
    return await _store.getBool(key);
  }

  /// Saves/removes and verifies one exact playback scalar.
  Future<void> restoreOneShotCheckpoint({
    required int? channel,
    required bool? oneShot,
  }) {
    final key = _oneShotKey(channel);
    return _serialize(() async {
      await _writeBoolScalar(key, oneShot, 'Playback scalar was not confirmed');
    });
  }

  /// Follow tempo, Pitch (#1179 Audio & tempo) and Quantize (SEG-306): a
  /// default and eight track overrides each, one nullable scalar per address.
  /// Pitch stores whether it follows the speed (absent default: Unchanged).
  String _audioTempoKey(String name, int? channel) {
    if (channel != null && (channel < 0 || channel >= 8)) {
      throw ArgumentError.value(channel, 'channel');
    }
    return channel == null ? 'looper.default_$name' : 'track_$name.$channel';
  }

  /// Reads an exact nullable Follow tempo scalar without repairing it.
  Future<bool?> readFollowTempoCheckpoint({required int? channel}) async {
    final key = _audioTempoKey('follow_tempo', channel);
    await _serializedWrite;
    return await _store.getBool(key);
  }

  /// Saves/removes and verifies one exact Follow tempo scalar.
  Future<void> restoreFollowTempoCheckpoint({
    required int? channel,
    required bool? follow,
  }) {
    final key = _audioTempoKey('follow_tempo', channel);
    return _serialize(() async {
      await _writeBoolScalar(key, follow, 'Follow tempo was not confirmed');
    });
  }

  /// Reads an exact nullable Pitch scalar (true: follows the speed).
  Future<bool?> readPitchFollowsSpeedCheckpoint({required int? channel}) async {
    final key = _audioTempoKey('pitch_follows_speed', channel);
    await _serializedWrite;
    return await _store.getBool(key);
  }

  /// Saves/removes and verifies one exact Pitch scalar.
  Future<void> restorePitchFollowsSpeedCheckpoint({
    required int? channel,
    required bool? followsSpeed,
  }) {
    final key = _audioTempoKey('pitch_follows_speed', channel);
    return _serialize(() async {
      await _writeBoolScalar(key, followsSpeed, 'Pitch was not confirmed');
    });
  }

  /// Reads an exact nullable Quantize scalar (`LoopQuantize.code`).
  Future<int?> readLoopQuantizeCheckpoint({required int? channel}) async {
    final key = _audioTempoKey('loop_quantize', channel);
    await _serializedWrite;
    return await _store.getInt(key);
  }

  /// Saves/removes and verifies one exact Quantize scalar.
  Future<void> restoreLoopQuantizeCheckpoint({
    required int? channel,
    required int? code,
  }) {
    final key = _audioTempoKey('loop_quantize', channel);
    return _serialize(() async {
      await _writeIntScalar(key, code, 'Quantize was not confirmed');
    });
  }

  String _laneMuteKey(int channel, int lane) => 'lane_mute.$channel.$lane';
  String _laneEffectsKey(int channel, int lane) =>
      'lane_effects.$channel.$lane';

  /// Loads lane [lane] of track [channel]'s mute state, or `null` if unset.
  Future<bool?> loadLaneMute(int channel, int lane) async {
    await _serializedWrite;
    return await _store.getBool(_laneMuteKey(channel, lane));
  }

  /// Saves lane [lane] of track [channel]'s [muted] state.
  Future<void> saveLaneMute(int channel, int lane, {required bool muted}) =>
      _serialize(
        () => _writeBoolScalar(
          _laneMuteKey(channel, lane),
          muted,
          'Lane mute was not confirmed',
        ),
      );

  /// Loads lane [lane] of track [channel]'s persisted effect chain as an opaque
  /// encoded string (see `encodeTrackEffects`), or `null` if none is saved.
  Future<String?> loadLaneEffects(int channel, int lane) =>
      _store.getString(_laneEffectsKey(channel, lane));

  /// Saves lane [lane] of track [channel]'s [encoded] effect chain.
  Future<void> saveLaneEffects(int channel, int lane, String encoded) =>
      _store.setString(_laneEffectsKey(channel, lane), encoded);

  /// Clears lane [lane] of track [channel]'s persisted chain, so the boot
  /// restore reads it back as "no chain" rather than as the last value written.
  ///
  /// For a session load that leaves a lane with no chain: there is no envelope
  /// to overwrite the key with, and the old string would otherwise be restored
  /// on the next launch. Deletes rather than writing an empty envelope (which
  /// the boot restore reads identically) so the key set self-cleans — the same
  /// posture as [saveOutputEnabled]'s default-on removal.
  Future<void> clearLaneEffects(int channel, int lane) =>
      _store.remove(_laneEffectsKey(channel, lane));

  String _trackFxChainKey(int channel) => 'track_fx_chain.$channel';
  String _outputFxChainKey(int bus) => 'output_fx_chain.$bus';

  /// Loads track [channel]'s persisted Track-stage (stereo bus) chain as an
  /// opaque encoded envelope string (see `encodeFxChain`), or `null` if none
  /// is saved. The chain-enabled flag rides inside the envelope — no separate
  /// per-flag key exists (R15).
  Future<String?> loadTrackFxChain(int channel) =>
      _store.getString(_trackFxChainKey(channel));

  /// Saves track [channel]'s [encoded] Track-stage chain envelope.
  Future<void> saveTrackFxChain(int channel, String encoded) =>
      _store.setString(_trackFxChainKey(channel), encoded);

  /// Clears track [channel]'s persisted Track-stage chain envelope — the bus
  /// twin of [clearLaneEffects], for a session load that drops a chain the
  /// live rig carried.
  ///
  Future<void> clearTrackFxChain(int channel) =>
      _store.remove(_trackFxChainKey(channel));

  String _trackMonitorThroughKey(int channel) =>
      'track_monitor_through.$channel';

  /// Loads when track [channel]'s effects are heard on the inputs it records,
  /// by name (`armed` or `recording`), or `null` for never. Stored apart from
  /// the chain, which can be saved and placed on another track.
  Future<String?> loadTrackMonitorThrough(int channel) =>
      _store.getString(_trackMonitorThroughKey(channel));

  /// Saves when track [channel]'s effects are heard on the inputs it records:
  /// a [mode] by name, or `null` for never.
  Future<void> saveTrackMonitorThrough(int channel, String? mode) =>
      mode == null
      ? _store.remove(_trackMonitorThroughKey(channel))
      : _store.setString(_trackMonitorThroughKey(channel), mode);

  /// Loads output destination [bus]'s persisted post-sum chain as an opaque
  /// encoded envelope string (see `encodeFxChain`), or `null` if none is
  /// saved.
  Future<String?> loadOutputFxChain(int bus) =>
      _store.getString(_outputFxChainKey(bus));

  /// Saves output destination [bus]'s [encoded] chain envelope.
  Future<void> saveOutputFxChain(int bus, String encoded) =>
      _store.setString(_outputFxChainKey(bus), encoded);

  /// Clears output destination [bus]'s persisted chain envelope — the output
  /// twin of [clearTrackFxChain].
  Future<void> clearOutputFxChain(int bus) =>
      _store.remove(_outputFxChainKey(bus));

  static const String _allTracksFxChainKey = 'all_tracks_fx_chain';

  /// Loads the persisted All tracks recorded-mix chain as an opaque encoded
  /// envelope string (see `encodeFxChain`), or `null` if none is saved.
  Future<String?> loadAllTracksFxChain() =>
      _store.getString(_allTracksFxChainKey);

  /// Saves the [encoded] All tracks chain envelope.
  Future<void> saveAllTracksFxChain(String encoded) =>
      _store.setString(_allTracksFxChainKey, encoded);

  static const String _fxUserPresetsKey = 'fx_user_presets';

  /// Loads the player's saved effect presets as one opaque encoded string, or
  /// `null` when none has been saved.
  ///
  /// One key rather than one per preset. The list is read whole every time it
  /// is shown and rewritten whole on every change, so a key per preset would
  /// buy nothing and would need its own index to enumerate.
  Future<String?> loadFxUserPresets() => _store.getString(_fxUserPresetsKey);

  /// Saves the player's [encoded] effect presets.
  Future<void> saveFxUserPresets(String encoded) =>
      _store.save({_fxUserPresetsKey: encoded});

  static const String _updateAutoCheckKey = 'updates.auto_check';
  static const String _updateChannelKey = 'updates.channel';
  static const String _updateDismissedKey = 'updates.dismissed';
  static const String _updateRollbackKey = 'updates.rollback';

  /// Whether the app runs the passive, read-only update check automatically.
  /// Defaults to `true` (checking is read-only; applying stays opt-in).
  Future<bool> loadUpdateAutoCheck() async =>
      await _store.getBool(_updateAutoCheckKey) ?? true;

  /// Persists whether the passive update check runs automatically.
  Future<void> saveUpdateAutoCheck({required bool value}) =>
      _store.setBool(_updateAutoCheckKey, value: value);

  /// Loads the user-selected update channel (`experimental` / `production`),
  /// or `null` when the user has never set one (fall back to the device's
  /// baked `/etc/segno/update-channel` marker).
  Future<String?> loadUpdateChannel() async {
    final raw = await _store.getString(_updateChannelKey);
    if (raw == null || raw.trim().isEmpty) return null;
    return raw.trim();
  }

  /// Persists the user-selected update channel.
  Future<void> saveUpdateChannel(String channel) =>
      _store.setString(_updateChannelKey, channel);

  /// Loads the set of update semantic versions whose notification the user
  /// dismissed. Stored as a comma-separated list of semver strings (the same
  /// encoded-scalar idiom as [loadLaneEffects]); bad entries are ignored.
  Future<Set<Version>> loadDismissedUpdateVersions() async {
    final raw = await _store.getString(_updateDismissedKey);
    if (raw == null || raw.isEmpty) return const {};
    return raw
        .split(',')
        .map((s) {
          try {
            return Version.parse(s.trim());
          } on FormatException {
            return null;
          }
        })
        .whereType<Version>()
        .toSet();
  }

  /// Saves the set of dismissed update semantic versions (sorted,
  /// comma-separated).
  Future<void> saveDismissedUpdateVersions(Set<Version> versions) => _store
      .setString(_updateDismissedKey, (versions.toList()..sort()).join(','));

  /// Loads the update that rolled back and has not been dismissed: the
  /// version that did not start and the one the console went back to, or
  /// `null` when there is none (or the stored pair does not parse).
  ///
  /// Stored because the helper reports a rollback once, at the first start
  /// after it, and the notice has to outlive a restart until it is read.
  Future<({Version attempted, Version restored})?> loadUpdateRollback() async {
    final raw = await _store.getString(_updateRollbackKey);
    final parts = raw?.split(',');
    if (parts == null || parts.length != 2) return null;
    try {
      return (
        attempted: Version.parse(parts[0].trim()),
        restored: Version.parse(parts[1].trim()),
      );
    } on FormatException {
      return null;
    }
  }

  /// Saves the update that rolled back, as `attempted,restored`.
  Future<void> saveUpdateRollback({
    required Version attempted,
    required Version restored,
  }) => _store.setString(_updateRollbackKey, '$attempted,$restored');

  /// Forgets the rolled-back update once its notice is dismissed.
  Future<void> clearUpdateRollback() => _store.remove(_updateRollbackKey);

  /// Clears all settings.
  Future<void> clear() => _store.clear();
}

class _SavedMixSettings {
  new({
    Map<int, double>? trackLevels,
    Map<int, double>? pans,
    Map<(int, int), double>? levels,
    Map<int, double>? monitorLevels,
    Map<(int, int), int>? laneInputs,
    Map<(int, int), int>? laneOutputs,
    Map<int, int>? laneCounts,
    Map<String, StoredInputSetup>? inputSetups,
    Map<String, StoredOutputSetup>? outputSetups,
    this.legacyMonitorGain = false,
    this.sharedSetupTaken = false,
  }) : trackLevels = trackLevels ?? {},
       pans = pans ?? {},
       levels = levels ?? {},
       monitorLevels = monitorLevels ?? {},
       laneInputs = laneInputs ?? {},
       laneOutputs = laneOutputs ?? {},
       laneCounts = laneCounts ?? {},
       inputSetups = inputSetups ?? {},
       outputSetups = outputSetups ?? {};

  final Map<int, double> trackLevels;
  final Map<int, double> pans;
  final Map<(int, int), double> levels;
  final Map<int, double> monitorLevels;
  final Map<(int, int), int> laneInputs;
  final Map<(int, int), int> laneOutputs;
  final Map<int, int> laneCounts;
  final Map<String, StoredInputSetup> inputSetups;
  final Map<String, StoredOutputSetup> outputSetups;

  /// A pre-range live-input gain was read as unity and should be written back.
  final bool legacyMonitorGain;

  /// An interface took over the setup saved for every interface (SEG-316).
  final bool sharedSetupTaken;
}
