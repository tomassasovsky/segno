import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/common/press_dim.dart';
import 'package:segno/theme/theme.dart';

/// How long a system sheet takes to open (SEG-236; the redesign's default
/// for an overlay the boards give no timing for).
const Duration kSystemSheetOpen = Duration(milliseconds: 160);

/// How long a system sheet takes to close.
const Duration kSystemSheetClose = Duration(milliseconds: 120);

/// How long one page or screen state takes to fade into the next (the
/// Setup motion board's page cross-fade).
const Duration kSystemPageFade = Duration(milliseconds: 120);

/// The band's height: a sheet dims what is under it from here down, so the
/// band (or a Setup page's header) stays in view above it.
const double kSystemSheetBand = 112;

/// Opens [builder]'s sheet over the stage or the page, as the System and
/// Audio interface boards draw it: the screen under the band dimmed, the
/// sheet centred at 56% of the stage's height ([overStage]) or of the whole
/// Setup page's, from the top of the screen. It opens in 160 ms and closes
/// in 120 ms, ease-out, rising from 96%; with reduced motion it only fades.
/// A tap outside the sheet pops it with null when [barrierDismissible].
///
/// With [underBand] the sheet is centred in the screen under the band, and
/// [scrim] dims that screen (the instrument popups' boards).
Future<T?> showSystemSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  RouteSettings? routeSettings,
  bool barrierDismissible = true,
  bool useRootNavigator = true,
  bool overStage = false,
  bool underBand = false,
  Color? scrim,
}) {
  return Navigator.of(context, rootNavigator: useRootNavigator).push(
    SystemSheetRoute<T>(
      builder: builder,
      dismissible: barrierDismissible,
      label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      overStage: overStage,
      underBand: underBand,
      scrim: scrim,
      settings: routeSettings,
    ),
  );
}

/// The route [showSystemSheet] pushes.
class SystemSheetRoute<T> extends PopupRoute<T> {
  /// Creates a [SystemSheetRoute].
  new({
    required this.builder,
    required this.dismissible,
    required this.label,
    this.overStage = false,
    this.underBand = false,
    this.scrim,
    super.settings,
  });

  /// The sheet.
  final WidgetBuilder builder;

  /// A tap outside the sheet pops it.
  final bool dismissible;

  /// The barrier's announced label.
  final String label;

  /// Placed on the stage under the band rather than on a Setup page.
  final bool overStage;

  /// Centred in the screen under the band.
  final bool underBand;

  /// What dims the screen under the band.
  final Color? scrim;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => dismissible;

  @override
  String? get barrierLabel => label;

  @override
  Duration get transitionDuration => kSystemSheetOpen;

  @override
  Duration get reverseTransitionDuration => kSystemSheetClose;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => builder(context);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => SystemSheetLayer(
    animation: animation,
    overStage: overStage,
    underBand: underBand,
    scrim: scrim,
    child: child,
  );
}

/// The dimmed screen under the band and [child] centred at 56% of the
/// height, both following [animation].
class SystemSheetLayer extends StatefulWidget {
  /// Creates a [SystemSheetLayer].
  const new({
    required this.animation,
    required this.child,
    this.overStage = false,
    this.underBand = false,
    this.scrim,
    super.key,
  });

  /// Centred at 56% of the stage's height from the top of the screen, as
  /// the SysPower and SysSaveFailed renders place it (y 542); otherwise at
  /// 56% of the whole page (AudioApply, AudioCable, y 605).
  final bool overStage;

  /// Centred in the screen under the band; takes the place of [overStage].
  final bool underBand;

  /// What dims the screen under the band.
  final Color? scrim;

  /// 0 closed, 1 open.
  final Animation<double> animation;

  /// The sheet.
  final Widget child;

  @override
  State<SystemSheetLayer> createState() => _SystemSheetLayerState();
}

class _SystemSheetLayerState extends State<SystemSheetLayer> {
  // One curve for the layer's life: a new one on each build would add a
  // listener to the route's animation every time.
  late CurvedAnimation _eased = _curve(widget.animation);

  static CurvedAnimation _curve(Animation<double> parent) => CurvedAnimation(
    parent: parent,
    curve: Curves.easeOut,
    reverseCurve: Curves.easeOut.flipped,
  );

