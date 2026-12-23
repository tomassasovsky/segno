import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart';

/// How the board's colours and fades ease: off quickly, and softly home.
const Curve boardEase = Curves.ease;

/// How long a colour of the board takes to change, and a pressed thing to
/// come back.
const Duration boardBack = Duration(milliseconds: 250);

/// A button of the pedalboard. A finger on it shrinks it or lights it at
/// once, and it eases back when the finger goes.
class BoardTap extends StatefulWidget {
  /// Creates a [BoardTap].
  const new({
    required this.onTap,
    required this.child,
    this.pressedChild,
    this.semanticLabel,
    this.selected,
    this.borderRadius = 6,
    this.shrink = 1,
    this.color,
    this.pressedColor,
    this.shadows = const [],
    this.into = Duration.zero,
    this.back = boardBack,
    super.key,
  });

  /// What a tap does; null makes it inert.
  final VoidCallback? onTap;

  /// The button.
  final Widget child;

  /// What it shows while a finger is on it, or null for [child].
  final Widget? pressedChild;

  /// What a screen reader calls it.
  final String? semanticLabel;

  /// Whether it is the chosen one of a set.
  final bool? selected;

  /// Its corner radius, for its ground and the focus ring.
  final double borderRadius;

  /// Its size with a finger on it, where 1 is its own.
  final double shrink;

  /// Its ground, or null for none.
  final Color? color;

  /// Its ground with a finger on it, or null for [color].
  final Color? pressedColor;

  /// The shadows its ground throws.
  final List<BoxShadow> shadows;

  /// How long it takes to answer a finger.
  final Duration into;

  /// How long it takes to come back.
  final Duration back;

  @override
  State<BoardTap> createState() => _BoardTapState();
}

class _BoardTapState extends State<BoardTap> {
  Offset? _at;

  void _release() {
    if (_at != null && mounted) setState(() => _at = null);
  }

  @override
  Widget build(BuildContext context) {
    final down = _at != null;
    final time = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : down
        ? widget.into
        : widget.back;
    final pressed = widget.pressedColor ?? widget.color;
    final color = widget.color ?? pressed?.withValues(alpha: 0);
    var child = down ? widget.pressedChild ?? widget.child : widget.child;
    if (color != null) {
      child = AnimatedContainer(
        duration: time,
        curve: boardEase,
        decoration: BoxDecoration(
          color: down ? pressed : color,
          borderRadius: BorderRadius.circular(widget.borderRadius),
          boxShadow: widget.shadows,
        ),
        child: child,
      );
    }
    if (widget.shrink != 1) {
      child = AnimatedScale(
        scale: down ? widget.shrink : 1,
        duration: time,
        curve: boardEase,
        child: child,
      );
    }
    return Listener(
      onPointerDown: widget.onTap == null
          ? null
          : (event) => setState(() => _at = event.position),
      // A finger that goes on to slide or scroll is not pressing it.
      onPointerMove: (event) {
        final at = _at;
        if (at != null && (event.position - at).distance > kTouchSlop) {
          _release();
        }
      },
      onPointerUp: (_) => _release(),
      onPointerCancel: (_) => _release(),
      child: FocusableTapTarget(
        onTap: widget.onTap,
        semanticLabel: widget.semanticLabel,
        selected: widget.selected,
        borderRadius: widget.borderRadius,
        child: child,
      ),
    );
  }
}

/// Builds with [color], easing to it when it changes.
class BoardTint extends StatelessWidget {
  /// Creates a [BoardTint].
  const new({required this.color, required this.builder, super.key});

  /// The colour it goes to.
  final Color color;

  /// Draws with the colour it is at.
  final Widget Function(BuildContext context, Color color) builder;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<Color?>(
    tween: ColorTween(end: color),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : boardBack,
    curve: boardEase,
    builder: (context, now, _) => builder(context, now ?? color),
  );
}
