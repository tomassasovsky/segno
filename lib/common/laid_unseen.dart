import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// Lays [child] out and paints it like anything else, without showing it: for
/// what is prepared ahead of time (SEG-251).
///
/// Nobody can touch it, focus it or have it read out, and a test does not find
/// it unless it looks offstage.
class LaidUnseen extends StatelessWidget {
  /// Creates a [LaidUnseen].
  const new({required this.child, super.key});

  /// What is prepared.
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: ExcludeFocus(child: _Unseen(child: child)),
    ),
  );
}

/// Clips all of its child away, which is painted all the same.
class _Unseen extends SingleChildRenderObjectWidget {
  const new({super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderClipRect(clipper: const _Nothing());

  @override
  SingleChildRenderObjectElement createElement() => _UnseenElement(this);
}

class _UnseenElement extends SingleChildRenderObjectElement {
  new(super.widget);

  @override
  void debugVisitOnstageChildren(ElementVisitor visitor) {}
}

class _Nothing extends CustomClipper<Rect> {
  const new();

  @override
  Rect getClip(Size size) => Rect.zero;

  @override
  bool shouldReclip(_Nothing oldClipper) => false;
}
