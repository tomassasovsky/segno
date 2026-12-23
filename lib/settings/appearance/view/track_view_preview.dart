import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/track_column.dart';
import 'package:segno/looper/view/track_meters.dart';
import 'package:segno/looper/view/track_ring_body.dart';
import 'package:segno/looper/view/track_wave_body.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart' show TrackView;

/// Two tracks drawn in [view] at a sixth of their size, as the Track view
/// options show them (`SETUP / Appearance`): GUITAR playing four bars, three
/// layers, 60% through; BOOM overdubbing two bars, 30% through.
class TrackViewPreviewPair extends StatelessWidget {
  /// Creates a [TrackViewPreviewPair].
  const new({required this.view, super.key});

  /// The view the pair is drawn in.
  final TrackView view;

  /// The previews' scale.
  static const double scale = 0.16;

  /// A column's size on the stage.
  static const Size column = Size(456, 936);

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 150,
    child: IgnorePointer(
      child: ExcludeSemantics(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 8,
          children: [
            for (final track in _tracks)
              SizedBox(
                width: 73,
                height: 150,
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    maxWidth: column.width,
                    maxHeight: column.height,
                    child: Transform.scale(
                      scale: scale,
                      alignment: Alignment.topLeft,
                      child: SizedBox.fromSize(
                        size: column,
                        child: TrackViewPreview(view: view, track: track),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  static const List<PreviewTrack> _tracks = [
    PreviewTrack(
      channel: 0,
      name: 'GUITAR',
      state: LooperMeterState.playing,
      bars: 4,
      layers: 3,
      progress: 0.6,
    ),
    PreviewTrack(
      channel: 1,
      name: 'BOOM',
      state: LooperMeterState.overdubbing,
      bars: 2,
      layers: 2,
      progress: 0.3,
    ),
  ];
}

/// A made-up track for a preview.
@immutable
class PreviewTrack {
  /// Creates a [PreviewTrack].
  const new({
    required this.channel,
    required this.name,
    required this.state,
    required this.bars,
    required this.layers,
    required this.progress,
  });

  /// Its channel: the pedal number is one more.
  final int channel;

  /// Its name.
  final String name;

  /// Its state.
  final LooperMeterState state;

  /// Its bars.
  final int bars;

  /// Its layers.
  final int layers;

  /// How far through the loop it is (`0..1`).
  final double progress;
}

/// One made-up [track] drawn as a full-size stage column in [view], selected
/// and with its effects on, without the live level and playhead.
class TrackViewPreview extends StatelessWidget {
  /// Creates a [TrackViewPreview].
  const new({required this.view, required this.track, super.key});

  /// The view.
  final TrackView view;

  /// The track.
  final PreviewTrack track;

  /// The level the Meters preview shows.
  static const double level = 0.7;

  @override
  Widget build(BuildContext context) {
    final looper = Theme.of(context).extension<LooperTheme>()!;
    final colour = trackStateColour(context.stagePalette, looper, track.state);
    final gradient = looper.stageMeterGradient(track.state);
    return TrackColumnFrame(
      state: track.state,
      selected: true,
      child: Padding(
        padding: const EdgeInsets.all(TrackColumn.padding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: TrackColumn.gap,
          children: [
            TrackColumnHeader(
              channel: track.channel,
              name: track.name,
              muted: false,
              fx: FxChip.active,
            ),
            Expanded(
              child: switch (view) {
                TrackView.meters => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: TrackColumn.gap,
                  children: [
                    BarSegmentRow(
                      count: track.bars,
                      progress: track.progress,
                      colour: colour,
                      ground: context.stagePalette.segment,
                    ),
                    TrackCountRow(
                      channel: track.channel,
                      recording: false,
                      bars: track.bars,
                      beats: null,
                      layers: track.layers,
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: ColoredBox(
                          color: context.stagePalette.well,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              PeakMeterBar(
                                peak: level,
                                color: gradient.top,
                                bottomColor: gradient.bottom,
                                hasContent: true,
                                frozen: false,
                                scale: (peak) => peak,
                              ),
                              const MeterMarks(),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                TrackView.waves => ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: ColoredBox(
                    color: context.stagePalette.well,
                    child: CustomPaint(
                      size: Size.infinite,
                      painter: TrackWavePainter(
                        samples: previewWave(bars: track.bars),
                        colour: colour,
                        opacity: 1,
                        upto: 1,
                        bars: track.bars.toDouble(),
                        head: track.progress,
                        stagePalette: context.stagePalette,
                      ),
                    ),
                  ),
                ),
                TrackView.rings => Center(
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      CustomPaint(
                        size: const Size.square(TrackRingBody.size),
                        painter: TrackRingPainter(
                          colour: colour,
                          progress: track.progress,
                          ticks: track.bars,
                          empty: false,
                          stopped: false,
                          stagePalette: context.stagePalette,
                        ),
                      ),
                      SizedBox.square(
                        dimension: TrackRingBody.size,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 90),
                          child: Center(
                            child: RingCount(
                              channel: track.channel,
                              recording: false,
                              muted: false,
                              bars: track.bars,
                              beats: null,
                              layers: track.layers,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// The board's made-up waveform (`TrackCol`, seed 4): 80 peaks, louder on
/// each bar's beats, from the board's own number sequence so the preview
/// matches it.
Float32List previewWave({required int bars, int seed = 4}) {
  const count = TrackWavePainter.columns;
  final peaks = Float32List(count);
  var r = seed * 7919 + 13;
  for (var i = 0; i < count; i++) {
    r = (r * 9301 + 49297) % 233280;
    final envelope = 0.55 + 0.45 * _sinAbs(i * bars * 2 / count);
    peaks[i] = (0.18 + 0.7 * (r / 233280)) * envelope;
  }
  return peaks;
}

double _sinAbs(double turnsOfPi) {
  final value = math.sin(turnsOfPi * math.pi);
  return value.abs();
}
