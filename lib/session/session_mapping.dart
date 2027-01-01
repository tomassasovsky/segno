import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/looper/model/audio_tempo.dart';
import 'package:segno/looper/model/one_shot.dart';
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/looper/model/record_length.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/model/record_timing.dart';
import 'package:segno/session/new_loop_template.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

/// Bloc-layer mapping between the session bundle (data) and the looper
/// repository (domain) — the two never depend on each other, so the
/// translation lives here, above both. Shared by `SessionCubit` and the
/// end-to-end round-trip test so the mapping has a single definition.
///
/// This is also where the FX chain ENVELOPE (R13/R15) crosses the boundary:
/// `looper_repository` owns the codec, `session_repository` only ever sees the
/// resulting opaque string, so the encode/decode calls all live here.

/// Gathers the live chains of all four FX stages from [looper] into the
/// manifest models a save persists. The rig — not settings — is the truth being
/// saved, so chains are read straight from the repository. Chains encode with
/// the same envelope format settings use, so a saved chain round-trips exactly:
/// entries, per-slot enabled bits, stable slot ids, the chain-enabled flag, and
/// (for the Loop stage) inheritance provenance.
SessionChains chainsFromLooper(
  LooperRepository looper, {
  required FxChainPersistence projection,
  MixSettingsSnapshot? mix,
}) => SessionChains(
  laneChains: [
    for (final entry in looper.allLaneChains().entries)
      SessionLaneChain(
        channel: entry.key.$1,
        lane: entry.key.$2,
        encoded: encodeFxChain(
          projection.project(
            FxAddress(
              stage: FxStage.loop,
              index: entry.key.$1,
              lane: entry.key.$2,
            ),
            entry.value,
          ),
        ),
      ),
  ],
  monitors: [
    // Every CONFIGURED monitor, not just inputs carrying an FX chain — a
    // dry-but-enabled monitor must round-trip too, or it would be dropped on
    // save and disabled on the next load.
    for (final monitor in looper.allMonitors().values)
      // One that differs only by its pan has nothing to write here.
      if (monitor.pan == 0 ||
          monitor.copyWith(pan: 0) != InputMonitor(input: monitor.input))
        SessionMonitor(
          input: monitor.input,
          mode: monitor.mode.name,
          outputMask: monitor.outputMask,
          volume: mix?.monitorLevels[monitor.input] ?? monitor.volume,
          muted: monitor.muted,
          // No pan: on load the monitors' pans are rebuilt from the session's
          // input pans (`loopSettingsFromLooper`), which is what produced
          // them, so a written copy would never be read back.
          encoded: encodeFxChain(
            projection.project(
              FxAddress(stage: FxStage.input, index: monitor.input),
              FxChainEnvelope(
                chainEnabled: monitor.chainEnabled,
                entries: monitor.effects,
              ),
            ),
          ),
        ),
  ],
  // The bus stages. All go through the same envelope codec as the stages
  // above; the output chains are keyed by destination (manifest v9).
  trackChains: [
    for (final entry in looper.allTrackChains().entries)
      SessionTrackChain(
        channel: entry.key,
        encoded: encodeFxChain(
          projection.project(
            FxAddress(stage: FxStage.track, index: entry.key),
            entry.value,
          ),
        ),
      ),
  ],
  outputChains: [
    for (final entry in looper.allOutputChains().entries)
      SessionOutputChain(
        bus: entry.key,
        encoded: encodeFxChain(
          projection.project(
            FxAddress(stage: FxStage.output, index: entry.key),
            entry.value,
          ),
        ),
      ),
  ],
  allTracksChain: _encodedAllTracksChain(looper, projection: projection),
);

