/// Session persistence for Segno: the `.segno` bundle catalog (ids, names,
/// one-level folders), save/load, and the mixdown + stems exports of a saved
/// bundle.
library;

export 'package:audio_values/audio_values.dart'
    show
        AuditionStart,
        BackingEnd,
        ClickMode,
        EngineResult,
        GridDivision,
        HistoryEntry,
        HistoryKind,
        LoopQuantize,
        LoopQuantizeNote,
        LooperMode,
        MonitorThrough,
        PitchMode,
        RecordTiming,
        RecordedAudio,
        RecordedSamples,
        SpeedFactor,
        TempoSource,
        TrackHistory;

export 'src/models/audition_state.dart';
export 'src/models/session.dart';
export 'src/models/session_audio_repair.dart';
export 'src/models/session_instruments.dart';
export 'src/models/session_mixdown.dart';
export 'src/models/session_preview.dart';
export 'src/models/session_summary.dart';
export 'src/models/setlist.dart';
export 'src/session_controls.dart';
export 'src/session_exception.dart';
export 'src/session_id.dart';
export 'src/session_migration.dart'
    show
        SessionConversion,
        SessionConversionChange,
        SessionMigrationContext,
        SessionMigrationStep,
        decodeSessionManifest,
        oldestConvertibleSessionVersion,
        sessionMigrationSteps;
export 'src/session_name.dart';
export 'src/session_repository.dart';
