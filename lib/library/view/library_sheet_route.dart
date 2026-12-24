import 'package:material_ui/material_ui.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/theme/theme.dart';

/// The route a Library sheet opens in (LibNewSong, LibAudioCopy): a scrim
/// over the Library below its 112-high header, and the sheet rising into
/// place. It opens in 160 ms and closes in 120 ms, ease-out; with reduced
/// motion it only fades. A tap on the scrim cancels.
class LibrarySheetRoute<T> extends PopupRoute<T> {
  /// Creates the route around the sheet [builder] makes.
  new({
    required this.builder,
    required this.barrierLabel,
    this.scrim,
    this.centre = 0.56 * 1080,
  });

  /// What dims the page.
  final Color? scrim;

  /// How far down the 1080-high board the sheet is centred.
  final double centre;

  /// Builds the sheet.
  final WidgetBuilder builder;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 160);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Builder(builder: builder);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => LibrarySheetTransition(
    animation: animation,
    scrim: scrim,
    centre: centre,
    child: child,
  );
}

/// The sheet's frame on the 1920×1080 board, scaled as the Library is: the
/// [scrim] from the header's rule down, and the sheet centred at [centre].
/// [animation] fades both and lifts the sheet 24 px while it grows from
/// 96%; with reduced motion only the fade runs.
class LibrarySheetTransition extends StatelessWidget {
  /// Creates the frame for [child] driven by [animation].
  const new({
    required this.animation,
    required this.scrim,
    required this.centre,
    required this.child,
    super.key,
  });

  /// The route's animation.
  final Animation<double> animation;

  /// What dims the page.
  final Color? scrim;

  /// How far down the board the sheet is centred.
  final double centre;

  /// The sheet.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final eased = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeOut.flipped,
    );
    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox.fromSize(
          size: kLibraryCanvas,
          child: Stack(
            children: [
              Positioned.fill(
                top: 112,
                child: IgnorePointer(
                  child: FadeTransition(
                    opacity: eased,
                    child: ColoredBox(
                      color: scrim ?? context.libraryPalette.scrim,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: centre,
                child: FractionalTranslation(
                  translation: const Offset(0, -0.5),
                  child: Center(
                    child: FadeTransition(
                      opacity: eased,
                      child: reduced
                          ? child
                          : AnimatedBuilder(
                              animation: eased,
                              builder: (context, sheet) => Transform.translate(
                                offset: Offset(0, 24 * (1 - eased.value)),
                                child: Transform.scale(
                                  scale: 0.96 + 0.04 * eased.value,
                                  child: sheet,
                                ),
                              ),
                              child: child,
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
  }
}
