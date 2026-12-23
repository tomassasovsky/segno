import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/theme.dart';

/// Whether Setup may open as a sheet. Off for now (owner, 2026-12-21):
/// Appearance hides the choice, and a stored sheet opens the full page. The
/// sheet's own tests turn it on.
bool setupSheetEnabled = false;

/// A Setup page in a sheet over the stage, for Appearance › Setup opens as
/// › Sheet: the stage stays in view above it.
///
/// [first] slides the sheet up from the bottom edge; a page opened from a
/// sheet already up fades in its place, so Setup's pages change inside one
/// sheet.
PageRouteBuilder<T> setupSheetRoute<T>(
  WidgetBuilder builder, {
  required bool first,
  RouteSettings? settings,
}) => PageRouteBuilder<T>(
  settings: settings,
  opaque: false,
  transitionDuration: Duration(milliseconds: first ? 300 : 200),
  reverseTransitionDuration: Duration(milliseconds: first ? 250 : 150),
  pageBuilder: (context, animation, secondaryAnimation) =>
      SetupSheetPage(child: builder(context)),
  transitionsBuilder: (context, animation, secondaryAnimation, child) {
    if (!first) {
      return FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeInOut),
        child: child,
      );
    }
    return SlideTransition(
      position: Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero)
          .animate(
            CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
              reverseCurve: Curves.easeInCubic,
            ),
          ),
      child: child,
    );
  },
);

/// The sheet: its top edge where the SetupAltSheet board draws it, 24 in
/// from the sides, a grabber, and the page laid out at full size in the
/// space left. A page taller than the sheet scrolls inside it.
class SetupSheetPage extends StatelessWidget {
  /// Creates a [SetupSheetPage].
  const new({required this.child, super.key});

  /// The page.
  final Widget child;

  /// The sheet's top edge on the 1080 high board.
  static const double boardTop = 440;

  /// The grabber's row.
  static const double grabberRow = 40;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      final scale = size.width / 1920;
      return Padding(
        padding: EdgeInsets.only(
          top: size.height * boardTop / 1080,
          left: 24 * scale,
          right: 24 * scale,
        ),
        child: DecoratedBox(
          key: const Key('setup_sheet'),
          decoration: BoxDecoration(
            color: context.setupPalette.ground,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            border: Border(
              top: BorderSide(color: context.setupPalette.sheetEdge, width: 2),
              left: BorderSide(color: context.setupPalette.sheetEdge, width: 2),
              right: BorderSide(
                color: context.setupPalette.sheetEdge,
                width: 2,
              ),
            ),
            boxShadow: [
              BoxShadow(
                color: context.setupPalette.sheetShadow,
                offset: const Offset(0, -20),
                blurRadius: 60,
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            child: Column(
              children: [
                SizedBox(
                  height: grabberRow,
                  child: Center(
                    child: Container(
                      width: 120,
                      height: 8,
                      decoration: BoxDecoration(
                        color: context.setupPalette.line,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                ),
                // The page lays out at the sheet's own size, never scaled,
                // so its text stays at its normal size.
                Expanded(
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: true,
                    child: child,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
