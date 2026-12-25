import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// A setting with a small round `?` after its title: a tap or an encoder
/// push on it opens a bubble with [title] and [text], over or under the
/// setting, which stays in view.
///
/// The open bubble holds the focus, so the next tap, turn, push or Escape
/// closes it and reaches nothing behind it. The focus then returns to where
/// it was. A bubble that loses the focus closes, as when its menu closes or
/// a sheet opens over it.
///
/// The mark stands where [ExplainMark] is in [child]. It answers a finger in
/// more room than it draws in, and that room moves nothing.
class Explained extends StatefulWidget {
  /// Creates an [Explained].
  const new({
    required this.title,
    required this.text,
    required this.child,
    this.onOpen,
    super.key,
  });

  /// The setting's name.
  final String title;

  /// What it does, in one or two sentences; null shows no mark.
  final String? text;

  /// The setting, with an [ExplainMark] after its title.
  final Widget child;

  /// Told when the bubble opens and when it closes, for a panel that closes
  /// by itself.
  final ValueChanged<bool>? onOpen;

  @override
  State<Explained> createState() => _ExplainedState();
}

class _ExplainedState extends State<Explained>
    with SingleTickerProviderStateMixin {
  final LayerLink _place = LayerLink();
  OverlayPortalController _portal = OverlayPortalController();

  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
    reverseDuration: const Duration(milliseconds: 120),
  );

  /// Holds the focus while the bubble is open.
  final FocusNode _bubble = FocusNode(
    debugLabel: 'explain bubble',
    skipTraversal: true,
  );

  /// What had the focus before.
  FocusNode? _before;

  bool _open = false;

  @override
  void didUpdateWidget(Explained oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text == null && _portal.isShowing) {
      if (_open) widget.onOpen?.call(false);
      _open = false;
      _returnFocus();
      _portal = OverlayPortalController();
      _motion.value = 0;
    }
  }

  @override
  void dispose() {
    if (_open) widget.onOpen?.call(false);
    _bubble.dispose();
    _motion.dispose();
    super.dispose();
  }

  /// Puts the focus back, unless something else has taken it.
  void _returnFocus() {
    final before = _before;
    _before = null;
    if (!_bubble.hasFocus) return;
    // A scope with nothing chosen in it gets the focus back that way.
    if (before == null || before is FocusScopeNode || before.context == null) {
      _bubble.unfocus();
    } else {
      before.requestFocus();
    }
  }

  void _toggle() => _open ? _close() : _show();

  void _show() {
    setState(() => _open = true);
    _portal.show();
    _before = FocusManager.instance.primaryFocus;
    _bubble.requestFocus();
    widget.onOpen?.call(true);
    if (MediaQuery.disableAnimationsOf(context)) {
      _motion.value = 1;
    } else {
      _motion.forward();
    }
  }

  void _close() => unawaited(_shrink());

  Future<void> _shrink() async {
    if (!_open || !mounted) return;
    setState(() => _open = false);
    _returnFocus();
    widget.onOpen?.call(false);
    if (MediaQuery.disableAnimationsOf(context)) {
      _motion.value = 0;
    } else {
      // Opened again while it closes, the turn is cancelled and never ends.
      await _motion.reverse();
    }
    if (mounted && !_open) _portal.hide();
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    if (text == null) return widget.child;
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayChildBuilder: (context, info) => _BubbleLayer(
        info: info,
        motion: _motion,
        open: _open,
        focus: _bubble,
        onClose: _close,
        title: widget.title,
        text: text,
      ),
      child: _ReachingStack(
        children: [
          _ExplainPlace(link: _place, child: widget.child),
          Positioned(
            left: 0,
            top: 0,
            child: CompositedTransformFollower(
              link: _place,
              showWhenUnlinked: false,
              targetAnchor: Alignment.center,
              followerAnchor: Alignment.center,
              child: _Mark(
                key: Key('explain_${widget.title}'),
                title: widget.title,
                open: _open,
                onPressed: _toggle,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// [title] with the room for the `?` of the [Explained] around it; only
/// [title] without one.
class ExplainMark extends StatelessWidget {
  /// Creates an [ExplainMark].
  const new({required this.title, super.key});

  /// The setting's title.
  final Widget title;

  /// The mark's size.
  static const double size = 28;

  @override
  Widget build(BuildContext context) {
    final link = context
        .dependOnInheritedWidgetOfExactType<_ExplainPlace>()
        ?.link;
    if (link == null) return title;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: title),
        const SizedBox(width: 12),
        // No height of its own, so a title smaller than the mark keeps its
        // line.
        CompositedTransformTarget(
          link: link,
          child: const SizedBox(width: size),
        ),
      ],
    );
  }
}

/// Tells the [ExplainMark] inside where the mark hangs from.
class _ExplainPlace extends InheritedWidget {
  const new({required this.link, required super.child});

  final LayerLink link;

  @override
  bool updateShouldNotify(_ExplainPlace oldWidget) => link != oldWidget.link;
}

/// A stack that lets the mark answer a finger past the stack's edge, where
/// the title is close to it.
class _ReachingStack extends Stack {
  const new({required super.children})
    : super(fit: StackFit.passthrough, clipBehavior: Clip.none);

  @override
  RenderStack createRenderObject(BuildContext context) => _RenderReachingStack(
    textDirection: Directionality.maybeOf(context),
    fit: fit,
    clipBehavior: clipBehavior,
  );
}

class _RenderReachingStack extends RenderStack {
  new({super.textDirection, super.fit, super.clipBehavior});

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!hitTestChildren(result, position: position)) return false;
    result.add(BoxHitTestEntry(this, position));
    return true;
  }
}

/// The round `?`: outlined, filled while its bubble is open, with a sky ring
/// while it has the encoder's focus.
class _Mark extends StatefulWidget {
  const new({
    required this.title,
    required this.open,
    required this.onPressed,
    super.key,
  });

  final String title;
  final bool open;
  final VoidCallback onPressed;

  @override
  State<_Mark> createState() => _MarkState();
}

class _MarkState extends State<_Mark> {
  /// The room that answers a finger.
  static const Size _touch = Size(64, 56);

  bool _focused = false;
  bool _pressed = false;

  void _press(bool pressed) => setState(() => _pressed = pressed);

  @override
  Widget build(BuildContext context) {
    final palette = context.setupPalette;
    final still = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      button: true,
      expanded: widget.open,
      label: context.l10n.explainSetting(widget.title),
      excludeSemantics: true,
      onTap: widget.onPressed,
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        child: Actions(
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) => widget.onPressed(),
            ),
          },
          child: Focus(
            onFocusChange: (focused) => setState(() => _focused = focused),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (_) => _press(true),
              onTapUp: (_) => _press(false),
              onTapCancel: () => _press(false),
              onTap: widget.onPressed,
              child: SizedBox.fromSize(
                size: _touch,
                child: Center(
                  child: AnimatedOpacity(
                    opacity: _pressed ? 0.6 : 1,
                    duration: _pressed || still
                        ? Duration.zero
                        : const Duration(milliseconds: 150),
                    curve: Curves.easeOut,
                    child: AnimatedContainer(
                      duration: still
                          ? Duration.zero
                          : const Duration(milliseconds: 150),
                      curve: Curves.easeOut,
                      width: ExplainMark.size,
                      height: ExplainMark.size,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: widget.open
                            ? palette.ink
                            : palette.ink.withValues(alpha: 0),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: widget.open ? palette.ink : palette.dim,
                          width: 2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: _focused
                                ? palette.focus
                                : palette.focus.withValues(alpha: 0),
                            blurStyle: BlurStyle.outer,
                            spreadRadius: 3,
                          ),
                        ],
                      ),
                      child: AppText(
                        '?',
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(
                          color: widget.open ? palette.ground : palette.muted,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          height: 1,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The bubble in the page's overlay, under a layer that closes it wherever
/// it is touched. It is drawn at the setting's own scale.
class _BubbleLayer extends StatelessWidget {
  const new({
    required this.info,
    required this.motion,
    required this.open,
    required this.focus,
    required this.onClose,
    required this.title,
    required this.text,
  });

  final OverlayChildLayoutInfo info;
  final Animation<double> motion;
  final bool open;
  final FocusNode focus;
  final VoidCallback onClose;
  final String title;
  final String text;

  /// Escape, Enter and Space close the bubble. Any other key goes on.
  KeyEventResult _key(FocusNode _, KeyEvent event) {
    final closes = switch (event.logicalKey) {
      LogicalKeyboardKey.escape ||
      LogicalKeyboardKey.enter ||
      LogicalKeyboardKey.numpadEnter ||
      LogicalKeyboardKey.space => true,
      _ => false,
    };
    if (!closes) return KeyEventResult.ignored;
    if (event is KeyDownEvent) onClose();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final setting = MatrixUtils.transformRect(
      info.childPaintTransform,
      Offset.zero & info.childSize,
    );
    final scale = setting.width / info.childSize.width;
    final palette = context.setupPalette;
    final board = context.soundBoardPalette;
    final place = _BubblePlace(
      Rect.fromLTWH(
        setting.left / scale,
        setting.top / scale,
        setting.width / scale,
        setting.height / scale,
      ),
      info.overlaySize / scale,
    );
    return Actions(
      actions: {
        StageEncoderTurnIntent: CallbackAction<StageEncoderTurnIntent>(
          onInvoke: (_) => onClose(),
        ),
        StageEncoderPressIntent: CallbackAction<StageEncoderPressIntent>(
          onInvoke: (_) => onClose(),
        ),
      },
      child: Focus(
        focusNode: focus,
        onKeyEvent: _key,
        onFocusChange: (focused) {
          if (!focused) onClose();
        },
        child: IgnorePointer(
          ignoring: !open,
          child: Listener(
            key: const Key('explain_scrim'),
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) => onClose(),
            child: FittedBox(
              alignment: Alignment.topLeft,
              child: SizedBox.fromSize(
                size: place.room,
                child: CustomSingleChildLayout(
                  delegate: place,
                  child: AnimatedBuilder(
                    animation: motion,
                    builder: (context, child) {
                      final t = Curves.easeOut.transform(motion.value);
                      return Opacity(
                        opacity: t,
                        child: Transform.scale(
                          scale: lerpDouble(0.94, 1, t),
                          alignment: place.above
                              ? Alignment.bottomCenter
                              : Alignment.topCenter,
                          child: child,
                        ),
                      );
                    },
                    child: Semantics(
                      container: true,
                      liveRegion: true,
                      child: Container(
                        key: const Key('explain_bubble'),
                        width: _BubblePlace.width,
                        padding: const EdgeInsets.fromLTRB(30, 26, 30, 28),
                        decoration: BoxDecoration(
                          color: board.popover,
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: [
                            BoxShadow(
                              color: board.popoverShadow,
                              blurRadius: 40,
                              // Away from the setting, so it never darkens it.
                              offset: Offset(0, place.above ? -14 : 14),
                            ),
                          ],
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 8,
                          children: [
                            AppText(
                              title,
                              style: TextStyle(
                                color: palette.ink,
                                fontSize: 24,
                                fontWeight: FontWeight.w700,
                                height: 1.25,
                              ),
                            ),
                            AppText(
                              text,
                              style: TextStyle(
                                color: palette.buttonText,
                                fontSize: 23,
                                fontWeight: FontWeight.w400,
                                height: 1.4,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Stands the bubble over the setting, or under it when there is little
/// room over it and more under it.
class _BubblePlace extends SingleChildLayoutDelegate {
  const new(this.setting, this.room);

  /// The setting.
  final Rect setting;

  /// The whole screen.
  final Size room;

  static const double width = 596;

  static const double _gap = 8;

  /// The least it keeps from the screen's edge.
  static const double _edge = 16;

  /// What a bubble needs over the setting.
  static const double _enough = 320;

  bool get above =>
      setting.top >= _enough || setting.top >= room.height - setting.bottom;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(const EdgeInsets.all(_edge));

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    double within(double at, double most) =>
        at.clamp(_edge, most < _edge ? _edge : most);
    return Offset(
      within(setting.left + 10, size.width - childSize.width - _edge),
      within(
        above ? setting.top - _gap - childSize.height : setting.bottom + _gap,
        size.height - childSize.height - _edge,
      ),
    );
  }

  @override
  bool shouldRelayout(_BubblePlace oldDelegate) =>
      setting != oldDelegate.setting || room != oldDelegate.room;
}
