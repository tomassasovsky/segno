import 'dart:math' as math;

import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/capture_count_words.dart';
import 'package:segno/looper/view/looper_meter_state.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/theme.dart';

/// The readout's face is drawn at the boards' 1024 x 600 and scaled to the
/// panel's logical size (SEG-237).
const Size kReadoutBoardSize = Size(1024, 600);

/// The line height the boards set on the readout's large figures (CSS
/// `line-height: 0.9`), applied to the whole line rather than only between
/// lines as `AppText` does by default.
const TextHeightBehavior kReadoutFigureHeight = TextHeightBehavior();

/// A readout text style in the boards' face: Inter, at [size], [weight] and
/// [color], one line high unless [height] says otherwise.
TextStyle readoutText(
  BuildContext context,
  double size, {
  Color? color,
  FontWeight weight = FontWeight.w400,
  double height = 1,
  double letterSpacing = 0,
}) => TextStyle(
  fontFamily: SurfaceTheme.displayFont,
  fontSize: size,
  fontWeight: weight,
  color: color ?? context.stagePalette.ink,
  height: height,
  letterSpacing: letterSpacing,
  fontFeatures: const [FontFeature.tabularFigures()],
  decoration: TextDecoration.none,
);

/// A track's state as the readout writes it, and its colour.
typedef ReadoutStateLook = ({String word, Color color});

/// How the readout names [track]'s state, and in which colour; [short]
/// takes the Tracks view's shorter Overdub.
ReadoutStateLook readoutStateLookOf(
  ReadoutPalette readoutPalette,
  AppLocalizations l10n,
  ReadoutTrack track, {
  bool short = false,
}) {
  if (track.muted && track.state != 'empty') {
    return (word: l10n.readoutStateMuted, color: readoutPalette.muted);
  }
  if (track.wait == TrackWait.start.name) {
    return (word: l10n.readoutStateStarting, color: readoutPalette.playing);
  }
  if (track.wait.isNotEmpty) {
    return (word: l10n.readoutStateStopping, color: readoutPalette.muted);
  }
  return switch (track.state) {
    'playing' => (
      word: l10n.readoutStatePlaying,
      color: readoutPalette.playing,
    ),
    'overdubbing' => (
      word: short ? l10n.readoutTileOverdub : l10n.readoutStateOverdubbing,
      color: readoutPalette.overdub,
    ),
    'recording' => (
      word: l10n.readoutStateRecording,
      color: readoutPalette.recording,
    ),
    'stopped' => (word: l10n.readoutStateStopped, color: readoutPalette.muted),
    _ => (word: l10n.readoutStateEmpty, color: readoutPalette.empty),
  };
}

/// [track]'s name as the readout writes it: its default identity localized.
String readoutTrackName(AppLocalizations l10n, ReadoutTrack track) =>
    track.defaultName ? l10n.defaultTrackName(track.channel + 1) : track.name;

/// What the readout writes for [track]'s length: the take's count while it
/// records, else its whole bars or beats; null with none of them.
String? readoutTrackLength(AppLocalizations l10n, ReadoutTrack track) {
  final count = track.captureCount;
  if (count != null) return captureCountText(l10n, count);
  return readoutLength(l10n, bars: track.bars, beats: track.beats);
}

/// A loop's length in bars, or in beats when they do not make whole bars;
/// null when nothing counts it.
String? readoutLength(
  AppLocalizations l10n, {
  required int bars,
  required int beats,
}) => bars > 0
    ? l10n.stageBarsFigure(bars)
    : beats > 0
    ? l10n.stageBeatsFigure(beats)
    : null;

/// The transport legend state of [track] — its `TrackState` token with muted
/// overlaying it — or `empty` when nothing is selected or the token is one
/// this build does not know: the readout crosses an engine boundary as
/// strings, and an unrecognised one degrades to the quiet tone rather than
/// throwing on a render.
LooperMeterState readoutMeterStateOf(ReadoutTrack? track) {
  if (track == null) return LooperMeterState.empty;
  final state = _trackStatesByName[track.state];
  if (state == null) return LooperMeterState.empty;
  return looperMeterStateOf(state, muted: track.muted);
}

