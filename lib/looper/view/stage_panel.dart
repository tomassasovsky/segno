import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/common/explain.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';
import 'package:segno/looper/view/stage_top_bar.dart';
import 'package:segno/theme/stage_panel_palette.dart';
import 'package:segno/theme/theme.dart';

/// The one panel or menu open over the stage. The band stays live under
/// a layer, so a tap on another of its openers closes the open layer at
/// once and opens its own in the same place, never one over the other.
abstract final class StageLayers {
  static VoidCallback? _dismiss;
  static VoidCallback? _close;

  /// A layer opened: [dismiss] closes it at once, [close] with its motion.
  static void opened({
    required VoidCallback dismiss,
    required VoidCallback close,
  }) {
    _dismiss = dismiss;
    _close = close;
  }

  /// The layer [dismiss] closes is gone.
  static void closed(VoidCallback dismiss) {
    if (_dismiss != dismiss) return;
    _dismiss = null;
    _close = null;
  }

  /// Closes the open layer at once, if any, before another opens.
  static void dismissOpen() {
    final dismiss = _dismiss;
    _dismiss = null;
    _close = null;
    dismiss?.call();
  }

  /// Closes the open layer with its motion: its opener tapped again.
  static void closeOpen() => _close?.call();
}

/// A panel that hangs from the top band over the stage (SEG-232, `Tempo:
/// the tempo panel`, `Backing: the backing panel`): the stage under the
/// band dims to 40% and keeps playing, and the sheet sits 12 px under the
/// band at its trailing edge, or at the [corner] under the control that
/// opened it.
///
/// It opens as the stage menu does: in 160 ms, eased out, the sheet fades
/// in, comes down 24 px and grows from 88% from its [corner]; it closes
/// the same way in 120 ms. With reduced motion it only fades. A tap on the
/// dimmed stage, Escape, Done and locking close it.
///
/// The encoder moves between its controls and presses the one in focus; a
/// press with nothing in focus closes the panel.
class StagePanelLayer extends StatefulWidget {
  /// Creates a [StagePanelLayer].
  const new({
    required this.onClose,
    required this.width,
    required this.builder,
    required this.semanticLabel,
    this.corner = Alignment.topRight,
    this.panelKey,
    this.scrimKey,
    super.key,
  });

  /// Hides the layer, after its closing motion.
  final VoidCallback onClose;

  /// The sheet's width, the board's.
  final double width;

  /// The sheet's contents; `close` runs the closing motion and then
  /// [onClose].
  final Widget Function(BuildContext context, VoidCallback close) builder;

  /// What a screen reader calls the panel.
  final String semanticLabel;

  /// The corner of the stage the sheet hangs in and grows from.
  final Alignment corner;

  /// The sheet's key.
  final Key? panelKey;

  /// The dimmed stage's key.
  final Key? scrimKey;

  /// The sheet's gap under the band.
  static const double drop = 12;

  /// The least room the sheet leaves at the screen's edges.
  static const double edge = 24;

  @override
  State<StagePanelLayer> createState() => _StagePanelLayerState();
}

