import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// Fades a page in while it grows from 96%, or out again, as a picture taken
/// when it starts to move (SEG-251).
///
/// Fading the page itself has the GPU draw all of it on every frame, into a
/// picture as large as the panel, before it is put over the page behind: more
/// than the console's Raspberry Pi 5 can do sixty times a second. The page
/// stands still while it moves; it is drawn directly once it has arrived.
class PagePictureTransition extends StatefulWidget {
  /// Creates a [PagePictureTransition].
  const new({
    required this.animation,
    required this.curve,
    required this.child,
    this.reverseCurve,
    super.key,
  });

  /// The route's animation, from 0 (gone) to 1 (arrived): the same one for as
  /// long as the route lives.
  final Animation<double> animation;

  /// How it moves on its way in, and out unless [reverseCurve] says.
  final Curve curve;

  /// How it moves on its way out.
  final Curve? reverseCurve;

  /// The page.
  final Widget child;

  @override
  State<PagePictureTransition> createState() => _PagePictureTransitionState();
}

class _PagePictureTransitionState extends State<PagePictureTransition> {
  final _pictures = SnapshotController();
  late final CurvedAnimation _curved;
  late _PagePicturePainter _painter;

  void _follow(AnimationStatus status) =>
      _pictures.allowSnapshotting = status.isAnimating;

  @override
  void initState() {
    super.initState();
    _curved = CurvedAnimation(
      parent: widget.animation,
      curve: widget.curve,
      reverseCurve: widget.reverseCurve,
    )..addStatusListener(_follow);
    _follow(_curved.status);
    _painter = _PagePicturePainter(animation: _curved, from: _from);
  }

  // With reduced motion the page only fades.
  double _from = 0.96;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final from = MediaQuery.disableAnimationsOf(context) ? 1.0 : 0.96;
    if (from == _from) return;
    _from = from;
    final before = _painter;
    _painter = _PagePicturePainter(animation: _curved, from: from);
    // Still listened to until this has been built with the new one.
    WidgetsBinding.instance.addPostFrameCallback((_) => before.dispose());
  }

  @override
  void dispose() {
    _painter.dispose();
    _pictures.dispose();
    _curved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SnapshotWidget(
    controller: _pictures,
    painter: _painter,
    mode: SnapshotMode.permissive,
    autoresize: true,
    child: widget.child,
  );
}

class _PagePicturePainter extends SnapshotPainter {
  new({required this.animation, required this.from}) {
    animation.addListener(notifyListeners);
  }

  final Animation<double> animation;
  final double from;

  Matrix4 _placed(Offset offset, Size size) {
    final scale = ui.lerpDouble(from, 1, animation.value)!;
    final centre = size.center(offset);
    return Matrix4.translationValues(centre.dx, centre.dy, 0)
      ..scaleByDouble(scale, scale, 1, 1)
      ..translateByDouble(-centre.dx, -centre.dy, 0, 1);
  }

  /// The page itself: at rest, or while it cannot be a picture.
  @override
  void paint(
    PaintingContext context,
    Offset offset,
    Size size,
    PaintingContextCallback painter,
  ) {
    final alpha = ui.Color.getAlphaFromOpacity(animation.value);
    if (alpha == 0) return;
    if (alpha == 255) return painter(context, offset);
    context.pushTransform(
      true,
      Offset.zero,
      _placed(offset, size),
      (context, _) => context.pushOpacity(offset, alpha, painter),
    );
  }

  @override
  void paintSnapshot(
    PaintingContext context,
    Offset offset,
    Size size,
    ui.Image image,
    Size sourceSize,
    double pixelRatio,
  ) {
    if (animation.value <= 0) return;
    context.canvas
      ..save()
      ..transform(_placed(offset, size).storage)
      ..drawImageRect(
        image,
        Offset.zero & sourceSize,
        offset & size,
        Paint()
          ..filterQuality = FilterQuality.low
          ..color = Color.fromRGBO(0, 0, 0, animation.value.clamp(0, 1)),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_PagePicturePainter old) =>
      old.animation != animation || old.from != from;

  @override
  void dispose() {
    animation.removeListener(notifyListeners);
    super.dispose();
  }
}
