import 'package:meta/meta.dart';

/// Capture frames, `from` included and `to` not.
typedef FrameRange = ({int from, int to});

/// A take as loops and tracks over time: what a grid of loops by tracks draws.
///
/// Every frame counts from the start of the take, as in its stems.
@immutable
class TakeTimeline {
  /// Creates a [TakeTimeline].
  const new({
    required this.sampleRate,
    required this.frames,
    required this.logVersion,
    required this.loops,
    required this.noLoops,
    required this.tracks,
    required this.inputs,
  });

  /// Frames per second.
  final int sampleRate;

  /// The take's length.
  final int frames;

  /// The version of the take's `events.log`, or `null` without a readable one.
  final int? logVersion;

  /// Each pass of the shared loop, in order. They need not cover the take:
  /// what comes before the first loop, while everything is stopped, and of a
  /// loop the take began or went on inside, is in none.
  final List<TakeLoop> loops;

  /// Why [loops] is empty, or `null` when it is not.
  final NoLoopsReason? noLoops;

  /// The tracks that held a loop in the take, by channel.
  final List<TakeTrack> tracks;

  /// The sources recorded as heard beside the loops, in order.
  final List<TakeInput> inputs;
}

/// Why a take has no loops to lay out.
enum NoLoopsReason {
  /// The take has no readable `events.log`.
  noLog,

  /// The log is from before loop tops were in it.
  logTooOld,

  /// The log is from a newer Segno than this reader knows.
  logTooNew,

  /// Every track ran at its own length (Free and Song).
  ownLengths,

  /// No shared loop began in the take.
  noLoop,
}

/// One pass of the shared loop.
@immutable
class TakeLoop {
  /// Creates a [TakeLoop].
  const new({
    required this.start,
    required this.length,
    required this.fullLength,
    required this.num,
    required this.den,
    required this.bpm,
    required this.bars,
  });

  /// The frame the loop starts on.
  final int start;

  /// The frames it ran: fewer than [fullLength] when a stop or the end of the
  /// take cut it, and another count when a tempo or length change caught it.
  final int length;

  /// The frames of a whole pass, as the loop was when this one began.
  final int fullLength;

  /// Beats in a bar.
  final int num;

  /// The note that is one beat.
  final int den;

  /// Beats a minute as the loop ran, or `null` when no tempo was set: [num]
  /// and [den] say nothing about the music then.
  final double? bpm;

  /// The bars of a whole pass, or `null` when it is not a whole number of them
  /// or no tempo was set.
  final int? bars;
}

/// A looper track in a take.
@immutable
class TakeTrack {
  /// Creates a [TakeTrack].
  const new({
    required this.channel,
    required this.name,
    required this.lanes,
    required this.playing,
    required this.sounding,
  });

  /// Zero based, as in the stems' file names.
  final int channel;

  /// The player's name for it, or `Track N`.
  final String name;

  /// Its lanes, by index.
  final List<TakeLane> lanes;

  /// The place that all of its [lanes] have, or null when they are apart.
  double? get pan => switch (lanes) {
    [TakeLane(:final pan), ...final others]
        when others.every((lane) => (lane.pan - pan).abs() < 1e-6) =>
      pan,
    _ => null,
  };

  /// When its loop ran, heard or not. Empty when the log cannot tell.
  final List<FrameRange> playing;

  /// When its loop ran and could be heard: some lane not muted, and no other
  /// track alone. A level turned down to nothing still counts.
  final List<FrameRange> sounding;
}

/// One lane of a [TakeTrack].
@immutable
class TakeLane {
  /// Creates a [TakeLane].
  const new({required this.lane, required this.pan});

  /// Zero based, as in the stems' file names.
  final int lane;

  /// Its place from -1 (left) to 1 (right) when the track first played. No
  /// stem has it.
  final double pan;
}

/// A source recorded as heard beside the loops.
@immutable
class TakeInput {
  /// Creates a [TakeInput].
  const new({
    required this.input,
    required this.name,
    this.sounding = const [],
    this.hasPedals = false,
  });

  /// Zero based, as in the `input-<n>` file names; from 32 up, an instrument.
  final int input;

  /// The player's name for it, or `Input N` or `Instrument N`.
  final String name;

  /// When it was heard. Empty as well when the take does not say.
  final List<FrameRange> sounding;

  /// Whether the take has all of its pedals and its clean recording, so that
  /// the console can make it again with others.
  final bool hasPedals;
}
