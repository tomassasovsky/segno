/// Native low-latency duplex audio engine for Segno.
///
/// Exposes a typed Dart API (`AudioEngine`) over a hand-written miniaudio
/// looping core via FFI. The generated low-level bindings are intentionally not
/// exported — depend on `AudioEngine` and the value objects instead.
library;

export 'src/audio_device.dart' show AudioDevice;
export 'src/audio_engine.dart'
    show
        AudioEngine,
        BackingControl,
        ClockSync,
        EffectsControl,
        EngineAudition,
        EngineException,
        EngineLifecycle,
        EngineMetering,
        EnginePerformanceCapture,
        EnginePluginHosting,
        EngineResult,
        EngineRouting,
        EngineSelectedRender,
        InstrumentHost,
        InterfaceInputControl,
        LengthEdit,
        LooperModeControl,
        LooperTransport,
        MasterBusControl,
        MidiInputSink,
        MonitorControl,
        ReopenOutcome,
        ReopenResult,
        RequestAdmission,
        SessionIo,
        TempoControl,
        latencyLoopbackInput;
export 'src/audition.dart'
    show AuditionStart, AuditionState, kAuditionMaxSeconds;
export 'src/backing.dart'
    show
        AudioDecoder,
        AudioFileInfo,
        AudioLoadCancelled,
        AudioProbe,
        BackingEnd,
        BackingEndEvent,
        BackingState,
        BackingTransport,
        BackingTransportOp,
        DecodedAudio,
        DecodedAudioOwnership,
        DecodedAudioPayload;
export 'src/bounce.dart'
    show BounceGroup, BounceRecovery, BounceRequest, ImportRequest;
export 'src/clock_sync.dart';
export 'src/engine_config.dart' show EngineConfig, kMaxLoopSeconds;
export 'src/engine_snapshot.dart'
    show
        CallbackTelemetry,
        CallbackWindowStats,
        ClickMode,
        EngineSnapshot,
        FadeImage,
        FxWorkerStats,
        FxWorkersTelemetry,
        GridDivision,
        LaneSnapshot,
        LaneSource,
        LatencyState,
        LoopQuantize,
        LoopQuantizeNote,
        LoopQuantizeState,
        LooperMode,
        LooperModeGate,
        MonitorThrough,
        PendingLaunchAction,
        PerfStopReason,
        PitchMode,
        RecordStartEditKind,
        RecordTiming,
        SpeedFactor,
        TempoFollowState,
        TempoSource,
        TrackSnapshot,
        TrackState,
        TrackStop,
        TrackWait,
        TransposePitch,
        XrunKind,
        kMaxChannels,
        kMaxLanes,
        kMaxMonitoredInputs,
        kMaxOutputBuses,
        kMaxTracks;
export 'src/fx_draining.dart' show FxDraining;
export 'src/fx_fingerprint.dart' show FxFingerprint;
export 'src/fx_recipe.dart'
    show FxOwner, FxRackEdge, FxRecipe, FxRecipeSlot, fxInstanceId;
export 'src/held_image.dart'
    show HeldBusy, HeldFrames, HeldGone, HeldImage, HeldImageGone, HeldRead;
export 'src/history_entry.dart' show HistoryEntry, HistoryKind, TrackHistory;
export 'src/instruments.dart'
    show
        InstrumentDevice,
        InstrumentEffect,
        InstrumentEffectSound,
        InstrumentEffectValues,
        InstrumentNoteEffect,
        InstrumentNoteEffectValues,
        InstrumentPad,
        InstrumentRackChain,
        InstrumentRange,
        InstrumentRemap,
        InstrumentRoute,
        InstrumentSampleWarp,
        InstrumentSampleZone,
        InstrumentsSnapshot,
        MidiCaptureHandle,
        MidiInputSnapshot,
        MidiRemapKind,
        PadSample,
        SampleWarpMode,
        SampleWarpRepeat,
        kImpulsePadFields,
        kInstrumentEffectsMax,
        kInstrumentSourceBase,
        kMaxChordNotes,
        kMaxInstrumentRemaps,
        kMaxInstruments,
        kMaxMidiPorts,
        kMaxRemapNotes,
        kMaxSources,
        kNoteEffectsMax,
        kPadsMax,
        kRackChainsMax,
        kRackReturnsMax,
        kSamplerFramesMax,
        kSamplerMarkersMax,
        kSamplerWarpPointsMax,
        kSamplerZoneSettings,
        kSamplerZonesMax,
        kWavetableFrame,
        kWavetableFramesMax;
