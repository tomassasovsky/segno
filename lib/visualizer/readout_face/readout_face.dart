import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/visualizer/application/readout_takeover.dart';
import 'package:segno/visualizer/readout_face/readout_face_parts.dart';
import 'package:segno/visualizer/readout_face/readout_levels_view.dart';
import 'package:segno/visualizer/readout_face/readout_pedals_view.dart';
import 'package:segno/visualizer/readout_face/readout_selected_track_view.dart';
import 'package:segno/visualizer/readout_face/readout_song_view.dart';
import 'package:segno/visualizer/readout_face/readout_takeover_faces.dart';
import 'package:segno/visualizer/readout_face/readout_time_view.dart';
import 'package:segno/visualizer/readout_face/readout_tracks_view.dart';

/// The 7" readout's face (SEG-237): the views that are on, side by side in
/// a [PageView], or what takes them over, drawn at the boards' 1024 x 600
/// and scaled to the panel.
///
/// A finger moves the views 1:1 and, on release, they settle with the page
/// physics: on to the next view past half the width or on a fling, else
/// back. The views wrap round the ends. A change that no finger made (a
/// take-over ending, the views changing) slides on the same spring, or
/// jumps with reduced motion. The spring is [ReadoutPageSpring.spring]:
/// critically damped, so it settles in under 300 ms without overshoot or a
/// creeping tail. A take-over fades in
/// over 160 ms and out over 120 ms above the views. The view dots sit
/// still above the views and follow them.
class ReadoutFace extends StatefulWidget {
  /// Creates a [ReadoutFace].
  const new({
    required this.readout,
    required this.frame,
    required this.view,
    this.onView,
    this.footModeChanged = false,
    super.key,
  });

  /// What the main screen last pushed.
  final PerformanceReadout readout;

  /// The selected track's wave and playhead.
  final ValueListenable<WaveformFrame> frame;

  /// The view that is on.
  final ReadoutView view;

  /// Called with the view a finger settled on; null takes no swipe.
  final ValueChanged<ReadoutView>? onView;

  /// Whether the foot mode just changed, which shows its pedals for 2 s.
  final bool footModeChanged;

  @override
  State<ReadoutFace> createState() => _ReadoutFaceState();
}

class _ReadoutFaceState extends State<ReadoutFace> {
  /// Laps of the views the readout can turn either way before it runs out
  /// of pages: far more than a set will ever be swiped.
  static const int _laps = 10000;

  late List<ReadoutView> _shown = readoutViewsShownOf(widget.readout);

  /// A page and the view on it; every other page counts from here, round
  /// the views that are on.
  late int _anchor = _shown.length * _laps;
  late ReadoutView _anchorView = _shown.contains(widget.view)
      ? widget.view
      : _shown.first;

  late final PageController _pages = PageController(initialPage: _anchor);

  /// Whether a finger is moving the views, until they come to rest. The
  /// main screen pushes a readout many times a second, and none of them may
  /// turn the views back under the finger (SEG-247).
  bool _swiping = false;

  int _indexAt(int page) =>
      (_shown.indexOf(_anchorView) + page - _anchor) % _shown.length;

  ReadoutView _viewAt(int page) => _shown[_indexAt(page)];

  /// The views' place as a fraction, for the dots.
  double get _position => _shown.indexOf(_anchorView) + _turned - _anchor;

  int get _page => _turned.round();

  /// The page the views are at, as a fraction; [_anchor] before the first
  /// layout. Not guarded by `haveDimensions`: a view change rebuilds the app
  /// above, which gives the [PageView] a new position. That one keeps the
  /// page but has no dimensions until it is laid out, after the dots are
  /// built (SEG-340).
  double get _turned =>
      (_pages.hasClients ? _pages.page : null) ?? _anchor.toDouble();