/// Captures repository-owned settings without depending on an engine report.
/// The input pans and output settings are left out unless [interfaceKnown].
SessionSettings settingsFromLooper(
  LooperRepository looper, {
  required double clickVolume,
  required ClickMode clickMode,
  required RecordStartSettings recordStart,
  required DecaySnapshot decay,
  required OneShotSnapshot oneShot,
  required InheritSnapshot<bool> followTempo,
  required InheritSnapshot<PitchMode> pitchMode,
  required InheritSnapshot<LoopQuantize> loopQuantize,
  required RecordLengthSnapshot recordLength,
  required RecordTimingSnapshot recordTiming,
  required FadeDurations fade,
  MixSettingsSnapshot? mix,
  bool interfaceKnown = true,
  SessionBacking backing = const SessionBacking(),
  double clickPan = 0,
  SessionInstruments instruments = const SessionInstruments(),
  Map<int, String> trackNames = const {},
}) {
  final transport = looper.sessionTransport;
  final snapshot = mix ?? looper.mixSettingsSnapshot;
  return SessionSettings(
    tempoBpm: transport.tempoBpm,
    tempoSource: transport.tempoSource,
    tsNum: transport.tsNum,
    tsDen: transport.tsDen,
    syncTempo: transport.syncTempo,
    quantizeDiv: recordTiming.rememberedDivision,
    loopBars: transport.loopBars,
    loopBeats: transport.loopBeats > 0 || transport.loopBars == 0
        ? transport.loopBeats
        : transport.loopBars * transport.tsNum,
    recordTiming: recordTiming.defaultTiming,
    overdubDecay: decay.defaultPercent,
    defaultOneShot: oneShot.defaultOneShot,
    defaultFollowTempo: followTempo.defaultValue,
    trackFollowTempoOverrides: followTempo.trackOverrides,
    defaultPitchMode: pitchMode.defaultValue,
    trackPitchModeOverrides: pitchMode.trackOverrides,
    defaultLoopQuantize: loopQuantize.defaultValue,
    trackLoopQuantizeOverrides: loopQuantize.trackOverrides,
    trackMonitorThrough: looper.allMonitorThrough(),
    defaultFadeDurationMs: fade.defaultMs,
    trackFadeDurationOverrides: fade.overrides,
    defaultFadePasses: fade.defaultPasses,
    trackFadePassOverrides: fade.passOverrides,
    defaultLengthPresetBars: recordLength.defaultBars,
    trackRecordTimingOverrides: recordTiming.trackOverrides,
    trackOverdubDecayOverrides: decay.trackOverrides,
    trackOneShotOverrides: oneShot.trackOverrides,
    trackLengthPresetOverrides: recordLength.trackOverrides,
    trackLevels: snapshot.trackLevels,
    trackPans: snapshot.trackPans,
    laneInputs: snapshot.laneInputs,
    laneOutputs: snapshot.laneOutputs,
    laneCounts: snapshot.laneCounts,
    laneMix: {
      for (final track in looper.state.tracks)
        for (var lane = 0; lane < track.lanes.length; lane++)
          (track.channel, lane): (
            level:
                snapshot.laneLevels[(track.channel, lane)] ??
                track.lanes[lane].volume,
            imagePan: track.lanes[lane].imagePan,
            balance: track.lanes[lane].balance,
            recordedInput: track.lanes[lane].recordedInput,
          ),
    },
    interfaceKnown: interfaceKnown,
    inputPans: interfaceKnown ? snapshot.inputSetup.pan : const {},
    outputSetup: interfaceKnown
        ? sessionOutputSetup(snapshot.outputSetup)
        : const SessionOutputSetup(),
    clickMode: clickMode,
    clickMask: transport.clickMask,
    clickVolume: clickVolume,
    countInBars: recordStart.countInBars,
    recDub: transport.recDub,
    autoRecord: recordStart.soundStart,
    looperMode: transport.looperMode,
    primaryTrack: transport.primaryTrack,
    rhythmTracks: transport.rhythmTracks,
    backing: backing,
    clickPan: clickPan,
    instruments: instruments,
    trackNames: trackNames,
  );
}