export 'src/interface_inputs.dart'
    show
        InterfaceControl,
        InterfaceInputInfo,
        InterfaceInputsInfo,
        InterfaceInputsState,
        PhantomSwitchInfo;
export 'src/lane_cache.dart' show LaneCacheState;
export 'src/loopback_info.dart' show LoopbackInfo, LoopbackKind;
export 'src/midi_client.dart'
    show
        MidiBindings,
        MidiClient,
        MidiException,
        MidiInputPort,
        OpenMidiCapture,
        OpenMidiCaptures,
        openNativeMidiClient;
export 'src/midi_output_client.dart' hide NativeMidiOutputBindings;
export 'src/mix_settings.dart'
    show
        EngineMixSettings,
        OutputMix,
        RecordImage,
        StereoMix,
        inputTrimGainOfDb,
        kInputTrimStepDb,
        kMaxInputTrimDb,
        kMinInputTrimDb;
export 'src/mock_audio_decoder.dart' show MockAudioDecoder, MockAudioFile;
export 'src/mock_audio_engine.dart' show MockAudioEngine, MockPluginSlotHandle;
export 'src/native_audio_decoder.dart' show DecodeRunner, NativeAudioDecoder;
export 'src/native_audio_engine.dart'
    show NativeAudioEngine, PumpedNativeEngine;
export 'src/output_fx_snapshot.dart';
export 'src/perf_target.dart' show PerfTarget;
export 'src/performance_render_progress.dart'
    show PerformanceRenderProgress, PerformanceRenderTrackStatus;
export 'src/plugin_descriptor.dart'
    show
        PluginDescriptor,
        PluginFormat,
        PluginParamInfo,
        PluginScanProgress,
        PluginSlotHandle;
export 'src/recorded_rate.dart' show RecordedRate;
export 'src/selected_render.dart'
    show
        RenderAdmission,
        RenderJobState,
        RenderJobStatus,
        RenderMeasurement,
        RenderMethod,
        RenderPlan,
        RenderRequest,
        RenderTails,
        RenderTarget,
        renderTracksOfMask;
export 'src/simulated_clock_sync.dart' show SimulatedClockSync;
export 'src/simulated_instruments.dart'
    show SimulatedInstruments, SimulatedVoice;
export 'src/simulated_listening_copy.dart' show SimulatedListeningCopy;
export 'src/simulated_remake.dart' show SimulatedRemake;
export 'src/storage_io.dart'
    show
        DartIoEntries,
        FileDigest,
        FileDigested,
        FileMissing,
        FileTruncated,
        FileUnreadable,
        NativeStorageIo,
        RenameOutcome,
        StorageDigest,
        StorageIo;
export 'src/synth_catalogue.dart'
    show
        SynthCatalogue,
        SynthFamily,
        SynthParamInfo,
        SynthParamUnit,
        SynthPatch,
        kSynthFamilyParams,
        kSynthPatches;
export 'src/track_effect.dart'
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
        FxRackPath,
        PluginEffect,
        PluginRef,
        TrackEffect,
        TrackEffectType,
        canonicalEffectParams,
        decodeTrackEffects,
        encodeTrackEffects,
        fxPreCount,
        kFxLevelMax,
        kPluginFxCode,
        kTrackEffectMax,
        kTrackEffectParams;
export 'src/volume_space.dart' show VolumeSpace;
