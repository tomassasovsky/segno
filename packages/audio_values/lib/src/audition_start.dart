import 'package:audio_values/src/engine_result.dart';
import 'package:meta/meta.dart';

/// The longest preview the audition voice plays, in seconds of source audio:
/// a longer file plays its first [kAuditionMaxSeconds] and says so
/// ([AuditionStart.truncated]).
const int kAuditionMaxSeconds = 120;

/// What starting a preview did.
@immutable
class AuditionStart {
  /// Creates an [AuditionStart].
  const new({
    required this.result,
    this.frames = 0,
    this.rate = 0,
    this.sourceRate = 0,
    this.truncated = false,
    this.cancelled = false,
  });

  /// [EngineResult.ok] when the preview starts at the next block. Otherwise
  /// the decode's or the start's refusal: [EngineResult.invalid] for a
  /// missing, unreadable or unsupported file, [EngineResult.notRunning] with
  /// no configured engine, [EngineResult.alreadyRunning] while a performance
  /// capture is armed, [EngineResult.notReady] when the retry also found the
  /// voice busy.
  final EngineResult result;

  /// The preview's length in frames at the engine's rate; 0 on a refusal.
  final int frames;

  /// The engine's rate, which [frames] count at; 0 on a refusal. Not
  /// [sourceRate]: the decoder converts.
  final int rate;

  /// The file's own sample rate (the decoder converts it); 0 when unread.
  final int sourceRate;

  /// Whether the file is longer than [kAuditionMaxSeconds] and only its
  /// first [kAuditionMaxSeconds] play.
  final bool truncated;

  /// Whether the caller withdrew the start while it decoded, so it never
  /// reached the voice. The [result] is then [EngineResult.invalid].
  final bool cancelled;

  @override
  bool operator ==(Object other) =>
      other is AuditionStart &&
      other.result == result &&
      other.frames == frames &&
      other.rate == rate &&
      other.sourceRate == sourceRate &&
      other.truncated == truncated &&
      other.cancelled == cancelled;

  @override
  int get hashCode =>
      Object.hash(result, frames, rate, sourceRate, truncated, cancelled);
}