/// The manifest form of the instruments' working [copy] (#1197 D7): every
/// definition and every removed instrument's label.
SessionInstruments sessionInstrumentsOf(InstrumentsWorkingCopy copy) =>
    SessionInstruments(
      definitions: [
        for (final i in copy.instruments)
          SessionInstrument(
            id: i.id,
            slot: i.slot,
            name: i.name,
            sound: switch (i.sound) {
              PatchSound(:final id, :final params) => SessionPatchSound(
                soundId: id,
                params: params,
              ),
              final AbletonSound sound => _sessionSoundOf(sound),
            },
            midi: SessionMidiInput(
              enabled: i.midi.enabled,
              layer: i.midi.layer,
              deviceId: i.midi.deviceId,
              channel: i.midi.channel,
              low: i.midi.low,
              high: i.midi.high,
              remaps: [
                for (final r in i.midi.remaps)
                  SessionNoteRemap(
                    trigger: r.trigger.name,
                    number: r.number,
                    channel: r.channel,
                    notes: r.notes,
                  ),
              ],
            ),
            keys: SessionComputerKeys(
              enabled: i.keys.enabled,
              mappings: [
                for (final m in i.keys.mappings)
                  SessionKeyMapping(key: m.key, notes: m.notes),
              ],
            ),
            buttonNotes: i.buttonNotes,
          ),
      ],
      tombstones: [
        for (final t in copy.tombstones)
          SessionTombstone(slot: t.slot, name: t.name),
      ],
    );

/// The instruments' working copy a recalled session's [instruments] define,
/// in slot order. A sound this build lacks (a patch id, a Live device or
/// values that device does not take) and a MIDI device that is not plugged
/// in are kept as written: the instruments' owner leaves that slot silent
/// and reports it unavailable, or its device disconnected. A device's sound
/// is its values, so it opens with the drive it came from removed.
InstrumentsWorkingCopy instrumentsFromSession(SessionInstruments instruments) =>
    InstrumentsWorkingCopy(
      instruments: [
        for (final i in instruments.definitions)
          Instrument(
            id: i.id,
            slot: i.slot,
            name: i.name,
            sound: switch (i.sound) {
              SessionPatchSound(:final soundId, :final params) => PatchSound(
                id: soundId,
                params: params,
              ),
              final SessionAbletonSound sound => _soundFromSession(sound),
            },
            midi: MidiNoteInput(
              enabled: i.midi.enabled,
              layer: i.midi.layer,
              deviceId: i.midi.deviceId,
              channel: i.midi.channel,
              low: i.midi.low,
              high: i.midi.high,
              remaps: [
                for (final r in i.midi.remaps)
                  NoteRemap(
                    trigger: RemapTrigger.values.byName(r.trigger),
                    number: r.number,
                    channel: r.channel,
                    notes: r.notes,
                  ),
              ],
            ),
            keys: ComputerKeys(
              enabled: i.keys.enabled,
              mappings: [
                for (final m in i.keys.mappings)
                  KeyMapping(key: m.key, notes: m.notes),
              ],
            ),
            buttonNotes: i.buttonNotes,
          ),
      ]..sort((a, b) => a.slot.compareTo(b.slot)),
      tombstones: [
        for (final t in instruments.tombstones)
          Tombstone(slot: t.slot, name: t.name),
      ],
    );

SessionAbletonSound _sessionSoundOf(AbletonSound sound) => SessionAbletonSound(
  device: sound.device,
  preset: sound.presetName,
  values: sound.values,
  wavetables: sound.wavetables,
  zones: [
    for (final zone in sound.zones)
      SessionSampleZone(place: zone.place, values: zone.values),
  ],
  effects: _sessionEffectsOf(sound.effects),
  chains: [
    for (final chain in sound.chains)
      SessionSoundChain(
        sound: _sessionSoundOf(chain.sound),
        noteEffects: _sessionEffectsOf(chain.noteEffects),
        rests: SessionChainRests(
          modulation: chain.rests.modulation,
          pressure: chain.rests.pressure,
          slide: chain.rests.slide,
        ),
        pad: switch (chain.pad) {
          null => null,
          ChainPad(:final note, :final plays, :final choke) => SessionChainPad(
            note: note,
            plays: plays,
            choke: choke,
          ),
        },
        keys: _sessionRangeOf(chain.keys),
        velocities: _sessionRangeOf(chain.velocities),
        output: chain.output,
        sends: chain.sends,
      ),
  ],
  returns: [
    for (final each in sound.returns)
      SessionSoundReturn(
        effects: _sessionEffectsOf(each.effects),
        output: each.output,
        sends: each.sends,
      ),
  ],
);

List<SessionSoundEffect> _sessionEffectsOf(List<AbletonEffect> effects) => [
  for (final effect in effects)
    SessionSoundEffect(
      device: effect.device,
      values: effect.values,
      samples: effect.samples,
    ),
];