class _StagePanelLayerState extends State<StagePanelLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 120),
  );

  late final CurvedAnimation _eased = CurvedAnimation(
    parent: _motion,
    curve: Curves.easeOut,
    reverseCurve: Curves.easeOut.flipped,
  );

  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'stage panel');

  final ValueNotifier<double> _scale = ValueNotifier(1);

  bool _closing = false;

  @override
  void initState() {
    super.initState();
    StageLayers.opened(dismiss: _dismiss, close: () => unawaited(_close()));
    _motion.forward();
    // After the first frame: a scope that is not in the focus tree yet
    // cannot take the focus.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scope.requestFocus();
    });
  }

  @override
  void dispose() {
    StageLayers.closed(_dismiss);
    _eased.dispose();
    _motion.dispose();
    _scope.dispose();
    _scale.dispose();
    super.dispose();
  }

  /// Another layer opens: this one goes at once.
  void _dismiss() {
    if (_closing || !mounted) return;
    _closing = true;
    widget.onClose();
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    await _motion.reverse();
    if (mounted) widget.onClose();
  }

  /// A turn moves the focus between the panel's controls; the first turn
  /// lands on the first.
  void _turn(int delta) {
    if (!_scope.hasFocus) return;
    if (_scope.focusedChild == null) {
      _scope.traversalDescendants.firstOrNull?.requestFocus();
      return;
    }
    for (var step = 0; step < delta.abs(); step++) {
      final node = FocusManager.instance.primaryFocus;
      if (node == null) return;
      delta > 0 ? node.nextFocus() : node.previousFocus();
    }
  }

  /// A press presses the control in focus, or closes the panel.
  void _press() {
    final focused = _scope.focusedChild?.context;
    if (focused == null) {
      unawaited(_close());
      return;
    }
    Actions.maybeInvoke(focused, const ActivateIntent());
  }

  /// Keeps a key the panel does not use from the stage under it, whose
  /// shortcuts would run behind the scrim (C clears every track, Space
  /// plays). A Command or Control chord goes to the system.
  KeyEventResult _keepKey(FocusNode _, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    return keyboard.isMetaPressed || keyboard.isControlPressed
        ? KeyEventResult.skipRemainingHandlers
        : KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return BlocListener<StageLockCubit, StageLockState>(
      listenWhen: (before, now) => now.locked && !before.locked,
      listener: (_, _) => unawaited(_close()),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _keepKey,
        child: Shortcuts(
          shortcuts: WidgetsApp.defaultShortcuts,
          child: Actions(
            actions: <Type, Action<Intent>>{
              DismissIntent: CallbackAction<DismissIntent>(
                onInvoke: (_) => _close(),
              ),
              StageEncoderPressIntent: CallbackAction<StageEncoderPressIntent>(
                onInvoke: (_) => _press(),
              ),
              StageEncoderTurnIntent: CallbackAction<StageEncoderTurnIntent>(
                onInvoke: (intent) => _turn(intent.delta),
              ),
            },
            child: FocusScope(
              node: _scope,
              child: Stack(
                children: [
                  // Under the band, which stays live.
                  Positioned.fill(
                    top: StageTopBar.height,
                    child: GestureDetector(
                      key: widget.scrimKey,
                      behavior: HitTestBehavior.opaque,
                      onTap: _close,
                      child: FadeTransition(
                        opacity: _eased,
                        child: ColoredBox(color: context.stagePalette.scrim),
                      ),
                    ),
                  ),
                  Positioned(
                    top: StageTopBar.height + StagePanelLayer.drop,
                    right: StagePanelLayer.edge,
                    left: StagePanelLayer.edge,
                    bottom: StagePanelLayer.edge,
                    child: Align(
                      alignment: widget.corner,
                      // Scaled down as one piece in a window too small
                      // for it.
                      child: _PanelFit(
                        scale: _scale,
                        alignment: widget.corner,
                        child: AnimatedBuilder(
                          animation: _eased,
                          builder: (context, child) {
                            final t = _eased.value;
                            return Opacity(
                              opacity: t,
                              child: reduced
                                  ? child
                                  : Transform.translate(
                                      offset: Offset(0, -24 * (1 - t)),
                                      child: Transform.scale(
                                        scale: 0.88 + 0.12 * t,
                                        alignment: widget.corner,
                                        child: child,
                                      ),
                                    ),
                            );
                          },
                          child: Semantics(
                            container: true,
                            explicitChildNodes: true,
                            label: widget.semanticLabel,
                            child: StagePanelSheet(
                              key: widget.panelKey,
                              width: widget.width,
                              child: StagePanelScale(
                                notifier: _scale,
                                child: Builder(
                                  builder: (context) =>
                                      widget.builder(context, _close),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How far the panel around it is scaled down to fit its window: 1 at its
/// own size.
class StagePanelScale extends InheritedNotifier<ValueNotifier<double>> {
  /// Creates a [StagePanelScale].
  const new({required super.notifier, required super.child, super.key});

  /// The scale of the panel around [context]; it rebuilds with it.
  static double of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<StagePanelScale>()
          ?.notifier
          ?.value ??
      1;
}

/// Scales the panel down as one piece, and notes the scale in [scale] after
/// the frame that changed it.
class _PanelFit extends FittedBox {
  const new({
    required this.scale,
    required super.alignment,
    required super.child,
  }) : super(fit: BoxFit.scaleDown);

  final ValueNotifier<double> scale;

  @override
  RenderFittedBox createRenderObject(BuildContext context) => _RenderPanelFit(
    scale: scale,
    alignment: alignment,
    textDirection: Directionality.maybeOf(context),
  );
}

class _RenderPanelFit extends RenderFittedBox {
  new({
    required this.scale,
    required super.alignment,
    required super.textDirection,
  }) : super(fit: BoxFit.scaleDown);

  final ValueNotifier<double> scale;

  @override
  void performLayout() {
    super.performLayout();
    final natural = child!.size;
    if (natural.isEmpty) return;
    final fitted = applyBoxFit(fit, natural, size).destination;
    final now = fitted.width / natural.width;
    if (now == scale.value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) scale.value = now;
    });
  }
}

/// The panel's sheet: 28 inside a 2 px edge, radius 20, with the board's
/// shadow.
class StagePanelSheet extends StatelessWidget {
  /// Creates a [StagePanelSheet].
  const new({required this.width, required this.child, super.key});

  /// The sheet's width.
  final double width;

  /// Its contents.
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: Container(
      width: width,
      // The board's 28 inside the 2 px edge.
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: context.stagePalette.sheet,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.stagePalette.edge, width: 2),
        boxShadow: [
          BoxShadow(
            color: context.stagePalette.shadow,
            offset: const Offset(0, 24),
            blurRadius: 60,
          ),
        ],
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(color: context.stagePalette.ink),
        child: child,
      ),
    ),
  );
}

/// A control the panels draw: a tap target that the keyboard and the
/// encoder reach, with a white ring inside it while it has the focus. The
/// ring is drawn over the control, so it moves nothing.
class StagePanelTap extends StatefulWidget {
  /// Creates a [StagePanelTap].
  const new({
    required this.onTap,
    required this.child,
    required this.radius,
    this.semanticLabel,
    this.selected,
    super.key,
  });

  /// What a tap does; null while it can't be used.
  final VoidCallback? onTap;

  /// The control.
  final Widget child;

  /// Its corner radius, for the focus ring.
  final double radius;

  /// What a screen reader calls it, in place of its text.
  final String? semanticLabel;

  /// Whether it is the chosen one of a row of choices.
  final bool? selected;

  @override
  State<StagePanelTap> createState() => _StagePanelTapState();
}

class _StagePanelTapState extends State<StagePanelTap> {
  bool _focused = false;

  static const _activators = <ShortcutActivator, Intent>{
    SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
    SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
    SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
  };

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final label = widget.semanticLabel;
    return MergeSemantics(
      child: Semantics(
        button: true,
        enabled: enabled,
        selected: widget.selected,
        label: label,
        child: FocusableActionDetector(
          enabled: enabled,
          mouseCursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
          shortcuts: _activators,
          actions: <Type, Action<Intent>>{
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                widget.onTap?.call();
                return null;
              },
            ),
          },
          onShowFocusHighlight: (value) {
            if (value != _focused) setState(() => _focused = value);
          },
          child: GestureDetector(
            onTap: widget.onTap,
            behavior: HitTestBehavior.opaque,
            child: Container(
              foregroundDecoration: _focused
                  ? BoxDecoration(
                      borderRadius: BorderRadius.circular(widget.radius),
                      border: Border.all(
                        color: context.stagePalette.ink,
                        width: 2,
                      ),
                    )
                  : null,
              child: StagePressed(
                enabled: enabled,
                child: label == null
                    ? widget.child
                    : ExcludeSemantics(child: widget.child),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Touch feedback without a ripple (brief rule 10): the moment a finger
/// lands on [child] it dims to 40 %, and when the finger lifts or slides
/// away it eases back over 150 ms. It does not take the touch: the control
/// under it still gets the tap.
class StagePressed extends StatefulWidget {
  /// Creates a [StagePressed].
  const new({required this.child, this.enabled = true, super.key});

  /// The control's content.
  final Widget child;

  /// Whether a touch shows; a control that can't be used does not respond.
  final bool enabled;

  /// How far it dims while pressed.
  static const double pressedOpacity = 0.4;

  /// How long it takes to come back.
  static const Duration release = Duration(milliseconds: 150);

  @override
  State<StagePressed> createState() => _StagePressedState();
}

class _StagePressedState extends State<StagePressed> {
  bool _down = false;

  void _set(bool down) {
    if (down == _down) return;
    setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: widget.enabled ? (_) => _set(true) : null,
    onPointerMove: (event) {
      final size = context.size;
      if (size != null && !(Offset.zero & size).contains(event.localPosition)) {
        _set(false);
      }
    },
    onPointerUp: (_) => _set(false),
    onPointerCancel: (_) => _set(false),
    child: AnimatedOpacity(
      // At once on the way down, eased on the way back.
      duration: _down ? Duration.zero : StagePressed.release,
      curve: Curves.easeOut,
      opacity: _down ? StagePressed.pressedOpacity : 1,
      child: widget.child,
    ),
  );
}

/// A panel button (`btn` on the boards): radius 14, `#24242C` with white
/// text, or white with dark text when [strong]; [width] wide, or 26 either
/// side of its label.
class StagePanelButton extends StatelessWidget {
  /// Creates a [StagePanelButton].
  const new({
    required this.label,
    required this.onTap,
    this.width,
    this.height = 72,
    this.fontSize = 26,
    this.strong = false,
    this.semanticLabel,
    super.key,
  });

  /// The word on it.
  final String label;

  /// What a tap does; null while it can't be used.
  final VoidCallback? onTap;

  /// Its width; null fits the label.
  final double? width;

  /// Its height.
  final double height;

  /// The label's size.
  final double fontSize;

  /// White, the panel's main action.
  final bool strong;

  /// What a screen reader calls it, when the label is a sign.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final ink = strong
        ? context.stagePanelPalette.onInk
        : context.stagePalette.ink;
    return StagePanelTap(
      onTap: onTap,
      radius: 14,
      semanticLabel: semanticLabel,
      child: Opacity(
        opacity: onTap == null ? 0.4 : 1,
        child: Container(
          width: width,
          height: height,
          alignment: Alignment.center,
          padding: width == null
              ? const EdgeInsets.symmetric(horizontal: 26)
              : null,
          decoration: BoxDecoration(
            color: strong
                ? context.stagePalette.ink
                : context.stagePanelPalette.button,
            borderRadius: BorderRadius.circular(14),
          ),
          child: AppText(
            label,
            maxLines: 1,
            style: TextStyle(
              color: ink,
              fontSize: fontSize,
              fontWeight: FontWeight.w700,
              height: 1,
            ),
          ),
        ),
      ),
    );
  }
}

/// A section's heading: 18, bold, capitals spaced 1.4, faint.
class StagePanelLabel extends StatelessWidget {
  /// Creates a [StagePanelLabel].
  const new(this.text, {super.key});

  /// The heading.
  final String text;

  @override
  Widget build(BuildContext context) => AppText(
    text.toUpperCase(),
    maxLines: 1,
    style: TextStyle(
      color: context.stagePanelPalette.faint,
      fontSize: 18,
      fontWeight: FontWeight.w700,
      letterSpacing: 1.4,
      height: 1.2,
    ),
  );
}

/// A row of choices (`seg` on the boards): cells 64 high with 6 between
/// them on a `#17171C` ground 6 in, the chosen one white.
class StagePanelChoices<T> extends StatelessWidget {
  /// Creates a [StagePanelChoices].
  const new({
    required this.values,
    required this.labelOf,
    required this.selected,
    required this.onSelected,
    this.keyOf,
    this.enabled = true,
    super.key,
  });

  /// The choices, in order.
  final List<T> values;

  /// What each is called.
  final String Function(T value) labelOf;

  /// Each cell's key.
  final Key Function(T value)? keyOf;

  /// The chosen one, or null while it is not known.
  final T? selected;

  /// Picks one.
  final ValueChanged<T> onSelected;

  /// Whether a choice can be made now.
  final bool enabled;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: enabled ? 1 : 0.4,
    child: Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: context.stagePanelPalette.choices,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        spacing: 6,
        children: [
          for (final value in values)
            Expanded(
              child: StagePanelTap(
                key: keyOf?.call(value),
                radius: 10,
                selected: value == selected,
                onTap: enabled ? () => onSelected(value) : null,
                child: AnimatedContainer(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  curve: Curves.easeOut,
                  height: 64,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: value == selected
                        ? context.stagePalette.ink
                        : context.stagePanelPalette.choices,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: AppText(
                    labelOf(value),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: value == selected
                          ? context.stagePanelPalette.onInk
                          : context.stagePalette.muted,
                      fontSize: 22,
                      fontWeight: value == selected
                          ? FontWeight.w700
                          : FontWeight.w600,
                      height: 1,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// A heading over its row of choices, 10 apart. A [note] (why the row
/// can't be used, or what it does) sits on the heading's line at its end,
/// one line, so the panel keeps its size whatever it says.
class StagePanelSection extends StatelessWidget {
  /// Creates a [StagePanelSection].
  const new({
    required this.heading,
    required this.child,
    this.explain,
    this.note,
    this.noteKey,
    super.key,
  });

  /// The heading.
  final String heading;

  /// What the setting does, behind a `?` after the heading, or null for
  /// none.
  final String? explain;

  /// The row.
  final Widget child;

  /// The sentence at the heading's end, or null.
  final String? note;

  /// The sentence's key.
  final Key? noteKey;

  @override
  Widget build(BuildContext context) {
    final note = this.note;
    return Explained(
      title: heading,
      text: explain,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Row(
            spacing: 16,
            children: [
              ExplainMark(title: StagePanelLabel(heading)),
              Expanded(
                child: note == null
                    ? const SizedBox.shrink()
                    : Align(
                        alignment: Alignment.centerRight,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: AppText(
                            note,
                            key: noteKey,
                            maxLines: 1,
                            style: TextStyle(
                              color: context.stagePalette.muted,
                              fontSize: 18,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ),
              ),
            ],
          ),
          child,
        ],
      ),
    );
  }
}

/// A level on the boards' slider: the heading and the value over a 12 px
/// track, white up to a 32 px white knob. A touch or a drag moves it and
/// lets go to keep it; the arrow keys step it; a double tap puts back
/// [onReset]'s value.
class StagePanelSlider extends StatefulWidget {
  /// Creates a [StagePanelSlider].
  const new({
    required this.label,
    required this.readoutOf,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
    this.onReset,
    this.subject,
    this.enabled = true,
    super.key,
  });

  /// The heading.
  final String label;

  /// The value the readout shows for a position in `0..1`.
  final String Function(double value) readoutOf;

  /// The position in `0..1`.
  final double value;

  /// Keeps a position, at the end of a touch or a key.
  final ValueChanged<double> onChanged;

  /// What a screen reader calls it, when the heading is not enough.
  final String? semanticLabel;

  /// Puts back the default.
  final VoidCallback? onReset;

  /// What the value belongs to, when that can change under a finger: another
  /// subject drops the drag in hand.
  final Object? subject;

  /// Whether it can be moved now.
  final bool enabled;

  /// One key's step.
  static const double step = 0.02;

  @override
  State<StagePanelSlider> createState() => _StagePanelSliderState();
}

class _StagePanelSliderState extends State<StagePanelSlider> {
  /// The position under a finger, not kept yet.
  double? _draft;
  bool _focused = false;

  static const double _knob = 32;

  @override
  void didUpdateWidget(StagePanelSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Off, it no longer hears the drag end.
    if (widget.subject != oldWidget.subject || !widget.enabled) _draft = null;
  }

  double _at(Offset local, double width) =>
      ((local.dx - _knob / 2) / (width - _knob)).clamp(0.0, 1.0);

  void _keep(double value) {
    setState(() => _draft = null);
    widget.onChanged(value);
  }

  void _step(double by) => _keep((widget.value + by).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    final value = (_draft ?? widget.value).clamp(0.0, 1.0);
    final readout = widget.readoutOf(value);
    final enabled = widget.enabled;
    return Semantics(
      slider: true,
      enabled: enabled,
      label: widget.semanticLabel ?? widget.label,
      value: readout,
      increasedValue: widget.readoutOf(
        (value + StagePanelSlider.step).clamp(0.0, 1.0),
      ),
      decreasedValue: widget.readoutOf(
        (value - StagePanelSlider.step).clamp(0.0, 1.0),
      ),
      onIncrease: enabled ? () => _step(StagePanelSlider.step) : null,
      onDecrease: enabled ? () => _step(-StagePanelSlider.step) : null,
      child: ExcludeSemantics(
        child: FocusableActionDetector(
          enabled: enabled,
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.arrowRight): _StepIntent(1),
            SingleActivator(LogicalKeyboardKey.arrowUp): _StepIntent(1),
            SingleActivator(LogicalKeyboardKey.arrowLeft): _StepIntent(-1),
            SingleActivator(LogicalKeyboardKey.arrowDown): _StepIntent(-1),
          },
          actions: <Type, Action<Intent>>{
            _StepIntent: CallbackAction<_StepIntent>(
              onInvoke: (intent) {
                _step(intent.sign * StagePanelSlider.step);
                return null;
              },
            ),
          },
          onShowFocusHighlight: (value) {
            if (value != _focused) setState(() => _focused = value);
          },
          child: Opacity(
            opacity: enabled ? 1 : 0.4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Expanded(child: StagePanelLabel(widget.label)),
                    AppText(
                      readout,
                      maxLines: 1,
                      style: TextStyle(
                        color: context.stagePalette.ink,
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        height: 1.2,
                      ),
                    ),
                  ],
                ),
                // The track sits 10 under the heading, as on the boards;
                // the knob's box starts at the heading and hangs 10 under
                // the track, outside the slider's own height.
                SizedBox(
                  height: _knob - 10,
                  child: OverflowBox(
                    maxHeight: _knob,
                    alignment: Alignment.topCenter,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final width = constraints.maxWidth;
                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapUp: enabled
                              ? (details) =>
                                    _keep(_at(details.localPosition, width))
                              : null,
                          onDoubleTap: enabled ? widget.onReset : null,
                          onHorizontalDragStart: enabled
                              ? (details) => setState(
                                  () => _draft = _at(
                                    details.localPosition,
                                    width,
                                  ),
                                )
                              : null,
                          // With no draft the drag was dropped.
                          onHorizontalDragUpdate: enabled
                              ? (details) {
                                  if (_draft == null) return;
                                  setState(
                                    () => _draft = _at(
                                      details.localPosition,
                                      width,
                                    ),
                                  );
                                }
                              : null,
                          onHorizontalDragEnd: enabled
                              ? (_) {
                                  if (_draft case final draft?) _keep(draft);
                                }
                              : null,
                          onHorizontalDragCancel: () =>
                              setState(() => _draft = null),
                          // The knob rises 10 over the track and hangs 10 under
                          // it; the box holds the whole knob so it can be
                          // touched.
                          child: SizedBox(
                            height: _knob,
                            child: CustomPaint(
                              painter: _SliderPainter(
                                value: value,
                                focused: _focused,
                                stagePanelPalette: context.stagePanelPalette,
                                stagePalette: context.stagePalette,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StepIntent extends Intent {
  const new(this.sign);

  final int sign;
}

/// The track, its fill and the knob, as the boards draw them: the knob's
/// centre on the fill's end, its edges inside the track's ends.
class _SliderPainter extends CustomPainter {
  const new({
    required this.value,
    required this.focused,
    required this.stagePanelPalette,
    required this.stagePalette,
  });

  final StagePanelPalette stagePanelPalette;

  final StagePalette stagePalette;

  final double value;
  final bool focused;

  @override
  void paint(Canvas canvas, Size size) {
    const track = 12.0;
    const knob = _StagePanelSliderState._knob;
    final top = (size.height - track) / 2;
    final bar = RRect.fromLTRBR(
      0,
      top,
      size.width,
      top + track,
      const Radius.circular(track / 2),
    );
    canvas.drawRRect(bar, Paint()..color = stagePanelPalette.button);
    final centre = knob / 2 + value * (size.width - knob);
    canvas
      ..drawRRect(
        RRect.fromLTRBR(
          0,
          top,
          centre,
          top + track,
          const Radius.circular(track / 2),
        ),
        Paint()..color = stagePalette.ink,
      )
      ..drawCircle(
        Offset(centre, size.height / 2 + 2),
        knob / 2,
        Paint()
          ..color = stagePanelPalette.knobShadow
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      )
      ..drawCircle(
        Offset(centre, size.height / 2),
        knob / 2,
        Paint()..color = stagePalette.ink,
      );
    if (focused) {
      canvas.drawCircle(
        Offset(centre, size.height / 2),
        knob / 2 + 4,
        Paint()
          ..color = stagePalette.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(_SliderPainter old) =>
      old.value != value ||
      old.focused != focused ||
      old.stagePanelPalette != stagePanelPalette ||
      old.stagePalette != stagePalette;
}

/// One control whose contents change (`REC` to `SAVING`, a pill coming
/// and going): its width eases over 160 ms, anchored at [alignment], the
/// side it sits against, while the old contents fade out over the first
/// half and the new ones fade in over the second, never both at once. Key
/// each [child] by what it says. With reduced motion it only cross-fades,
/// in the same halves.
class StageMorph extends StatelessWidget {
  /// Creates a [StageMorph].
  const new({
    required this.child,
    this.alignment = Alignment.centerRight,
    this.gap = 0,
    super.key,
  });

  /// The contents now; [nothing] for none.
  final Widget child;

  /// Room kept between the contents and what they sit against (the
  /// [alignment] side), and none with [nothing], so an empty control takes
  /// no room at all.
  final double gap;

  /// No contents: the control takes no room, its [gap] included.
  static const Widget nothing = SizedBox.shrink(key: ValueKey('stage_none'));

  /// The side the control sits against: its left or its right.
  final Alignment alignment;

  /// The morph's length.
  static const Duration duration = Duration(milliseconds: 160);

  @override
  Widget build(BuildContext context) {
    final switcher = AnimatedSwitcher(
      duration: duration,
      switchInCurve: const Interval(0.5, 1, curve: Curves.easeOut),
      switchOutCurve: const Interval(0.5, 1, curve: Curves.easeOut),
      transitionBuilder: (child, animation) =>
          FadeTransition(opacity: animation, child: child),
      // Only the new contents size the control, so its width eases
      // straight to theirs; the old ones fade where they were, at their own
      // height (pinned to a control going to nothing, 0 high, they would
      // vanish at once).
      layoutBuilder: (current, previous) => Stack(
        alignment: alignment,
        clipBehavior: Clip.none,
        children: [
          for (final old in previous)
            Positioned(
              left: alignment.x < 0 ? 0 : null,
              right: alignment.x < 0 ? null : 0,
              child: old,
            ),
          ?current,
        ],
      ),
      child: gap == 0 || identical(child, nothing)
          ? child
          : Padding(
              key: child.key,
              padding: alignment.x < 0
                  ? EdgeInsets.only(left: gap)
                  : EdgeInsets.only(right: gap),
              child: child,
            ),
    );
    if (MediaQuery.disableAnimationsOf(context)) return switcher;
    return AnimatedSize(
      duration: duration,
      curve: Curves.easeOut,
      alignment: alignment,
      clipBehavior: Clip.none,
      child: switcher,
    );
  }
}