  @override
  void didUpdateWidget(ReadoutFace oldWidget) {
    super.didUpdateWidget(oldWidget);
    final shown = readoutViewsShownOf(widget.readout);
    if (!listEquals(shown, _shown)) {
      // Keep the page that shows; it keeps its view when that is still on.
      final page = _page;
      final showing = _viewAt(page);
      _shown = shown;
      _anchor = page;
      _anchorView = shown.contains(showing) ? showing : widget.view;
    }
    if (!_swiping && _viewAt(_page) != widget.view) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _turnTo());
    }
  }

  /// Turns to [ReadoutFace.view] the short way round.
  void _turnTo() {
    if (!mounted || _swiping || !_pages.hasClients) return;
    final view = widget.view;
    if (!_shown.contains(view)) return;
    final page = _page;
    final count = _shown.length;
    final ahead = (_shown.indexOf(view) - _indexAt(page)) % count;
    if (ahead == 0) return;
    final target = page + (ahead <= count - ahead ? ahead : ahead - count);
    if (MediaQuery.disableAnimationsOf(context)) {
      _pages.jumpToPage(target);
    } else {
      _pages.animateToPage(
        target,
        duration: ReadoutPageSpring.settle,
        curve: ReadoutPageSpring.curve,
      );
    }
  }

  /// Reports the view a swipe came to rest on. One that is not taken (a
  /// take-over began meanwhile) turns back.
  bool _onScroll(ScrollNotification notification) {
    if (notification is ScrollStartNotification) {
      _swiping = notification.dragDetails != null;
    } else if (notification is ScrollEndNotification) {
      _swiping = false;
      final view = _viewAt(_page);
      if (view != widget.view) {
        widget.onView?.call(view);
        WidgetsBinding.instance.addPostFrameCallback((_) => _turnTo());
      }
    }
    return false;
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final readout = widget.readout;
    final takeover = readoutTakeoverOf(
      readout,
      footModeChanged: widget.footModeChanged,
    );
    final swipes =
        widget.onView != null &&
        takeover == ReadoutTakeover.none &&
        _shown.length > 1;
    return ColoredBox(
      color: context.readoutPalette.ground,
      child: FittedBox(
        child: SizedBox.fromSize(
          size: kReadoutBoardSize,
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                NotificationListener<ScrollNotification>(
                  onNotification: _onScroll,
                  child: PageView.builder(
                    key: const Key('readout_views'),
                    controller: _pages,
                    physics: swipes
                        ? const ReadoutPageSpring()
                        : const NeverScrollableScrollPhysics(),
                    itemBuilder: (context, page) => RepaintBoundary(
                      child: _ViewFace(
                        view: _viewAt(page),
                        readout: readout,
                        frame: widget.frame,
                      ),
                    ),
                  ),
                ),
                // Under the take-over, whose ground covers them as it fades.
                if (_shown.length > 1)
                  Positioned(
                    top: 18,
                    right: 24,
                    child: AnimatedBuilder(
                      animation: _pages,
                      builder: (context, _) => ReadoutViewDots(
                        count: _shown.length,
                        position: _position,
                      ),
                    ),
                  ),
                _TakeoverFader(readout: readout, takeover: takeover),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One view, as a page.
class _ViewFace extends StatelessWidget {
  const new({required this.view, required this.readout, required this.frame});

  final ReadoutView view;
  final PerformanceReadout readout;
  final ValueListenable<WaveformFrame> frame;

  @override
  Widget build(BuildContext context) => switch (view) {
    ReadoutView.selectedTrack => ReadoutSelectedTrackView(
      readout: readout,
      frame: frame,
    ),
    ReadoutView.tracks => ReadoutTracksView(readout: readout),
    ReadoutView.time => ReadoutTimeView(readout: readout),
    ReadoutView.song => ReadoutSongView(readout: readout),
    ReadoutView.pedals => ReadoutPedalsView(readout: readout),
    ReadoutView.levels => ReadoutLevelsView(readout: readout),
  };
}

/// What takes the views over, faded in over 160 ms and out over 120 ms on
/// the readout's ground, so it covers them.
class _TakeoverFader extends StatelessWidget {
  const new({required this.readout, required this.takeover});

  final PerformanceReadout readout;
  final ReadoutTakeover takeover;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 120),
    switchInCurve: Curves.easeOut,
    // The outgoing face runs its animation backwards: the flipped curve
    // eases it out over time too.
    switchOutCurve: Curves.easeOut.flipped,
    layoutBuilder: (current, previous) =>
        Stack(fit: StackFit.expand, children: [...previous, ?current]),
    child: switch (takeover) {
      ReadoutTakeover.none => const SizedBox.shrink(key: ValueKey('none')),
      ReadoutTakeover.countdown => ColoredBox(
        key: const ValueKey(ReadoutTakeover.countdown),
        color: context.readoutPalette.ground,
        child: ReadoutCountdown(readout: readout),
      ),
      ReadoutTakeover.tuner => ColoredBox(
        key: const ValueKey(ReadoutTakeover.tuner),
        color: context.readoutPalette.ground,
        child: ReadoutTunerFace(tuner: readout.tuner),
      ),
      ReadoutTakeover.footMode => ColoredBox(
        key: const ValueKey(ReadoutTakeover.footMode),
        color: context.readoutPalette.ground,
        child: ReadoutFootModeFace(pedals: readout.pedals),
      ),
    },
  );
}

/// The readout's page physics: [PageScrollPhysics] with a firmer, critically
/// damped [spring] in place of its default one, which creeps for a long time
/// at the end of a settle.
class ReadoutPageSpring extends PageScrollPhysics {
  /// Creates a [ReadoutPageSpring] on [parent].
  const new({super.parent});

  /// Mass 1, stiffness 500, damping ratio 1: no overshoot, settled within
  /// [settle].
  static final SpringDescription readoutSpring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 500);

  /// How long the spring takes to come within a thousandth of the way of
  /// its end from rest.
  static final Duration settle = _settleOf(readoutSpring);

  /// The spring from rest, as a curve over [settle], for a change no finger
  /// made.
  static final Curve curve = _SpringCurve(readoutSpring, settle);

  @override
  SpringDescription get spring => readoutSpring;

  @override
  ReadoutPageSpring applyTo(ScrollPhysics? ancestor) =>
      ReadoutPageSpring(parent: buildParent(ancestor));
}

Duration _settleOf(SpringDescription spring) {
  final simulation = SpringSimulation(spring, 0, 1, 0);
  var ms = 0;
  while ((1 - simulation.x(ms / 1000)).abs() > 0.001 && ms < 2000) {
    ms++;
  }
  return Duration(milliseconds: ms);
}

class _SpringCurve extends Curve {
  new(SpringDescription spring, Duration length)
    : _simulation = SpringSimulation(spring, 0, 1, 0),
      _seconds = length.inMicroseconds / Duration.microsecondsPerSecond;

  final SpringSimulation _simulation;
  final double _seconds;

  @override
  double transformInternal(double t) =>
      t >= 1 ? 1 : _simulation.x(t * _seconds).clamp(0.0, 1.0);
}