SessionChainRange _sessionRangeOf(ChainRange range) => SessionChainRange(
  low: range.low,
  high: range.high,
  fadeLow: range.fadeLow,
  fadeHigh: range.fadeHigh,
);

AbletonSound _soundFromSession(SessionAbletonSound sound) => AbletonSound(
  device: sound.device,
  presetName: sound.preset,
  values: sound.values,
  wavetables: sound.wavetables,
  zones: [
    for (final zone in sound.zones)
      SampleZone(place: zone.place, values: zone.values),
  ],
  effects: _effectsFromSession(sound.effects),
  chains: [
    for (final chain in sound.chains)
      AbletonChain(
        sound: _soundFromSession(chain.sound),
        noteEffects: _effectsFromSession(chain.noteEffects),
        rests: ChainRests(
          modulation: chain.rests.modulation,
          pressure: chain.rests.pressure,
          slide: chain.rests.slide,
        ),
        pad: switch (chain.pad) {
          null => null,
          SessionChainPad(:final note, :final plays, :final choke) => ChainPad(
            note: note,
            plays: plays,
            choke: choke,
          ),
        },
        keys: _rangeFromSession(chain.keys),
        velocities: _rangeFromSession(chain.velocities),
        output: chain.output,
        sends: chain.sends,
      ),
  ],
  returns: [
    for (final each in sound.returns)
      AbletonReturn(
        effects: _effectsFromSession(each.effects),
        output: each.output,
        sends: each.sends,
      ),
  ],
);

List<AbletonEffect> _effectsFromSession(List<SessionSoundEffect> effects) => [
  for (final effect in effects)
    AbletonEffect(
      device: effect.device,
      values: effect.values,
      samples: effect.samples,
    ),
];

ChainRange _rangeFromSession(SessionChainRange range) => ChainRange(
  low: range.low,
  high: range.high,
  fadeLow: range.fadeLow,
  fadeHigh: range.fadeHigh,
);

/// The manifest form of the looper domain's [setup].
SessionOutputSetup sessionOutputSetup(OutputSetup setup) {
  final maps = setup.toMaps();
  return SessionOutputSetup(
    level: maps.level,
    muted: maps.muted,
    mono: maps.mono,
    balance: maps.balance,
  );
}

/// The looper-domain output setup of a manifest's [setup]: one [OutputBus]
/// per destination any of its four maps names.
OutputSetup outputSetupFromSession(SessionOutputSetup setup) =>
    OutputSetup.fromMaps(
      level: setup.level,
      muted: setup.muted,
      mono: setup.mono,
      balance: setup.balance,
    );

/// The All tracks recorded-mix chain as an envelope string, or the manifest's
/// own "no chain" spelling (`''`) when the rig has no All tracks state at all
/// — so a default rig does not persist a redundant envelope, and the manifest
/// has ONE way to say "empty". Both spellings decode to the same empty enabled
/// envelope, and both reset a leftover chain on load.
String _encodedAllTracksChain(
  LooperRepository looper, {
  FxChainPersistence? projection,
}) {
  final live = looper.allTracksChainEnvelope();
  final chain =
      projection?.project(const FxAddress(stage: FxStage.allTracks), live) ??
      live;
  return chain == const FxChainEnvelope() ? '' : encodeFxChain(chain);
}

