import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/console_audio_devices.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/looper/application/audio_tempo_families.dart';
import 'package:segno/looper/application/settings_families.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:settings_repository/settings_repository.dart';

/// The outcome of [tryAutoStartEngine]: whether the engine came up, and the
/// config that was attempted when a *pinned* device could not be opened —
/// handed to the audio-recovery cubit so the engine auto-starts when that
/// device reappears (the in-repo supervisor only arms after a good start).
/// `recoveryConfig` is null when the engine started, on first run, or for the
/// system default (which is never auto-recovered).
typedef AutoStartResult = ({bool started, EngineConfig? recoveryConfig});

/// Loads the last-used audio configuration and starts the engine — from the
/// saved config when one exists, otherwise from a sensible first-run default
/// (the first non-default duplex interface when ids are empty). The app always
/// lands on the looper; the returned `started` flag is `false` only when no
/// device could be opened, which the looper surfaces as an "audio not running"
/// affordance.
///
/// A start from a saved config is a warm-up (#1533): the device opens at the
/// saved rate with the largest buffer, silent, and the saved settings and
/// chains load onto it. `AudioWarmUpCubit` opens the saved config itself
/// once the console has settled. A saved config that needs no warm-up opens
/// as it is. Either way the config that runs owes its record offset, which
/// `AudioSetupCubit` sets (measuring it through the interface's loopback
/// when none is saved, #1541) before anything is heard. A first run opens as
/// it is, so each of its tries can fall back on a refused buffer.
Future<AutoStartResult> tryAutoStartEngine({
  required LooperRepository repository,
  required SettingsRepository settings,
  required MixSettingsCoordinator mixSettings,
}) => mixSettings.runExclusive(() async {
  await _seedFreshInstallHearClick(settings);
  // Stage the stored owned settings before audio opens. Absent defaults never
  // materialize stored keys. An unreadable value makes only its family
  // unavailable: audio starts with the repository's default, and the owner's
  // Retry repairs the stored key.
  // Each family is staged through its own typed call: a list typed
  // SettingsFamily<Object, Object?> would build checkpoint maps the family
  // rejects at run time.
  await _stageOrLog(
    RecordStartFamily(repository: repository, settings: settings),
  );
  await _stageOrLog(
    HearClickFamily(repository: repository, settings: settings),
  );
  await _stageOrLog(DecayFamily(repository: repository, settings: settings));
  await _stageOrLog(OneShotFamily(repository: repository, settings: settings));
  // Audio & tempo (#1179): Follow tempo restores On when nothing is stored.
  await _stageOrLog(
    FollowTempoFamily(repository: repository, settings: settings),
  );
  await _stageOrLog(
    PitchModeFamily(repository: repository, settings: settings),
  );

  // Mode and every track length form one startup image, staged before audio
  // opens like the families above.
  await _stageOrLog(
    RecordLengthFamily(repository: repository, settings: settings),
  );
  await _stageOrLog(
    RecordTimingFamily(repository: repository, settings: settings),
  );

  try {
    return await _tryAutoStartEngine(
      repository: repository,
      settings: settings,
    );
  } on FormatException catch (error) {
    AppLog.error('audio auto-start: invalid saved configuration: $error');
    repository.stopEngine();
    return (started: false, recoveryConfig: null);
  }
});

/// A fresh install (no saved audio configuration and no Hear click key)
/// stores Hear click Off before the families stage. An existing install
/// with no key keeps the absent default it already plays with.
Future<void> _seedFreshInstallHearClick(SettingsRepository settings) async {
  try {
    if (await settings.loadAudioConfig() != null) return;
    if (await settings.readClickModeCheckpoint() != null) return;
    await settings.restoreClickModeCheckpoint(ClickMode.off.code);
  } on Object catch (error) {
    // The Hear click owner's load and Retry report an unreadable key.
    AppLog.error(
      'audio auto-start: fresh-install Hear click not stored: $error',
    );
  }
}