/// `TrackState` by its wire token, hoisted out of the per-frame lookup.
final Map<String, TrackState> _trackStatesByName = TrackState.values
    .asNameMap();

/// The view dots (SEG-237): one dot per view that is on, the one showing
/// drawn 22 x 10 in ink and the others 10 x 10 in #3A3A44, 8 apart. They
/// follow [position], the views' place as a fraction (`1.5` is halfway from
/// the second view to the third, wrapping round), so the highlight moves
/// with the finger.
class ReadoutViewDots extends StatelessWidget {
  /// Creates a [ReadoutViewDots].
  const new({required this.count, required this.position, super.key});

  /// How many views are on.
  final int count;

  /// Where the views are, in views, round the ends.
  final double position;

  @override
  Widget build(BuildContext context) {
    final at = position % count;
    return Row(
      key: const Key('readout_view_dots'),
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [for (var i = 0; i < count; i++) _Dot(on: _nearness(at, i))],
    );
  }

  /// How fully dot [i] is lit at [at]: `1` on it, `0` a view or more away,
  /// measured round the ends.
  double _nearness(double at, int i) {
    final away = (at - i).abs();
    return (1 - math.min(away, count - away)).clamp(0.0, 1.0).toDouble();
  }
}

class _Dot extends StatelessWidget {
  const new({required this.on});

  final double on;

  @override
  Widget build(BuildContext context) => Container(
    width: 10 + 12 * on,
    height: 10,
    decoration: BoxDecoration(
      color: Color.lerp(
        context.readoutPalette.dot,
        context.stagePalette.ink,
        on,
      ),
      borderRadius: BorderRadius.circular(5),
    ),
  );
}

/// The primary track's crown as the boards draw it, 34 x 26.
class ReadoutCrown extends StatelessWidget {
  /// Creates a [ReadoutCrown].
  const new({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    label: context.l10n.a11yTrackPrimary,
    child: CustomPaint(
      size: const Size(34, 26),
      painter: _CrownPainter(stagePalette: context.stagePalette),
    ),
  );
}

class _CrownPainter extends CustomPainter {
  const new({required this.stagePalette});

  final StagePalette stagePalette;

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = stagePalette.ink;
    canvas
      ..drawPath(
        Path()
          ..moveTo(3, 22)
          ..lineTo(1, 6)
          ..lineTo(10, 13)
          ..lineTo(17, 2)
          ..lineTo(24, 13)
          ..lineTo(33, 6)
          ..lineTo(31, 22)
          ..close(),
        fill,
      )
      ..drawRRect(
        RRect.fromLTRBR(3, 23, 31, 26, const Radius.circular(1)),
        fill,
      );
  }

  @override
  bool shouldRepaint(_CrownPainter oldDelegate) =>
      oldDelegate.stagePalette != stagePalette;
}

/// A rounded box edged with a dashed line, as the Song view draws the
/// section that waits.
class ReadoutDashedBox extends StatelessWidget {
  /// Creates a [ReadoutDashedBox].
  const new({
    required this.color,
    required this.radius,
    required this.child,
    super.key,
  });

  /// The dashes' colour.
  final Color color;

  /// The corners' radius.
  final double radius;

  /// What it holds.
  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _DashedEdgePainter(color: color, radius: radius),
    child: child,
  );
}

class _DashedEdgePainter extends CustomPainter {
  const new({required this.color, required this.radius});

  final Color color;
  final double radius;

  static const double _width = 2;
  static const double _dash = 6;
  static const double _gap = 6;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(_width / 2);
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = _width;
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += _dash + _gap) {
        canvas.drawPath(metric.extractPath(d, d + _dash), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedEdgePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
}