/// Gathers the same live chains into the models a
/// performance-capture arm snapshot records, plus the master-limiter state the
/// engine snapshot cannot read back. The rig — not settings — is the truth
/// being captured, exactly as in [chainsFromLooper]; the manifest keeps effects
/// structured (canonical JSON `daw_export` reads directly) rather than encoded,
/// so the chains cross the boundary as effect snapshots of that JSON — with
/// each stage's chain-enabled flag alongside, since a bypassed chain must
/// replay bypassed (R3).
PerformanceChains performanceChainsFromLooper(LooperRepository looper) {
  final laneChains = looper.allLaneChains();
  final inputs = {
    for (final track in looper.lastState.tracks)
      for (final (index, lane) in track.lanes.indexed)
        if (lane.hasContent && lane.recordedInput >= 0)
          (track.channel, index): lane.recordedInput,
  };
  return PerformanceChains(
    laneChains: [
      for (final MapEntry(:key, :value) in laneChains.entries)
        PerformanceLaneChain(
          channel: key.$1,
          lane: key.$2,
          effects: trackEffectsSnapshot(value.entries),
          chainEnabled: value.chainEnabled,
          input: inputs[key],
        ),
      for (final MapEntry(:key, value: input) in inputs.entries)
        if (!laneChains.containsKey(key))
          PerformanceLaneChain(
            channel: key.$1,
            lane: key.$2,
            effects: const [],
            input: input,
          ),
    ],
    monitors: [
      // Every CONFIGURED monitor, not just inputs carrying an FX chain —
      // same rule as [chainsFromLooper]: a dry-but-enabled monitor is part of
      // the rig the capture is documenting. As heard: both of a linked pair
      // play the pair's chain, as the log's effect changes describe it.
      for (final monitor in looper.monitorsAsHeard().values)
        PerformanceMonitorState(
          input: monitor.input,
          enabled: monitor.mode != MonitorMode.off,
          outputMask: monitor.outputMask,
          volume: monitor.volume,
          muted: monitor.muted,
          effects: trackEffectsSnapshot(monitor.effects),
          chainEnabled: monitor.chainEnabled,
        ),
    ],
    trackChains: [
      for (final entry in looper.allTrackChains().entries)
        PerformanceTrackChain(
          channel: entry.key,
          effects: trackEffectsSnapshot(entry.value.entries),
          chainEnabled: entry.value.chainEnabled,
        ),
    ],
    // One read path for the output stage, the same accessor
    // [chainsFromLooper] uses — two ways to read one piece of state at one
    // boundary would be free to drift.
    outputChains: [
      for (final entry in looper.allOutputChains().entries)
        PerformanceOutputChain(
          bus: entry.key,
          effects: trackEffectsSnapshot(entry.value.entries),
          chainEnabled: entry.value.chainEnabled,
        ),
    ],
    limiterEnabled: looper.limiterEnabled,
    limiterCeiling: looper.limiterCeiling,
  );
}