Future<void> _stageOrLog<V extends Object, C>(
  SettingsFamily<V, C> family,
) async {
  try {
    await stageStored(family);
  } on Object catch (error) {
    AppLog.error(
      'audio auto-start: saved ${family.key.name} unavailable: $error',
    );
  }
}

/// Runs a [save] of the start, or logs that [what] was not saved. The rest of
/// the start goes on, audio included, and the next start saves it again.
Future<void> _saveOrLog(String what, Future<void> Function() save) async {
  try {
    await save();
  } on KeyValueStoreException catch (error) {
    AppLog.error('audio auto-start: $what was not saved: $error');
  }
}

Future<AutoStartResult> _tryAutoStartEngine({
  required LooperRepository repository,
  required SettingsRepository settings,
}) async {
  // Global monitor gain must be valid before either first-run or saved-device
  // startup opens audio. The selected device's full mix is read after opening.
  await settings.loadMixSettings('');
  final saved = await settings.loadAudioConfig();
  if (saved == null) {
    AppLog.info('audio auto-start: first run (no saved config)');
    final started = await _firstRunAutoStart(
      repository: repository,
      settings: settings,
    );
    AppLog.info('audio auto-start: first run started=$started');
    return (started: started, recoveryConfig: null);
  }
  // Console heal: empty persisted ids lock every boot onto the system default.
  // When both are empty, try the same non-default duplex pick as first-run.
  var playbackId = saved.playbackDeviceId;
  var captureId = saved.captureDeviceId;
  var consolePinned = false;
  if (playbackId.isEmpty && captureId.isEmpty) {
    final pick = pickConsoleAudioDevices(repository.devices());
    if (pick != null) {
      playbackId = pick.playbackId;
      captureId = pick.captureId;
      consolePinned = true;
      AppLog.info(
        'audio auto-start: console empty-id heal '
        'playback=$playbackId capture=$captureId',
      );
    }
  }

  final loopback = repository.detectLoopback();
  final config = EngineConfig(
    sampleRate: saved.sampleRate,
    bufferFrames: saved.bufferFrames,
    inputChannels: saved.inputChannels,
    outputChannels: saved.outputChannels,
    maxLoopFrames: saved.maxLoopMinutes <= 0
        ? 0
        : saved.maxLoopMinutes * 60 * saved.sampleRate,
    // An explicitly chosen input device always wins: only auto-route capture
    // to a detected loopback when no capture device was pinned (otherwise a
    // ubiquitous "monitor" source — e.g. on PipeWire — would commandeer the
    // capture path and ignore the saved interface).
    useLoopbackCapture: loopback.isAutoRoutable && captureId.isEmpty,
    playbackDeviceId: playbackId,
    captureDeviceId: captureId,
  );
  AppLog.info(
    'audio auto-start: opening playback=${config.playbackDeviceId} '
    'capture=${config.captureDeviceId} rate=${config.sampleRate} '
    'buffer=${config.bufferFrames}',
  );
  var result = repository.startEngine(config, warmUp: true);
  if (!result.isOk && consolePinned) {
    // Empty-id heal picked a duplex that would not open — fall back to the
    // system default (same as first-run) so the kiosk still comes up.
    AppLog.warn(
      'audio auto-start: console heal open failed result=${result.name}; '
      'falling back to system default',
    );
    playbackId = '';
    captureId = '';
    consolePinned = false;
    final fallback = EngineConfig(
      sampleRate: saved.sampleRate,
      bufferFrames: saved.bufferFrames,
      inputChannels: saved.inputChannels,
      outputChannels: saved.outputChannels,
      maxLoopFrames: saved.maxLoopMinutes <= 0
          ? 0
          : saved.maxLoopMinutes * 60 * saved.sampleRate,
      useLoopbackCapture: loopback.isAutoRoutable,
    );
    result = repository.startEngine(fallback, warmUp: true);
    if (result.isOk) {
      // Persist empty ids so we don't retry a broken pin every boot; the next
      // heal only runs while both ids stay empty, and first-run-style pin
      // happens again once a duplex is present and openable.
      await _saveOrLog(
        'the audio setup',
        () => settings.saveAudioConfig(
          StoredAudioConfig(
            sampleRate: saved.sampleRate,
            bufferFrames: saved.bufferFrames,
            inputChannels: saved.inputChannels,
            outputChannels: saved.outputChannels,
            maxLoopMinutes: saved.maxLoopMinutes,
          ),
        ),
      );
    }
  }
  if (!result.isOk) {
    AppLog.error('audio auto-start: open failed result=${result.name}');
    // A pinned device that could not be opened (e.g. the interface is
    // unplugged at boot) arms the recovery cubit to auto-start when it
    // reappears. Prefer the originally attempted pin (including a failed
    // console heal) so recovery can reopen it when the interface returns.
    final attemptedPin =
        config.playbackDeviceId.isNotEmpty || config.captureDeviceId.isNotEmpty;
    return (started: false, recoveryConfig: attemptedPin ? config : null);
  }
  // A successful enqueue is not a callback confirmation. Finish the engine's
  // initial mode/length replay before applying saved choices.
  // An unconfirmed owned replay is that owner's recovery, not a reason to
  // stop audio.
  final startupRecordStart = await repository.settleRecordStartSettings();
  if (!startupRecordStart.isOk) {
    AppLog.error(
      'audio startup: recording start replay unconfirmed '
      '${startupRecordStart.name}',
    );
  }
  final startupClick = await repository.settleClickMode();
  if (!startupClick.isOk) {
    AppLog.error(
      'audio auto-start: Hear click replay unconfirmed ${startupClick.name}',
    );
  }
  final startupLength = await repository.settleLengthSettings();
  if (!startupLength.isOk) {
    AppLog.error(
      'audio auto-start: length replay unconfirmed ${startupLength.name}',
    );
  }
  final startupOnce = await repository.settleOneShot();
  if (!startupOnce.isOk) {
    AppLog.error(
      'audio auto-start: playback replay unconfirmed ${startupOnce.name}',
    );
  }
  final startupFollow = await repository.settleFollowTempo();
  if (!startupFollow.isOk) {
    AppLog.error(
      'audio auto-start: Follow tempo replay unconfirmed ${startupFollow.name}',
    );
  }
  final startupPitch = await repository.settlePitchMode();
  if (!startupPitch.isOk) {
    AppLog.error(
      'audio auto-start: Pitch replay unconfirmed ${startupPitch.name}',
    );
  }
  final startupTiming = await repository.settleRecordTimingSettings();
  if (!startupTiming.isOk) {
    AppLog.error(
      'audio auto-start: record timing replay unconfirmed '
      '${startupTiming.name}',
    );
  }
  if (consolePinned) {
    await _saveOrLog(
      'the audio setup',
      () => settings.saveAudioConfig(
        StoredAudioConfig(
          sampleRate: saved.sampleRate,
          bufferFrames: saved.bufferFrames,
          inputChannels: saved.inputChannels,
          outputChannels: saved.outputChannels,
          maxLoopMinutes: saved.maxLoopMinutes,
          playbackDeviceId: playbackId,
          captureDeviceId: captureId,
        ),
      ),
    );
  }

  final status = repository.state.status;
  final savedMix = await settings.loadMixSettings(status.deviceName);

  // Replay every saved source, destination and mix control in one callback
  // transaction before loading lane effects that depend on active lane counts.
  final mixRequest = repository.applyMixSettings(
    repository.mixSettingsSnapshot.copyWith(
      trackLevels: savedMix.trackLevels,
      trackPans: savedMix.trackPans,
      laneLevels: savedMix.laneLevels,
      monitorLevels: savedMix.monitorLevels,
      laneInputs: savedMix.laneInputs,
      laneOutputs: savedMix.laneOutputs,
      laneCounts: savedMix.laneCounts,
      // Instruments load centred.
      inputSetup: InputSetup(
        trimDb: savedMix.inputSetup.trimDb,
        pan: savedMix.inputSetup.pan,
        pairs: savedMix.inputSetup.pairs,
      ).withInstrumentsCentred(),
      outputSetup: OutputSetup.fromMaps(
        level: savedMix.outputSetup.level,
        muted: savedMix.outputSetup.muted,
        mono: savedMix.outputSetup.mono,
        balance: savedMix.outputSetup.balance,
      ),
    ),
  );
  final mixResult = mixRequest.isOk
      ? await repository.settleMixSettings()
      : mixRequest;
  if (!mixResult.isOk) {
    AppLog.error(
      'audio auto-start: saved mix replay refused '
      'result=${mixResult.name}',
    );
    repository.stopEngine();
    return (started: false, recoveryConfig: null);
  }

  // A start may already have replayed remembered chains. Do not issue a
  // second recipe for the same target until those revisions reach the callback.
  final startupFx = await repository.settleFxRecipes();
  if (!startupFx.isOk) {
    AppLog.error(
      'audio auto-start: FX replay refused result=${startupFx.name}',
    );
    repository.stopEngine();
    return (started: false, recoveryConfig: null);
  }
  final mintedChains = <Future<void> Function()>[];
  bool admitted(EngineResult result) {
    if (result.isOk) return true;
    AppLog.error(
      'audio auto-start: saved setting refused result=${result.name}',
    );
    repository.stopEngine();
    return false;
  }

  for (final track in repository.state.tracks) {
    final laneCount = savedMix.laneCounts[track.channel] ?? 1;
    for (var lane = 0; lane < laneCount; lane++) {
      final muted = await settings.loadLaneMute(track.channel, lane);
      if (muted != null) {
        if (!admitted(
          repository.setLaneMute(
            muted: muted,
            channel: track.channel,
            lane: lane,
          ),
        )) {
          return (started: false, recoveryConfig: null);
        }
      }
      final chain = decodeFxChain(
        await settings.loadLaneEffects(track.channel, lane),
      );
      // A lane whose take was re-amped down to no chain still has what it
      // was recorded through to restore (#1713).
      if (chain.entries.isEmpty &&
          chain.chainEnabled &&
          chain.meta?.printed == null) {
        continue;
      }
      if (!admitted(
        repository.setLaneEffects(
          channel: track.channel,
          lane: lane,
          effects: chain.entries,
          chainEnabled: chain.chainEnabled,
          allowUnavailable: true,
        ),
      )) {
        return (started: false, recoveryConfig: null);
      }
      repository
        ..setLaneChainMeta(
          channel: track.channel,
          lane: lane,
          inheritedFrom: chain.meta?.inheritedFrom ?? const [],
        )
        ..restoreLanePrinted(
          channel: track.channel,
          lane: lane,
          printed: chain.meta?.printed,
        );
      if (chain.entries.any((e) => e.slotId == null)) {
        final channel = track.channel;
        final laneIndex = lane;
        mintedChains.add(
          () => settings.saveLaneEffects(
            channel,
            laneIndex,
            encodeFxChain(
              FxChainEnvelope(
                chainEnabled: chain.chainEnabled,
                meta: chain.meta,
                entries: repository.laneEffects(channel, laneIndex),
              ),
            ),
          ),
        );
      }
    }
    final through = MonitorThrough.values
        .asNameMap()[await settings.loadTrackMonitorThrough(track.channel)];
    if (through != null &&
        !admitted(
          repository.setMonitorThrough(
            channel: track.channel,
            mode: through,
            restoring: true,
          ),
        )) {
      return (started: false, recoveryConfig: null);
    }
    final trackChain = decodeFxChain(
      await settings.loadTrackFxChain(track.channel),
    );
    if (trackChain.entries.isNotEmpty || !trackChain.chainEnabled) {
      if (!admitted(
        repository.setTrackEffects(
          channel: track.channel,
          effects: trackChain.entries,
          chainEnabled: trackChain.chainEnabled,
          allowUnavailable: true,
        ),
      )) {
        return (started: false, recoveryConfig: null);
      }
      if (trackChain.entries.any((e) => e.slotId == null)) {
        final channel = track.channel;
        mintedChains.add(
          () => settings.saveTrackFxChain(
            channel,
            encodeFxChain(
              FxChainEnvelope(
                chainEnabled: trackChain.chainEnabled,
                entries: repository.trackEffects(channel),
              ),
            ),
          ),
        );
      }
    }
  }

  // Restore one complete recipe per output destination. A chain's power and
  // entries must share admission and the minted identities wait for its ack.
  for (var bus = 0; bus < kMaxOutputBuses; bus++) {
    final outputChain = decodeFxChain(await settings.loadOutputFxChain(bus));
    if (outputChain.entries.isNotEmpty || !outputChain.chainEnabled) {
      if (!admitted(
        repository.setOutputEffects(
          bus: bus,
          effects: outputChain.entries,
          chainEnabled: outputChain.chainEnabled,
          allowUnavailable: true,
        ),
      )) {
        return (started: false, recoveryConfig: null);
      }
      if (outputChain.entries.any((e) => e.slotId == null)) {
        final outputBus = bus;
        mintedChains.add(
          () => settings.saveOutputFxChain(
            outputBus,
            encodeFxChain(
              FxChainEnvelope(
                chainEnabled: outputChain.chainEnabled,
                entries: repository.outputEffects(outputBus),
              ),
            ),
          ),
        );
      }
    }
  }

  // Restore the All tracks recorded-mix chain envelope (slice 3e).
  final allTracksChain = decodeFxChain(await settings.loadAllTracksFxChain());
  if (allTracksChain.entries.isNotEmpty || !allTracksChain.chainEnabled) {
    if (!admitted(
      repository.setAllTracksEffects(
        effects: allTracksChain.entries,
        chainEnabled: allTracksChain.chainEnabled,
        allowUnavailable: true,
      ),
    )) {
      return (started: false, recoveryConfig: null);
    }
    if (allTracksChain.entries.any((e) => e.slotId == null)) {
      mintedChains.add(
        () => settings.saveAllTracksFxChain(
          encodeFxChain(
            FxChainEnvelope(
              chainEnabled: allTracksChain.chainEnabled,
              entries: repository.allTracksEffects,
            ),
          ),
        ),
      );
    }
  }
  final restoredFx = await repository.settleFxRecipes();
  if (!restoredFx.isOk) {
    AppLog.error(
      'audio auto-start: saved setting refused result=${restoredFx.name}',
    );
    repository.stopEngine();
    return (started: false, recoveryConfig: null);
  }
  for (final save in mintedChains) {
    await _saveOrLog('an effect chain', save);
  }

  // Restore the structural output gate. Only explicitly-disabled outputs were
  // persisted (default-on), so a missing key means enabled and needs no call.
  // Keyed to the OPEN device, the way the latency offset above is: a socket
  // disabled on one interface says nothing about another's. Scans the
  // engine-aligned ceiling [0, kMaxOutputs) — see [kMaxOutputs].
  for (var output = 0; output < kMaxOutputs; output++) {
    final enabled = await settings.loadOutputEnabled(
      device: status.deviceName,
      output: output,
    );
    if (enabled == false) {
      repository.setOutputEnabled(output: output, enabled: false);
    }
  }

  // Per-input live monitors are restored by MonitorCubit.load() (the shell
  // creates and loads it on every launch), so they are not re-applied here.
  final pinned = playbackId.isNotEmpty || captureId.isNotEmpty;
  AppLog.info('audio auto-start: started ok pinned=$pinned');
  return (started: true, recoveryConfig: null);
}

