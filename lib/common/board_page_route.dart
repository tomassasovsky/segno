import 'package:material_ui/material_ui.dart';
import 'package:segno/common/page_picture_transition.dart';

/// A redesign page pushed over another (Choose a sound, Played by): it
/// fades in while growing from 96% in 160 ms and leaves in 120 ms, both
/// ease-out. With reduced motion it only fades.
class BoardPageRoute<T> extends PageRouteBuilder<T> {
  /// Creates a [BoardPageRoute] showing [builder]'s page.
  new({required WidgetBuilder builder, super.settings})
    : super(
        opaque: true,
        transitionDuration: const Duration(milliseconds: 160),
        reverseTransitionDuration: const Duration(milliseconds: 120),
        pageBuilder: (context, animation, secondaryAnimation) =>
            builder(context),
        transitionsBuilder: (context, animation, secondaryAnimation, child) =>
            PagePictureTransition(
              animation: animation,
              curve: Curves.easeOut,
              reverseCurve: Curves.easeOut.flipped,
              child: child,
            ),
      );
}
