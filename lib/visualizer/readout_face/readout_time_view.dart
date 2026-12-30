import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/readout_face/readout_face_parts.dart';

/// The Time view (SEG-237, `Readout views`): the bar and beat of the loop,
/// large, the loop's length, and a box per beat of the bar: fewer in the last
/// bar of a loop that is not whole bars.
class ReadoutTimeView extends StatelessWidget {
  /// Creates a [ReadoutTimeView].
  const new({required this.readout, super.key});

  /// What the main screen last pushed.
  final PerformanceReadout readout;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final grid = readout.loopBar > 0;
    final beat = readout.beat + 1;
    final beatsInBar = grid
        ? math.min(
            readout.tsNum,
            readout.loopBeats - (readout.loopBar - 1) * readout.tsNum,
          )
        : readout.tsNum;
    final muted = readoutText(context, 34, color: context.stagePalette.muted);
    return Stack(
      fit: StackFit.expand,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 28),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 22,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                spacing: 28,
                children: [
                  AppText(
                    grid ? '${readout.loopBar}.$beat' : '—',
                    key: const Key('readout_time_figure'),
                    textHeightBehavior: kReadoutFigureHeight,
                    style: readoutText(
                      context,
                      200,
                      weight: FontWeight.w700,
                      height: 0.9,
                      letterSpacing: -6,
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 6,
                    children: [
                      AppText(l10n.readoutTimeBarBeat, style: muted),
                      if (grid)
                        AppText.rich(
                          TextSpan(
                            children: [
                              TextSpan(text: '${l10n.readoutTimeOf} '),
                              TextSpan(
                                text: readoutLength(
                                  l10n,
                                  bars: readout.loopBars,
                                  beats: readout.loopBeats,
                                ),
                                style: muted.copyWith(
                                  color: context.stagePalette.ink,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                          style: muted,
                        ),
                    ],
                  ),
                ],
              ),
              Row(
                spacing: 12,
                children: [
                  for (var b = 1; b <= readout.tsNum; b++)
                    Expanded(
                      child: Container(
                        height: 72,
                        decoration: BoxDecoration(
                          color: b > beatsInBar
                              ? null
                              : !grid
                              ? context.readoutPalette.well
                              : b == beat
                              ? context.readoutPalette.playing
                              : b < beat
                              ? context.readoutPalette.beatPast
                              : context.readoutPalette.well,
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
