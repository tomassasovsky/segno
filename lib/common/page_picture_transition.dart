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
///
/// A sheet may move the same way: [scale], [towards] and [drop] say how.
/// The picture holds [child] and the [room] around it, which its shadow needs.
class PagePictureTransition extends StatefulWidget {
  /// Creates a [PagePictureTransition].
  const new({
    required this.animation,
    required this.curve,
    required this.child,
    this.reverseCurve,
    this.scale = 0.96,
    this.towards = Alignment.center,
    this.drop = 0,
    this.room = EdgeInsets.zero,
    super.key,
  });

  /// The route's animation, from 0 (gone) to 1 (arrived): the same one for as
  /// long as the route lives.
  final Animation<double> animation;

  /// How it moves on its way in, and out unless [reverseCurve] says.
  final Curve curve;

  /// How it moves on its way out.
  final Curve? reverseCurve;

  /// How large it is when it starts.
  final double scale;

  /// The place in it that it grows from.
  final Alignment towards;

  /// How far above its place it starts.
  final double drop;

  /// How far around [child] its picture reaches. It is laid out that much
  /// larger.
  final EdgeInsets room;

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
    _painter = _paint(moves: _moves);
  }

  _PagePicturePainter _paint({required bool moves}) => _PagePicturePainter(
    animation: _curved,
    from: moves ? widget.scale : 1,
    towards: widget.towards,
    drop: moves ? widget.drop : 0,
    room: widget.room,
  );

  // With reduced motion the page only fades.
  bool _moves = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final moves = !MediaQuery.disableAnimationsOf(context);
    if (moves == _moves) return;
    _moves = moves;
    final before = _painter;
    _painter = _paint(moves: moves);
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
    child: widget.room == EdgeInsets.zero
        ? widget.child
        : Padding(padding: widget.room, child: widget.child),
  );
}

class _PagePicturePainter extends SnapshotPainter {
  new({
    required this.animation,
    required this.from,
    required this.towards,
    required this.drop,
    required this.room,
  }) {
    animation.addListener(notifyListeners);
  }

  final Animation<double> animation;
  final double from;
  final Alignment towards;
  final double drop;
  final EdgeInsets room;

  Matrix4 _placed(Offset offset, Size size) {
    final scale = ui.lerpDouble(from, 1, animation.value)!;
    final centre =
        offset + room.topLeft + towards.alongSize(room.deflateSize(size));
    final above = drop * (1 - animation.value);
    return Matrix4.translationValues(centre.dx, centre.dy - above, 0)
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
      old.animation != animation ||
      old.from != from ||
      old.towards != towards ||
      old.drop != drop ||
      old.room != room;

  @override
  void dispose() {
    animation.removeListener(notifyListeners);
    super.dispose();
  }
}
