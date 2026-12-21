import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/capture_count.dart';
import 'package:segno/looper/view/capture_count_words.dart';
import 'package:segno/looper/view/live_playhead.dart';
import 'package:segno/theme/theme.dart';

/// A recording track's count on its column (#1936, SEG-229): `2 / 4 bars`
/// toward a target, `3 bars so far` on a take only a press ends, or `0:07` on
/// a take with no bar grid (a first take with no tempo). The figure in
/// [figureStyle], the unit after it in [unitStyle].
///
/// A leaf on the live playheads, like `TrackBarSegments`: the take's frames
/// move on every poll, so this follows them itself and rebuilds only when the
/// bar or the second it shows changes.
class TrackCaptureCount extends StatelessWidget {
  /// Creates a [TrackCaptureCount].
  const new({
    required this.channel,
    required this.figureStyle,
    required this.unitStyle,
    super.key,
  });

  /// The recording track's channel.
  final int channel;

  /// The figure's style, the bars slot's own.
  final TextStyle figureStyle;

  /// The unit's style, the bars slot's own.
  final TextStyle unitStyle;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tsNum = context.select<LooperBloc, int>(
      (bloc) => bloc.state.transport.tsNum,
    );
    final (framesPerBar, sampleRate) = context
        .select<LooperBloc, (double?, int)>((bloc) {
          final sampleRate = bloc.state.status.sampleRate;
          return (bloc.state.transport.framesPerBar(sampleRate), sampleRate);
        });
    return LivePlayhead<CaptureCount>(
      // The grid is part of the key: the selection reads it.
      key: ValueKey((channel, framesPerBar, sampleRate, tsNum)),
      select: (playhead) => captureCountOf(
        playhead.capture(channel),
        framesPerBar: framesPerBar,
        sampleRate: sampleRate,
        // The beat analysis's estimate, while a free first take records.
        estimateFramesPerBar: estimateFramesPerBar(
          playhead.tempoEstimateOf(channel),
          tsNum,
          sampleRate,
        ),
      ),
      builder: (context, count) {
        final (figure, unit) = takeCountWords(l10n, count);
        return CountFigure(
          key: Key('tracks_capture_$channel'),
          figure: figure,
          unit: unit,
          figureStyle: figureStyle,
          unitStyle: unitStyle,
        );
      },
    );
  }
}

/// A take's count as a column shows it, figure and unit: an open-ended take
/// counts the bars it has so far (the board's "bars so far"), a take toward a
/// target names its target, and a take with no bar grid shows its time.
(String, String) takeCountWords(AppLocalizations l10n, CaptureCount count) {
  final words = captureCountWords(l10n, count);
  final unit = count.ofBars > 0 || words.unit.isEmpty
      ? words.unit
      : l10n.stageBarsSoFarUnit(count.bar > 0 ? count.bar : count.approxBars);
  return (words.figure, unit);
}

/// A count as the boards set it: the figure bold and white, its unit after
/// it in grey (`<b>4</b> bars`), sharing a baseline.
class CountFigure extends StatelessWidget {
  /// Creates a [CountFigure].
  const new({
    required this.figure,
    required this.unit,
    required this.figureStyle,
    required this.unitStyle,
    super.key,
  });

  /// The figure.
  final String figure;

  /// The unit, or empty for none.
  final String unit;

  /// The figure's style.
  final TextStyle figureStyle;

  /// The unit's style.
  final TextStyle unitStyle;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    // Both parts give way on a column too narrow for them, the unit first,
    // rather than overflow.
    builder: (context, constraints) => Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: constraints.maxWidth),
          child: AppText(
            figure,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: figureStyle,
          ),
        ),
        if (unit.isNotEmpty)
          Flexible(
            child: AppText(
              ' $unit',
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: unitStyle,
            ),
          ),
      ],
    ),
  );
}
