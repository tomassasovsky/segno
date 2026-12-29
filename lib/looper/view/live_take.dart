import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/capture_count.dart';
import 'package:segno/looper/view/live_playhead.dart';

/// A recording take and the grid its bars are counted on.
class TakeReading {
  /// Creates a [TakeReading].
  const new({
    required this.capture,
    required this.framesPerBar,
    required this.sampleRate,
    required this.estimateFramesPerBar,
  });

  /// The take.
  final TakeCapture capture;

  /// One bar in frames, or null with no grid.
  final double? framesPerBar;

  /// The engine's sample rate.
  final int sampleRate;

  /// One bar in frames at the beat analysis's estimate, or null with none.
  final double? estimateFramesPerBar;

  /// The take's count, as its figure shows it.
  CaptureCount get count => captureCountOf(
    capture,
    framesPerBar: framesPerBar,
    sampleRate: sampleRate,
    estimateFramesPerBar: estimateFramesPerBar,
  );

  /// The take's blocks, one per bar of [count].
  TakeBlocks get blocks => takeBlocksOf(
    capture,
    framesPerBar: framesPerBar,
    sampleRate: sampleRate,
    estimateFramesPerBar: estimateFramesPerBar,
  );
}

/// Builds from [channel]'s take as it records: everything that counts a take
/// reads it here, on one grid and one estimate, so a figure and the blocks
/// over it always agree.
///
/// A leaf on the live playheads: it rebuilds [builder] only when the value
/// [select] picks changes.
class LiveTake<T extends Object> extends StatelessWidget {
  /// Creates a [LiveTake].
  const new({
    required this.channel,
    required this.select,
    required this.builder,
    super.key,
  });

  /// The recording track's channel.
  final int channel;

  /// Picks this widget's value out of the take.
  final T Function(TakeReading take) select;

  /// Draws the widget for a value.
  final Widget Function(BuildContext context, T value) builder;

  @override
  Widget build(BuildContext context) {
    final (
      framesPerBar,
      sampleRate,
      tsNum,
    ) = context.select<LooperBloc, (double?, int, int)>((bloc) {
      final transport = bloc.state.transport;
      final sampleRate = bloc.state.status.sampleRate;
      return (transport.framesPerBar(sampleRate), sampleRate, transport.tsNum);
    });
    return LivePlayhead<T>(
      // The grid is part of the key: the selection reads it.
      key: ValueKey((channel, framesPerBar, sampleRate, tsNum)),
      select: (playhead) => select(
        TakeReading(
          capture: playhead.capture(channel),
          framesPerBar: framesPerBar,
          sampleRate: sampleRate,
          // The beat analysis's estimate, while a free first take records.
          estimateFramesPerBar: estimateFramesPerBar(
            playhead.tempoEstimateOf(channel),
            tsNum,
            sampleRate,
          ),
        ),
      ),
      builder: builder,
    );
  }
}