/// Starts the engine on a first run (no saved config) and persists the chosen
/// config so later launches take the normal saved path. Opens the first
/// non-default duplex interface ([pickConsoleAudioDevices]), or the system
/// default when there is none, at [AudioSetupState.defaultSampleRate] and
/// [AudioSetupState.defaultBufferFrames]. If that does not open, it tries the
/// same interface at its own rate and period, and then the system default at
/// its own rate and period, the last try that has to come up. Returns whether
/// the engine started.
Future<bool> _firstRunAutoStart({
  required LooperRepository repository,
  required SettingsRepository settings,
}) async {
  var playbackId = '';
  var captureId = '';
  final pick = pickConsoleAudioDevices(repository.devices());
  if (pick != null) {
    playbackId = pick.playbackId;
    captureId = pick.captureId;
    AppLog.info(
      'audio first-run: console auto-pin '
      'playback=$playbackId capture=$captureId',
    );
  } else {
    AppLog.info(
      'audio first-run: console found no non-default duplex; '
      'using system default',
    );
  }

  // No warm-up on a first run (#1533): each try must open its own buffer
  // here, so a device that refuses 32 frames falls back to its own period
  // and that period is what gets saved.
  var result = repository.startEngine(
    EngineConfig(
      sampleRate: AudioSetupState.defaultSampleRate,
      bufferFrames: AudioSetupState.defaultBufferFrames,
      playbackDeviceId: playbackId,
      captureDeviceId: captureId,
    ),
  );
  if (result == EngineResult.device) {
    // The interface would not open at the default rate or period: keep it,
    // at its own.
    AppLog.warn(
      'audio first-run: default rate/buffer open failed '
      'result=${result.name}; retrying at the device default',
    );
    result = repository.startEngine(
      EngineConfig(playbackDeviceId: playbackId, captureDeviceId: captureId),
    );
  }
  if (!result.isOk && (playbackId.isNotEmpty || captureId.isNotEmpty)) {
    // Console pin failed (interface busy/absent) — fall back to system default
    // so the kiosk still comes up, matching pre-auto-pin first-run behavior.
    AppLog.warn(
      'audio first-run: console pin open failed result=${result.name}; '
      'falling back to system default',
    );
    playbackId = '';
    captureId = '';
    result = repository.startEngine(const EngineConfig());
  }
  if (!result.isOk) {
    AppLog.error('audio first-run: open failed result=${result.name}');
    return false;
  }
  final startupRecordStart = await repository.settleRecordStartSettings();
  if (!startupRecordStart.isOk) {
    AppLog.error(
      'audio first-run: recording start replay unconfirmed '
      '${startupRecordStart.name}',
    );
  }
  final startupClick = await repository.settleClickMode();
  if (!startupClick.isOk) {
    AppLog.error(
      'audio first-run: Hear click replay unconfirmed ${startupClick.name}',
    );
  }
  final startupLength = await repository.settleLengthSettings();
  if (!startupLength.isOk) {
    AppLog.error(
      'audio first-run: length replay unconfirmed ${startupLength.name}',
    );
  }
  final startupOnce = await repository.settleOneShot();
  if (!startupOnce.isOk) {
    AppLog.error(
      'audio first-run: playback replay unconfirmed ${startupOnce.name}',
    );
  }
  final startupFollow = await repository.settleFollowTempo();
  if (!startupFollow.isOk) {
    AppLog.error(
      'audio first-run: Follow tempo replay unconfirmed ${startupFollow.name}',
    );
  }
  final startupPitch = await repository.settlePitchMode();
  if (!startupPitch.isOk) {
    AppLog.error(
      'audio first-run: Pitch replay unconfirmed ${startupPitch.name}',
    );
  }
  final startupTiming = await repository.settleRecordTimingSettings();
  if (!startupTiming.isOk) {
    AppLog.error(
      'audio first-run: record timing replay unconfirmed ${startupTiming.name}',
    );
  }
  final status = repository.state.status;
  await _saveOrLog(
    'the audio setup',
    () => settings.saveAudioConfig(
      StoredAudioConfig(
        sampleRate: status.sampleRate > 0
            ? status.sampleRate
            : AudioSetupState.defaultSampleRate,
        bufferFrames: status.bufferFrames > 0
            ? status.bufferFrames
            : AudioSetupState.defaultBufferFrames,
        playbackDeviceId: playbackId,
        captureDeviceId: captureId,
      ),
    ),
  );
  return true;
}
