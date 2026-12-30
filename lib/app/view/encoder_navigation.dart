import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/startup/startup_cover.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/common/sheet_scroll_fade.dart';
import 'package:segno/control/control.dart';
import 'package:segno/pedal/cubit/encoder_cubit.dart';

/// Routes the console encoder: the one owner of what a turn or a press means.
///
/// On the stage (no page or dialog above it) a turn is the performance
/// control: master volume, or the value being set in foot Mixer, Fade and the
/// Tuner (`ControlCubit.encoderTurned`). A press opens Settings, so every page
/// is reachable with the knob alone. A layer over the stage that holds focus
/// takes them first: the stage menu moves focus on a turn and closes on a
/// press, and the locked stage shows how to unlock on a press
/// (`StageEncoderTurnIntent`, `StageEncoderPressIntent`). The edit panel takes
/// them too, over the stage and in Sound.
///
/// With any other page, sheet or dialog open the encoder drives focus, the
/// accepted rule: a turn adjusts the focused control's open draft, or else
/// moves focus to the next or previous control; a press activates the focused
/// control, which is how a slider or stepper enters and commits its draft.
///
/// The mark on the focused control (`FocusRing`) shows from the first turn or
/// press until a finger touches the screen. With the mark hidden, that first
/// turn or press only shows it, so the knob never acts on a control the
/// player cannot see is chosen.
class EncoderNavigation extends StatefulWidget {
  /// Creates an [EncoderNavigation] around [child].
  const new({
    required this.child,
    this.onStagePress = openSegnoSettings,
    super.key,
  });

  /// The app below the navigator's builder.
  final Widget child;

  /// What a press does on the stage: opens Settings.
  final Future<void> Function() onStagePress;

  @override
  State<EncoderNavigation> createState() => _EncoderNavigationState();
}

class _EncoderNavigationState extends State<EncoderNavigation> {
  @override
  void initState() {
    super.initState();
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    super.dispose();
  }

  /// A touch takes the screen from the knob: Flutter's own rule hides the
  /// mark for a finger and keeps it for a keyboard.
  void _onPointer(PointerEvent event) {
    if (event is PointerDownEvent) {
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic;
    }
  }

  /// Shows the mark on the focused control.
  void _point() => FocusManager.instance.highlightStrategy =
      FocusHighlightStrategy.alwaysTraditional;

  /// Shows which control the knob is on; true when that was hidden and there
  /// is one to show.
  bool _showsMark() {
    final manager = FocusManager.instance;
    final hidden = manager.highlightMode == FocusHighlightMode.touch;
    _point();
    final focused = manager.primaryFocus;
    return hidden &&
        focused != null &&
        focused is! FocusScopeNode &&
        !focused.skipTraversal;
  }

  void _onGesture(EncoderGesture gesture) {
    // The startup screen hides the stage: a turn or a press there would
    // change what the player cannot see.
    if (!mounted || StartupCover.covers(context)) return;
    // So do the Saving and goodbye faces, and the session is written already:
    // a change now would be lost.
    switch (context.read<PowerCubit>().state.phase) {
      case PowerPhase.saving || PowerPhase.goodbye:
        return;
      case _:
    }
    switch (gesture.delta) {
      case final delta?:
        _turn(delta);
      case null:
        _press();
    }
  }

  /// Whether a page, sheet or dialog sits above the stage.
  bool get _overStage => segnoNavigatorKey.currentState?.canPop() ?? false;

  void _turn(int delta) {
    if (delta == 0) return;
    if (_layerTakes(StageEncoderTurnIntent(delta))) return;
    if (!_overStage) {
      context.read<ControlCubit>().encoderTurned(delta);
      return;
    }
    final focused = FocusManager.instance.primaryFocus;
    final target = focused?.context;
    final intent = EncoderTurnIntent(delta);
    if (target != null) {
      final action = Actions.maybeFind<EncoderTurnIntent>(
        target,
        intent: intent,
      );
      if (action != null && action.isEnabled(intent)) {
        _point();
        Actions.invoke(target, intent);
        return;
      }
    }
    final steps = _showsMark() ? delta.abs() - 1 : delta.abs();
    for (var step = 0; step < steps; step++) {
      final node = FocusManager.instance.primaryFocus;
      if (node == null) return;
      delta > 0 ? node.nextFocus() : node.previousFocus();
      // Moving focus scrolls only the way the turn goes, and only to the
      // control's own edge. This scrolls either way, and leaves room for the
      // ring clear of a list's faded edge.
      final next = node.nearestScope?.focusedChild?.context;
      if (next?.findRenderObject() case final RenderBox box when box.hasSize) {
        box.showOnScreen(
          rect: (Offset.zero & box.size).inflate(SheetScrollFade.height),
        );
      }
    }
  }

  /// Offers [intent] to a layer that holds focus (the stage menu, the locked
  /// stage, the edit panel); true when one took it.
  bool _layerTakes<T extends Intent>(T intent) {
    final target = FocusManager.instance.primaryFocus?.context;
    if (target == null) return false;
    final action = Actions.maybeFind<T>(target, intent: intent);
    if (action == null || !action.isEnabled(intent)) return false;
    _point();
    Actions.invoke<T>(target, intent);
    return true;
  }

  void _press() {
    if (_layerTakes(const StageEncoderPressIntent())) return;
    if (!_overStage) {
      unawaited(widget.onStagePress());
      return;
    }
    if (_showsMark()) return;
    final target = FocusManager.instance.primaryFocus?.context;
    if (target == null) return;
    Actions.maybeInvoke(target, const ActivateIntent());
  }

  @override
  Widget build(BuildContext context) =>
      BlocListener<EncoderCubit, EncoderGesture?>(
        listener: (context, gesture) {
          if (gesture != null) _onGesture(gesture);
        },
        child: widget.child,
      );
}
