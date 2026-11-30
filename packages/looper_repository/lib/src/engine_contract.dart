import 'package:segno_engine/segno_engine.dart' as engine;

/// Engine values the looper repository reads and writes.
///
/// Not exported. A typedef is a different declaration from the engine type:
/// it cannot be constructed, and it clashes wherever a library also imports
/// `segno_engine`. Callers import `segno_engine` and name that type. The
/// alias is the engine type, so a value read from a snapshot is the value
/// the repository returns.

/// Audibility of the click.
typedef ClickMode = engine.ClickMode;

/// The engine's answer to a command.
typedef EngineResult = engine.EngineResult;

/// Musical grid division.
typedef GridDivision = engine.GridDivision;

/// What one history entry represents.
typedef HistoryKind = engine.HistoryKind;

/// A lane's offline-render cache state.
typedef LaneCacheState = engine.LaneCacheState;

/// One length edit of a track.
typedef LengthEdit = engine.LengthEdit;

/// The five looper modes.
typedef LooperMode = engine.LooperMode;

/// Whether a looper-mode change can apply now.
typedef LooperModeGate = engine.LooperModeGate;

/// An action waiting for the shared count-in.
typedef PendingLaunchAction = engine.PendingLaunchAction;

/// What a tempo change does to pitch.
typedef PitchMode = engine.PitchMode;

/// Which recording-start edit was requested.
typedef RecordStartEditKind = engine.RecordStartEditKind;

/// When a record or overdub press takes effect.
typedef RecordTiming = engine.RecordTiming;

/// What a device reopen did with recorded material.
typedef ReopenOutcome = engine.ReopenOutcome;

/// The global playback speed.
typedef SpeedFactor = engine.SpeedFactor;

/// What a song-tempo change does to recorded tracks.
typedef TempoFollowState = engine.TempoFollowState;

/// Where the current tempo came from.
typedef TempoSource = engine.TempoSource;

/// A track's transport phase.
typedef TrackState = engine.TrackState;

/// One track's undo images and the live buffer.
typedef TrackHistory = engine.TrackHistory;

/// A track's stored and sounding transpose, in semitones.
typedef TransposePitch = engine.TransposePitch;

/// The linear gain of an input trim of [db].
double inputTrimGainOfDb(double db) => engine.inputTrimGainOfDb(db);

/// The input-trim step, in dB.
const double kInputTrimStepDb = engine.kInputTrimStepDb;

/// The highest input trim, in dB.
const double kMaxInputTrimDb = engine.kMaxInputTrimDb;

/// The lowest input trim, in dB.
const double kMinInputTrimDb = engine.kMinInputTrimDb;

/// Hardware channels the engine can open per direction.
const int kMaxChannels = engine.kMaxChannels;

/// Lanes one track can hold.
const int kMaxLanes = engine.kMaxLanes;

/// Inputs that can be monitored at once.
const int kMaxMonitoredInputs = engine.kMaxMonitoredInputs;

/// Output buses the engine can sum to.
const int kMaxOutputBuses = engine.kMaxOutputBuses;

/// Tracks the engine can hold.
const int kMaxTracks = engine.kMaxTracks;

/// Effect entries one chain can hold.
const int kTrackEffectMax = engine.kTrackEffectMax;

/// Parameter cells one effect entry can hold.
const int kTrackEffectParams = engine.kTrackEffectParams;
