import 'package:audio_values/audio_values.dart';
import 'package:equatable/equatable.dart';
import 'package:meta/meta.dart';

/// How long an audio file is.
@immutable
class TrackImportLength extends Equatable {
  /// Creates a [TrackImportLength].
  const new({required this.sampleRate, required this.frames});

  /// The file's own sample rate.
  final int sampleRate;

  /// Its length, at [sampleRate].
  final int frames;

  /// Its length in seconds.
  double get seconds => frames / sampleRate;

  /// Its length once converted to [rate], as the decoder rounds it.
  int framesAt(int rate) => frames * rate ~/ sampleRate;

  /// The tempo that makes it [bars] whole bars of [beatsPerBar].
  double bpmFor(int bars, {required int beatsPerBar}) =>
      60 * bars * beatsPerBar / seconds;

  @override
  List<Object?> get props => [sampleRate, frames];
}

/// An audio file an import can read: where it is and how long it is.
class TrackImportFile extends TrackImportLength {
  /// Creates a [TrackImportFile].
  const new({
    required this.path,
    required super.sampleRate,
    required super.frames,
  });

  /// Where the file is.
  final String path;

  @override
  List<Object?> get props => [path, ...super.props];
}

/// How an imported file is timed against the rig.
sealed class TrackImportTiming extends Equatable {
  const new();

  @override
  List<Object?> get props => [];
}

/// The file is [bars] bars, and the loop takes its tempo.
class FileTempoTiming extends TrackImportTiming {
  /// Creates a [FileTempoTiming].
  const new({required this.bars}) : assert(bars > 0, 'a file has bars');

  /// The bars in the file, as the player counted them.
  final int bars;

  @override
  List<Object?> get props => [bars];
}

/// The file is [bars] bars, stretched to the loop's tempo at its own pitch.
class AdaptTiming extends TrackImportTiming {
  /// Creates an [AdaptTiming].
  const new({required this.bars}) : assert(bars > 0, 'a file has bars');

  /// The bars in the file, as the player counted them.
  final int bars;

  @override
  List<Object?> get props => [bars];
}

/// The file keeps its length and pitch.
class UnchangedTiming extends TrackImportTiming {
  /// Creates an [UnchangedTiming].
  const new();
}

/// Why the rig as it is cannot take a file.
enum TrackImportRefusal {
  /// No audio device runs.
  notRunning,

  /// The destination holds audio, or is about to.
  trackNotEmpty,

  /// An external MIDI clock owns the tempo: a file can only adapt to it.
  externalClock,

  /// The external MIDI clock is not steady yet, or is lost.
  clockNotSynced,

  /// The take that defines the loop is still being recorded.
  loopRecording,

  /// Other tracks keep their timing, and the file has another tempo.
  otherTiming,

  /// The bar count gives a tempo outside 30 to 300 BPM.
  tempoRange,

  /// There is no tempo to adapt the file to.
  noTempo,

  /// The loop's tempo is less than half or more than twice the file's.
  tooFar,

  /// The file is longer than the longest span the loop allows.
  longerThanLoop,

  /// The take would be longer than the player's maximum loop length.
  overMaximum,
}

/// What an import would do to the rig as it is now.
@immutable
class TrackImportCheck extends Equatable {
  /// It fits: the take is [frames] long at the engine's rate, [seconds].
  const new fits({required this.frames, required this.seconds})
    : refusal = null;

  /// It does not, because of [refusal].
  const new refused(TrackImportRefusal this.refusal) : frames = 0, seconds = 0;

  /// Why not; null when it fits.
  final TrackImportRefusal? refusal;

  /// The take's length, silence after a shorter file included.
  final int frames;

  /// [frames] in seconds.
  final double seconds;

  @override
  List<Object?> get props => [refusal, frames, seconds];
}

/// How an import ended.
sealed class TrackImportOutcome extends Equatable {
  const new();

  @override
  List<Object?> get props => [];
}

/// The file is on its track, stopped.
class TrackImportLanded extends TrackImportOutcome {
  /// Creates a [TrackImportLanded].
  const new();
}

/// The player cancelled it; nothing changed.
class TrackImportCancelled extends TrackImportOutcome {
  /// Creates a [TrackImportCancelled].
  const new();
}

/// The rig could not take it; nothing changed.
class TrackImportRefused extends TrackImportOutcome {
  /// Creates a [TrackImportRefused].
  const new(this.refusal);

  /// Why.
  final TrackImportRefusal refusal;

  @override
  List<Object?> get props => [refusal];
}

/// It failed; nothing changed.
class TrackImportFailed extends TrackImportOutcome {
  /// Creates a [TrackImportFailed].
  const new(this.result);

  /// The file's failure ([EngineResult.unsupported], [EngineResult.invalid],
  /// [EngineResult.tooLong]), too little memory ([EngineResult.capacity]), or
  /// the engine's answer when the rig changed on the way
  /// ([EngineResult.notReady], [EngineResult.tracksChanged]).
  final EngineResult result;

  @override
  List<Object?> get props => [result];
}
