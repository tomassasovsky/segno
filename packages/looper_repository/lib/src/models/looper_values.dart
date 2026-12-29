import 'package:equatable/equatable.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

/// Which recording-start edit was requested.
enum RecordStartEditKind {
  /// Count-in edits cancel countdowns, including a same-value edit.
  countIn,

  /// Sound-on cancels countdowns; Sound-off cancels waiting signal arms.
  sound,

  /// Startup or session restoration clears recording-start transients.
  restore,
}

/// What a song-tempo change does to recorded tracks.
enum TempoFollowState {
  /// Nothing recorded uses the tempo: it changes freely.
  free,

  /// A change retimes the recorded tracks that follow the tempo.
  retimes,

  /// Locked: the loop has no bar grid to follow.
  noGrid,

  /// Locked: no track follows the tempo.
  noFollower,

  /// Locked while a track records, overdubs, is armed, or a count-in runs.
  busy,
}

/// What a track with Quantize sounds (SEG-306).
enum LoopQuantizeState {
  /// The take as recorded: Quantize is off or bypassed, or the loop has no
  /// beat to move notes to.
  asPlayed,

  /// The corrected copy for the setting in force is still to come.
  preparing,

  /// The corrected copy sounds.
  corrected,
}

/// A track's stored and sounding transpose, in semitones.
typedef TransposePitch = ({int stored, int effective});

/// Whether a looper-mode change can apply now.
enum LooperModeGate {
  /// The change applies as posted.
  open,

  /// A take or an overdub is being captured, or a count-in runs.
  capturing,

  /// An armed action has neither fired nor been cancelled.
  queued,

  /// The recorded spans do not fit the target mode.
  spans,

  /// Loops are playing: the change stops them first.
  playing,
}

/// What stands between the rig and a looper mode, and the tracks behind it.
final class LooperModeBlock extends Equatable {
  /// A [gate] and the [channels] that cause it.
  const new(this.gate, {this.channels = const []});

  /// What the change would do right now.
  final LooperModeGate gate;

  /// The tracks behind [gate], lowest first. For [LooperModeGate.spans] the
  /// fewest tracks whose clearing lets the mode take the recorded lengths;
  /// for [LooperModeGate.capturing] the tracks recording or overdubbing
  /// (none while a count-in runs); for [LooperModeGate.queued] the tracks
  /// with an armed action. Empty for an open or playing gate.
  final List<int> channels;

  @override
  List<Object?> get props => [gate, channels];
}

/// An action waiting for the shared count-in.
enum PendingLaunchAction {
  /// Starts a fresh recording.
  record,

  /// Resumes existing audio.
  play,

  /// Starts an overdub over existing audio.
  overdub,
}

/// How a track stops when it is stopped alone (Track stop).
enum TrackStop {
  /// At once.
  now,

  /// At the end of the pass it plays.
  end,

  /// Faded out.
  fade,
}

/// The start or the stop that waits on a track.
enum TrackWait {
  /// A Play waits for the loop's next top.
  start,

  /// A stop waits for the end of the track's pass.
  end,

  /// A stop fades the track out.
  fade,
}

/// One coherent Fade envelope and its material identity.
class FadeImage extends Equatable {
  /// Creates one coherent envelope image.
  const new({
    this.amount = 1,
    this.target = 1,
    this.fullTravelSeconds = 0,
    this.lifetime = 0,
    this.generation = 0,
  });

  /// Current multiplier, independent of saved Mixer gain.
  final double amount;

  /// Destination multiplier.
  final double target;

  /// Seconds for a full traversal; zero denotes a stationary image.
  final double fullTravelSeconds;

  /// Native configuration identity.
  final int lifetime;

  /// Native recorded-material identity within that configuration.
  final int generation;

  /// Fading or faded below full level.
  bool get attenuated => amount < 1 || amount != target;

  @override
  List<Object?> get props => [
    amount,
    target,
    fullTravelSeconds,
    lifetime,
    generation,
  ];
}

/// One length edit of a track.
enum LengthEdit {
  /// Repeats the material: twice the length.
  doubled,

  /// Keeps the first half.
  firstHalf,

  /// Keeps the last half.
  lastHalf,
}

/// What a device reopen did with recorded material.
enum ReopenOutcome {
  /// Loops, history and Fade envelopes kept.
  retained,

  /// The device negotiated a different sample rate.
  clearedRate,

  /// The requested loop cap differs from the buffers the material lives in.
  clearedCap,

  /// Retained, except the tracks named by the reopen.
  retainedPartial;

  /// Whether any recorded material survived the reopen.
  bool get keepsMaterial =>
      this == ReopenOutcome.retained || this == ReopenOutcome.retainedPartial;
}

/// A lane's offline-render cache state.
enum LaneCacheState {
  /// No valid entry; the lane is processed live.
  live,

  /// A render for the lane's current cache key is in flight.
  rendering,

  /// A published entry matches the current key.
  cached,

  /// The last render failed and will be retried.
  failedRetrying,

  /// The lane stays live until its chain or loop changes.
  gaveUp,
}

/// The input-trim step, in dB.
const double kInputTrimStepDb = engine.kInputTrimStepDb;

/// The highest input trim, in dB.
const double kMaxInputTrimDb = engine.kMaxInputTrimDb;

/// The lowest input trim, in dB.
const double kMinInputTrimDb = engine.kMinInputTrimDb;

/// Hardware channels the engine can open per direction.
const int kMaxChannels = engine.kMaxChannels;

/// The source index of instrument slot 0 (#1197): slot `k` is source
/// `kInstrumentSourceBase + k` wherever a source is named.
const int kInstrumentSourceBase = engine.kInstrumentSourceBase;

/// The size of the source index space: the device channels
/// `[0, kMaxChannels)` and the instrument slots
/// `[kInstrumentSourceBase, kMaxSources)`. Lane inputs, live monitors and
/// input pan take any source; trim and stereo pairs stay physical.
const int kMaxSources = engine.kMaxSources;

/// Lanes one track can hold.
const int kMaxLanes = engine.kMaxLanes;

/// Output buses the engine can sum to.
const int kMaxOutputBuses = engine.kMaxOutputBuses;

/// Tracks the engine can hold.
const int kMaxTracks = engine.kMaxTracks;

/// Effect entries one chain can hold.
const int kTrackEffectMax = engine.kTrackEffectMax;