/// Maps a decoded session [bundle] into the looper-domain [SessionRig] the
/// looper repository applies, decoding the manifest's opaque chain strings back
/// into effect models. A lane with no decoded audio is dropped; a track left
/// with no lane is dropped whole.
SessionRig rigFromBundle(SessionBundle bundle) => SessionRig(
  baseLengthFrames: bundle.session.baseLengthFrames,
  tracks: _rigTracks(bundle),
  // Envelope-aware decode (R15): a v5+ manifest carries the chain envelope in
  // the opaque string; a v4-or-earlier bare-array chain decodes with every
  // level defaulted to enabled. The whole envelope reaches the rig — the flag
  // and the provenance marker restore with the entries, and any stage the
  // manifest does NOT describe is reset on apply, never inherited (R17).
  laneChains: {
    for (final chain in bundle.session.laneChains)
      (chain.channel, chain.lane): decodeFxChain(chain.encoded),
  },
  monitors: [
    for (final monitor in bundle.session.monitors)
      _rigMonitor(monitor, decodeFxChain(monitor.encoded)),
  ],
  // Current schema v9 carries every configured bus stage. An absent chain
  // resets that destination when the session replaces the live rig.
  trackChains: {
    for (final chain in bundle.session.trackChains)
      chain.channel: decodeFxChain(chain.encoded),
  },
  outputChains: {
    for (final chain in bundle.session.outputChains)
      chain.bus: decodeFxChain(chain.encoded),
  },
  // The required All tracks field also resets any old live chain when empty.
  allTracksChain: decodeFxChain(bundle.session.allTracksChain),
  // Looper mode + crown (schema v4, B5c) — session-level, so read straight
  // off the manifest rather than through `_rigTracks`.
  looperMode: bundle.session.looperMode,
  primaryTrack: bundle.session.primaryTrack,
  rhythmTracks: bundle.session.rhythmTracks,
  // Desired settings are independent of the audio tracks kept by _rigTracks.
  tempoBpm: bundle.session.tempoBpm,
  tempoSource: bundle.session.tempoSource,
  tsNum: bundle.session.tsNum,
  tsDen: bundle.session.tsDen,
  syncTempo: bundle.session.syncTempo,
  quantizeDiv: bundle.session.quantizeDiv,
  loopBars: bundle.session.loopBars,
  loopBeats: bundle.session.loopBeats,
  defaultOneShot: bundle.session.defaultOneShot,
  recordedTempoBpm: bundle.session.recordedTempoBpm,
  recordedLengthFrames: bundle.session.recordedLengthFrames,
  defaultFollowTempo: bundle.session.defaultFollowTempo,
  trackFollowTempoOverrides: bundle.session.trackFollowTempoOverrides,
  defaultPitchMode: bundle.session.defaultPitchMode,
  trackPitchModeOverrides: bundle.session.trackPitchModeOverrides,
  defaultLoopQuantize: bundle.session.defaultLoopQuantize,
  trackLoopQuantizeOverrides: bundle.session.trackLoopQuantizeOverrides,
  trackMonitorThrough: bundle.session.trackMonitorThrough,
  speed: bundle.session.speed,
  transposeBypass: bundle.session.transposeBypass,
  loopQuantizeBypass: bundle.session.loopQuantizeBypass,
  defaultLengthPresetBars: bundle.session.defaultLengthPresetBars,
  trackRecordTimingOverrides: bundle.session.trackRecordTimingOverrides,
  trackOverdubDecayOverrides: bundle.session.trackOverdubDecayOverrides,
  trackOneShotOverrides: bundle.session.trackOneShotOverrides,
  trackLengthPresetOverrides: bundle.session.trackLengthPresetOverrides,
  trackLevels: bundle.session.trackLevels,
  trackPans: bundle.session.trackPans,
  laneInputs: bundle.session.laneInputs,
  laneOutputs: bundle.session.laneOutputs,
  laneCounts: bundle.session.laneCounts,
  clickMode: bundle.session.clickMode,
  clickMask: bundle.session.clickOutputMask,
  clickVolume: bundle.session.clickVolume,
  countInBars: bundle.session.countInBars,
  recDub: bundle.session.recDub,
  autoRecord: bundle.session.autoRecord,
  recordTiming: bundle.session.recordTiming,
  overdubDecay: bundle.session.overdubDecay,
  // The monitors' pans: the repository derives them from these on apply,
  // with the console's pairs (SEG-204). Instruments load centred.
  inputPans: InputSetup(pan: bundle.session.inputPans)
      .withInstrumentsCentred()
      .pan,
  // The output setup (slice 3b), session-owned like the input pans.
  outputSetup: outputSetupFromSession(bundle.session.outputSetup),
);

/// The rig `New session` applies (plan D9): [live]'s settings and chains with
/// no tracks, no grid and no crown ([Session.forNewLoop]), mapped by the same
/// [rigFromBundle] an Open uses, so the two cannot disagree about a setting.
///
/// The transforms reset with the clear inside the apply: lane mutes go with
/// the tracks, Fade, Reverse and Transpose reset with the material
/// (`LE_CMD_RESET_TRANSFORMS`) and Speed with the last take. The Transpose
/// bypass outlives the takes, so the apply turns it off.
///
/// A [template] (#1513 D2) replaces the track chains of its channels with
/// its own and drops their lane chains; every other chain stays. The tracks
/// it sets inputs for (SEG-280) record exactly those, one per lane, and all
/// their lanes play to the outputs the first one had.
///
/// Without [keepSetup] the new session starts with no effects and no tempo
/// ([Session.forNewLoop]); a template's chains still go on its tracks.
SessionRig rigForNewLoop(
  Session live, {
  NewLoopTemplate? template,
  bool keepSetup = true,
}) {
  final channels = template?.trackChains.keys.toSet() ?? const <int>{};
  final inputs = template?.trackInputs ?? const <int, List<int>>{};
  final session = template == null
      ? live.forNewLoop(keepSetup: keepSetup)
      : live.forNewLoop(
          keepSetup: keepSetup,
          trackChains: [
            if (keepSetup)
              for (final chain in live.trackChains)
                if (!channels.contains(chain.channel)) chain,
            for (final entry in template.trackChains.entries)
              SessionTrackChain(
                channel: entry.key,
                encoded: encodeFxChain(entry.value),
              ),
          ],
          laneChains: [
            if (keepSetup)
              for (final chain in live.laneChains)
                if (!channels.contains(chain.channel)) chain,
          ],
          laneInputs: {
            for (final MapEntry(:key, :value) in live.laneInputs.entries)
              if (!inputs.containsKey(key.$1)) key: value,
            for (final MapEntry(key: channel, :value) in inputs.entries)
              for (final (lane, input) in value.indexed) (channel, lane): input,
          },
          laneOutputs: {
            for (final MapEntry(:key, :value) in live.laneOutputs.entries)
              if (!inputs.containsKey(key.$1)) key: value,
            for (final MapEntry(key: channel, :value) in inputs.entries)
              if (live.laneOutputs[(channel, 0)] case final outputs?)
                for (final lane in value.indexed) (channel, lane.$1): outputs,
          },
          laneCounts: {
            ...live.laneCounts,
            for (final MapEntry(key: channel, :value) in inputs.entries)
              channel: value.length,
          },
        );
  return rigFromBundle((
    session: session,
    laneStems: const {},
    heardStems: const {},
  ));
}