  @override
  void didUpdateWidget(SystemSheetLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _eased.dispose();
      _eased = _curve(widget.animation);
    }
  }

  @override
  void dispose() {
    _eased.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final eased = _eased;
    final overStage = widget.overStage;
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight;
        final middle = widget.underBand
            ? (height + kSystemSheetBand) / 2
            : overStage
            ? (height - kSystemSheetBand) * 0.56
            : height * 0.56;
        // Laid out at the board's size, and scaled down where a window has
        // less room than the console's screen.
        final child = ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.max(
              0,
              2 * math.min(middle - kSystemSheetBand, height - middle),
            ),
          ),
          child: FittedBox(fit: BoxFit.scaleDown, child: widget.child),
        );
        return Stack(
          children: [
            Positioned.fill(
              top: kSystemSheetBand,
              // The barrier under it takes the tap outside the sheet.
              child: IgnorePointer(
                child: FadeTransition(
                  opacity: eased,
                  child: ColoredBox(
                    color: widget.scrim ?? context.systemPalette.scrim,
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: middle,
              child: FractionalTranslation(
                translation: const Offset(0, -0.5),
                child: Center(
                  child: FadeTransition(
                    opacity: eased,
                    child: reduced
                        ? child
                        : ScaleTransition(
                            scale: Tween<double>(
                              begin: 0.96,
                              end: 1,
                            ).animate(eased),
                            child: child,
                          ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The sheet: a title, [child] and a row of [actions], on the sheet ground
/// with its edge and shadow, [width] wide.
class SystemSheet extends StatelessWidget {
  /// Creates a [SystemSheet].
  const new({
    required this.title,
    required this.child,
    required this.actions,
    this.foot,
    this.width = 1080,
    this.height,
    super.key,
  });

  /// The title, 44 px bold.
  final String title;

  /// What the sheet says or asks.
  final Widget child;

  /// The foot row, 14 px apart; a [Spacer] pushes the rest to the right.
  final List<Widget> actions;

  /// A lesser choice, centred under [actions] and a thin line.
  final Widget? foot;

  /// The sheet's width.
  final double width;

  /// The sheet's height, with [child] in the room the rest leaves; or null
  /// for its contents'.
  final double? height;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: title,
      child: Material(
        type: MaterialType.transparency,
        child: Container(
          width: width,
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 52, vertical: 44),
          decoration: BoxDecoration(
            color: context.systemPalette.sheet,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: context.systemPalette.line, width: 2),
            boxShadow: [
              BoxShadow(
                color: context.systemPalette.shadow,
                offset: const Offset(0, 30),
                blurRadius: 80,
              ),
            ],
          ),
          child: Column(
            mainAxisSize: height == null ? MainAxisSize.min : MainAxisSize.max,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppText(
                title,
                style: TextStyle(
                  color: context.stagePalette.ink,
                  fontSize: 44,
                  height: 1.1,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 36),
              if (height == null) child else Expanded(child: child),
              const SizedBox(height: 28),
              Row(spacing: 14, children: actions),
              if (foot case final foot?) ...[
                const SizedBox(height: 36),
                ColoredBox(
                  color: context.systemPalette.line,
                  child: const SizedBox(height: 2),
                ),
                const SizedBox(height: 20),
                Center(child: foot),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A button on a sheet or a system screen: 64 px high (or [height]), the
/// [primary] one filled in ink, the [destructive] one in red, the others
/// outlined, or only their label when [quiet].
class SystemButton extends StatelessWidget {
  /// Creates a [SystemButton].
  const new({
    required this.label,
    required this.onPressed,
    this.primary = false,
    this.destructive = false,
    this.quiet = false,
    this.height = 64,
    this.padding = 28,
    this.autofocus = false,
    super.key,
  }) : assert(!(primary && destructive), 'A button has one fill.'),
       assert(!quiet || !(primary || destructive), 'A quiet one has no fill.');

  /// The caption, and the announced label.
  final String label;

  /// Tap action; null disables the button.
  final VoidCallback? onPressed;

  /// Filled in ink: the action the screen is for.
  final bool primary;

  /// Filled in red: the answer that deletes something.
  final bool destructive;

  /// The label alone, muted, with no outline: a lesser choice.
  final bool quiet;

  /// The button's height.
  final double height;

  /// The space on each side of the caption.
  final double padding;

  /// Whether the encoder starts here.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final filled = primary || destructive;
    final fill = primary
        ? context.stagePalette.ink
        : destructive
        ? context.systemPalette.destructive
        : null;
    final ink = primary
        ? context.systemPalette.ground
        : destructive
        ? context.systemPalette.onDestructive
        : quiet
        ? context.stagePalette.muted
        : context.systemPalette.buttonInk;
    final button = Container(
      height: height,
      padding: EdgeInsets.symmetric(horizontal: padding),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(14),
        border: filled || quiet
            ? null
            : Border.all(color: context.systemPalette.line, width: 2),
      ),
      child: AppText(
        label,
        maxLines: 1,
        style: TextStyle(
          color: ink,
          fontSize: 24,
          height: 1.2,
          fontWeight: filled ? FontWeight.w800 : FontWeight.w700,
        ),
      ),
    );
    return FocusableTapTarget(
      onTap: onPressed,
      semanticLabel: label,
      borderRadius: 14,
      autofocus: autofocus,
      child: enabled
          ? PressDim(child: button)
          : Opacity(opacity: 0.45, child: button),
    );
  }
}

/// A primary [SystemButton] that changes in place: one button whose
/// [label] and enabled state change (Start test, Measuring…, Retry).
///
/// Its fill and text colour ease, and its width eases from the old label's
/// to the new one's with its right edge fixed, in 160 ms ease-out. The old
/// label fades out over the first half and the new one fades in over the
/// second, sliding 4 px up into place, both centred, so the two never draw
/// over each other. With reduced motion the labels cross-fade and the width
/// changes at once.
class SystemMorphButton extends StatelessWidget {
  /// Creates a [SystemMorphButton].
  const new({
    required this.label,
    required this.onPressed,
    this.labelKey,
    super.key,
  });

  /// The caption, and the announced label.
  final String label;

  /// Tap action; null dims the button and disables it.
  final VoidCallback? onPressed;

  /// A key for the current label, so a test can tell the states apart.
  final Key? labelKey;

  /// The dim fill: the ink at the disabled buttons' 45 % over a sheet.
  static Color dimFill(BuildContext context) =>
      Color.lerp(context.systemPalette.sheet, context.stagePalette.ink, 0.45)!;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final enabled = onPressed != null;
    final style = DefaultTextStyle.of(context).style.merge(
      TextStyle(
        color: enabled
            ? context.systemPalette.ground
            : context.systemPalette.sheet,
        fontSize: 24,
        height: 1.2,
        fontWeight: FontWeight.w800,
      ),
    );
    final painter = TextPainter(
      text: TextSpan(text: label, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();

    final labels = AnimatedSwitcher(
      duration: kSystemSheetOpen,
      switchInCurve: reduced
          ? Curves.linear
          : const Interval(0.5, 1, curve: Curves.easeOut),
      switchOutCurve: reduced
          ? Curves.linear
          : const Interval(0.5, 1, curve: Curves.easeOut),
      // Every label at its own width, centred on the easing box.
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.center,
        children: [
          for (final child in [...previous, ?current])
            OverflowBox(maxWidth: double.infinity, child: child),
        ],
      ),
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: reduced
            ? child
            : AnimatedBuilder(
                animation: animation,
                child: child,
                builder: (context, child) => Transform.translate(
                  offset: Offset(0, 4 * (1 - animation.value)),
                  child: child,
                ),
              ),
      ),
      child: AppText(label, key: labelKey ?? ValueKey(label), maxLines: 1),
    );
    return FocusableTapTarget(
      onTap: onPressed,
      semanticLabel: label,
      borderRadius: 14,
      child: AnimatedContainer(
        duration: kSystemSheetOpen,
        curve: Curves.easeOut,
        height: 64,
        padding: const EdgeInsets.symmetric(horizontal: 28),
        decoration: BoxDecoration(
          color: enabled ? context.stagePalette.ink : dimFill(context),
          borderRadius: BorderRadius.circular(14),
        ),
        child: AnimatedDefaultTextStyle(
          duration: kSystemSheetOpen,
          curve: Curves.easeOut,
          // On the ambient style, which carries the font: this widget
          // replaces it rather than merging onto it.
          style: style,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: width),
            duration: reduced ? Duration.zero : kSystemSheetOpen,
            curve: Curves.easeOut,
            builder: (context, value, child) =>
                SizedBox(width: value, child: child),
            child: labels,
          ),
        ),
      ),
    );
  }
}
