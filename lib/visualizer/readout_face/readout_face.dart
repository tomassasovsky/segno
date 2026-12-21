import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/visualizer/application/readout_takeover.dart';
import 'package:segno/visualizer/readout_face/readout_face_parts.dart';
import 'package:segno/visualizer/readout_face/readout_selected_track_view.dart';
import 'package:segno/visualizer/readout_face/readout_song_view.dart';
import 'package:segno/visualizer/readout_face/readout_takeover_faces.dart';
import 'package:segno/visualizer/readout_face/readout_time_view.dart';
import 'package:segno/visualizer/readout_face/readout_tracks_view.dart';

/// The 7" readout's face (SEG-237): the view that is on, or what takes it
/// over, drawn at the boards' 1024 x 600 and scaled to the panel.
///
/// A swipe left goes to the next view that is on, a swipe right to the one
/// before. A view slides in from the side the swipe came from; a take-over
/// fades in over 160 ms and out over 120 ms. With reduced motion every
/// change fades.
class ReadoutFace extends StatelessWidget {
  /// Creates a [ReadoutFace].
  const new({
    required this.readout,
    required this.frame,
    required this.view,
    this.step = 0,
    this.onSwipe,
    super.key,
  });

  /// What the main screen last pushed.
  final PerformanceReadout readout;

  /// The selected track's wave and playhead.
  final ValueListenable<WaveformFrame> frame;

  /// The view that is on.
  final ReadoutView view;

  /// Which way the last swipe went: `1`, `-1`, or `0` for none.
  final int step;

  /// Called with `1` for a swipe to the next view and `-1` for the one
  /// before; null takes no swipe.
  final ValueChanged<int>? onSwipe;

  /// A swipe's least speed, in logical pixels a second.
  static const double swipeSpeed = 200;

  @override
  Widget build(BuildContext context) {
    final takeover = readoutTakeoverOf(readout);
    final shown = readoutViewsShownOf(readout);
    final at = shown.indexOf(view);
    final dots = shown.length > 1 && at >= 0
        ? ReadoutViewDots(count: shown.length, on: at)
        : null;
    final face = switch (takeover) {
      ReadoutTakeover.countdown => ReadoutCountdown(readout: readout),
      ReadoutTakeover.tuner => ReadoutTunerFace(tuner: readout.tuner),
      ReadoutTakeover.none => switch (view) {
        ReadoutView.selectedTrack => ReadoutSelectedTrackView(
          readout: readout,
          frame: frame,
          dots: dots,
        ),
        ReadoutView.tracks => ReadoutTracksView(readout: readout, dots: dots),
        ReadoutView.time => ReadoutTimeView(readout: readout, dots: dots),
        ReadoutView.song => ReadoutSongView(readout: readout, dots: dots),
      },
    };
    final key = ValueKey<Object>(
      takeover == ReadoutTakeover.none ? view : takeover,
    );
    final swipe = onSwipe;
    return ColoredBox(
      color: ReadoutPalette.ground,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragEnd: swipe == null
            ? null
            : (details) {
                final speed = details.primaryVelocity ?? 0;
                if (speed.abs() < swipeSpeed) return;
                swipe(speed < 0 ? 1 : -1);
              },
        child: FittedBox(
          child: SizedBox.fromSize(
            size: kReadoutBoardSize,
            child: ClipRect(
              child: _FaceSwitcher(
                slide: takeover == ReadoutTakeover.none ? step : 0,
                child: KeyedSubtree(key: key, child: face),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Moves from one face to the next: a slide of the whole board when [slide]
/// is a swipe's direction, else a fade.
class _FaceSwitcher extends StatelessWidget {
  const new({required this.slide, required this.child});

  final int slide;
  final Widget child;

  static const Duration _in = Duration(milliseconds: 160);
  static const Duration _out = Duration(milliseconds: 120);

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    final sliding = slide != 0 && !reduce;
    return AnimatedSwitcher(
      duration: _in,
      reverseDuration: sliding ? _in : _out,
      switchInCurve: Curves.easeOut,
      // The outgoing face runs its animation backwards: the flipped curve
      // eases it out over time too, so the two faces of a slide move
      // together.
      switchOutCurve: Curves.easeOut.flipped,
      layoutBuilder: (current, previous) =>
          Stack(fit: StackFit.expand, children: [...previous, ?current]),
      transitionBuilder: (face, animation) {
        if (!sliding) return FadeTransition(opacity: animation, child: face);
        // The face coming in enters from the swipe's side; the one going
        // out leaves by the other.
        final incoming = face.key == child.key;
        return SlideTransition(
          position: Tween<Offset>(
            begin: Offset(incoming ? slide.toDouble() : -slide.toDouble(), 0),
            end: Offset.zero,
          ).animate(animation),
          child: face,
        );
      },
      child: child,
    );
  }
}