/// What [monitors] of a manifest say of how each input is heard.
Map<int, InputMonitor> monitorsFromSession(List<SessionMonitor> monitors) => {
  for (final monitor in monitors) monitor.input: _monitorFromSession(monitor),
};

InputMonitor _monitorFromSession(SessionMonitor monitor) {
  final chain = decodeFxChain(monitor.encoded);
  return InputMonitor(
    input: monitor.input,
    mode: _monitorMode(monitor),
    outputMask: monitor.outputMask,
    volume: monitor.volume,
    muted: monitor.muted,
    effects: chain.entries,
    chainEnabled: chain.chainEnabled,
  );
}

/// Projects one manifest monitor + its decoded chain into the rig's Input-stage
/// model. The monitor carries routing/mix of its own, so the envelope is
/// flattened onto it rather than nested (see [SessionRig]'s doc).
SessionRigMonitor _rigMonitor(SessionMonitor monitor, FxChainEnvelope chain) =>
    SessionRigMonitor(
      input: monitor.input,
      mode: _monitorMode(monitor),
      outputMask: monitor.outputMask,
      volume: monitor.volume,
      muted: monitor.muted,
      effects: chain.entries,
      chainEnabled: chain.chainEnabled,
    );

/// The gate a manifest monitor restores to.
///
/// An unknown name is corrupt current-schema data, not an alternate gate.
MonitorMode _monitorMode(SessionMonitor monitor) =>
    monitorModeFromName(monitor.mode) ??
    (throw FormatException('invalid monitor mode ${monitor.mode}'));

/// Builds the rig's tracks from [bundle], zipping each manifest lane with its
/// decoded PCM. A lane with no decoded audio is dropped; a track left with no
/// lane is dropped whole.
List<SessionRigTrack> _rigTracks(SessionBundle bundle) {
  final tracks = <SessionRigTrack>[];
  for (final track in bundle.session.tracks) {
    if (!track.fadeAmount.isFinite ||
        track.fadeAmount < 0 ||
        track.fadeAmount > 1) {
      throw const FormatException('invalid track Fade amount');
    }
    final lanes = <SessionRigLane>[];
    for (final lane in track.lanes) {
      final layers = bundle.laneStems[(track.channel, lane.lane)];
      if (layers == null || layers.isEmpty) continue;
      lanes.add(
        SessionRigLane(
          lane: lane.lane,
          layers: layers,
          volume: lane.volume,
          muted: lane.muted,
          outputMask: lane.outputMask,
          inputChannel: lane.inputChannel,
          pan: lane.pan,
          balance: lane.balance,
          recordedInput: lane.recordedInput,
          history: lane.history,
          heard: bundle.heardStems[(track.channel, lane.lane)] ?? const [],
        ),
      );
    }
    if (lanes.isNotEmpty) {
      tracks.add(
        SessionRigTrack(
          channel: track.channel,
          fadeAmount: track.fadeAmount,
          reversed: track.reversed,
          spanFrames: track.spanFrames,
          anchorLap: track.anchorLap,
          transposeSemitones: track.transposeSemitones,
          lanes: lanes,
        ),
      );
    }
  }
  return tracks;
}
