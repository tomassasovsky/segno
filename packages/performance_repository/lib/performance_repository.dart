/// Owns the performance-recording capture lifecycle for Segno: arming and
/// disarming the audio engine, snapshotting settled lanes and monitor/master
/// state, finalizing the take's float WAV parts, and assembling the
/// `{documents}/exports/<slug>/` bundle.
library;

export 'package:audio_values/audio_values.dart'
    show AuditionStart, EffectSnapshot, EngineResult, TrackState;
// The DAW project's tracks, as [PerformanceRepository.writeDawProject]
// returns them, the Live Project folder it makes in a take, and the pedals of a
// take as [PerformanceRepository.readPedals] returns them.
export 'package:daw_export/daw_export.dart'
    show
        DawGroup,
        DawTrack,
        DawTrackKind,
        RecordedPedal,
        TakeInputPedals,
        TakeLanePedals,
        TakeSourcePedals,
        TakeTrackPedals,
        liveProjectInfoFolder;

export 'src/drive_take.dart' show RecordingDrive;
export 'src/models/arm_refusal.dart';
export 'src/models/capture_readings.dart';
export 'src/models/capture_summary.dart';
export 'src/models/perf_stop_reason.dart';
export 'src/models/performance_chains.dart';
export 'src/models/performance_manifest.dart';
export 'src/models/performance_names.dart';
export 'src/models/recording_format.dart';
export 'src/models/remade_sound.dart';
export 'src/models/saved_audio.dart';
export 'src/models/track_remake.dart';
export 'src/models/unfinalized_capture.dart';
export 'src/performance_capture_status.dart';
export 'src/performance_exception.dart';
export 'src/performance_repository.dart';
export 'src/performance_slug.dart';
