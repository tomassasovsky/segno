/// Repository layer for the Segno looper: owns the audio engine and projects
/// its snapshots into looper domain models.
library;

export 'package:audio_values/audio_values.dart'
    show
        ClickMode,
        EngineResult,
        FirstLoopEnd,
        GridDivision,
        HistoryEntry,
        HistoryKind,
        LoopQuantize,
        LoopQuantizeNote,
        LooperMode,
        MissingBeat,
        MonitorThrough,
        PitchMode,
        RecordTiming,
        RecordedAudio,
        RecordedSamples,
        SpeedFactor,
        StopInTracks,
        TempoSource,
        TrackHistory,
        TrackStart,
        TrackState,
        TrackStop;

// Domain audio-config models replace the engine's raw config/device types in
// the UI. The engine-typed boundary mappers stay package-internal (not shown).
export 'src/fx_chain_lookup.dart';
export 'src/looper_repository.dart' hide resolvedPrimaryTrack;
export 'src/models/audio_apply_result.dart';
export 'src/models/audio_config.dart'
    show
        AudioDevice,
        EngineConfig,
        LatencyState,
        LoopbackInfo,
        LoopbackKind,
        kWarmUpBufferFrames;
export 'src/models/bounce.dart';
export 'src/models/callback_window.dart';
export 'src/models/clock_sync.dart';
export 'src/models/engine_reopened.dart';
export 'src/models/engine_status.dart';
// The stage-addressed FX model (FX v3 part 3a): the four-stage address + its
// canonical JSON (R19), the chain wire envelope (R13/R15), and the stable
// per-slot id minting helpers (A9).
export 'src/models/fx_address.dart' show FxAddress, FxStage;
export 'src/models/fx_chain_envelope.dart'
    show
        FxChainEnvelope,
        FxChainMeta,
        concatenateInheritedChains,
        decodeFxChain,
        encodeFxChain;
// The accepted chain is a run of RACKS; the engine's is a flat run of entries.
// This is the one place that turns the second into the first, plus the pure
// transforms every rack surface (rename, reorder, remove, channels, Pre/Post)
// applies before handing the chain back to a repository setter.
export 'src/models/fx_chain_group.dart' hide fxRackEdges;
export 'src/models/fx_cost.dart';
export 'src/models/fx_module_build.dart';
export 'src/models/fx_preset_additions.dart';
export 'src/models/fx_reach.dart';
export 'src/models/fx_slot_ids.dart'
    show SlotIds, withFreshSlotIds, withMintedSlotIds;
export 'src/models/fx_user_preset.dart';
export 'src/models/input_monitor.dart';
export 'src/models/input_setup.dart';
export 'src/models/interface_inputs.dart' hide interfaceInputsFromEngine;
export 'src/models/lane.dart';
export 'src/models/latency_result.dart';
export 'src/models/live_source.dart';
export 'src/models/loop_note.dart';
export 'src/models/looper_mode_mismatch.dart';
export 'src/models/looper_state.dart';
export 'src/models/looper_values.dart';
export 'src/models/meter_levels.dart';
export 'src/models/mix_settings_snapshot.dart';
export 'src/models/output_setup.dart';
export 'src/models/playhead.dart';
export 'src/models/plugin_descriptor.dart'
    show PluginDescriptor, PluginFormat, PluginParamInfo, PluginScanProgress;
export 'src/models/selected_render.dart';
export 'src/models/session_rig.dart';
export 'src/models/track.dart';
// Domain effect models replace the engine's raw effect types in the UI. The
// engine-typed boundary mappers stay package-internal; a chain handed to the
// performance repository's arm snapshot crosses as `EffectSnapshot`s
// (`trackEffectsSnapshot`).
export 'src/models/track_effect.dart'
    show
        BuiltInEffect,
        FxChannelInput,
        FxChannelOutput,
        FxChannels,
        FxParamCurve,
        FxParamInfo,
        FxParamOff,
        FxParamUnit,
        FxPlacement,
        FxRack,
        PluginEffect,
        PluginRef,
        TrackEffect,
        TrackEffectType,
        decodeTrackEffects,
        encodeTrackEffects,
        fxChainFingerprint,
        fxPreCount,
        partitionByPlacement,
        trackEffectsSnapshot;
export 'src/models/track_import.dart';
export 'src/models/transport_state.dart';
export 'src/models/tuner_reading.dart';
// Plugin discovery: the async scan driver + its cache. PluginDescriptor itself
// is exported above with the other domain models.
export 'src/plugin_catalog.dart'
    show PluginCacheKey, PluginCatalog, PluginCatalogCache, PluginFileStat;
export 'src/render_job.dart';

/// The iteration ceiling for the structural output gate's bootstrap reapply
/// scan.
///
/// The output count is device-dependent and unknown at bootstrap, and the gate
/// is default-on (only explicitly-disabled outputs are persisted), so no exact
/// bound is needed for correctness. This is only how far the bootstrap reapply
/// scans the `output_enabled.$out` keys. It is its own number: the monitor
/// reapply scans every hardware input (32, `kMaxChannels`) since slice 3, and
/// outputs have nothing to do with what the monitor
/// path covers. A stored off-state for an output beyond the current device's
/// channel count is ignored by the engine and never corrupts routing.
const int kMaxOutputs = 8;
