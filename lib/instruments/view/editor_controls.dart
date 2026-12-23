import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/editor_sections.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// What the encoder turns: the control touched last (InstrMain's encoder
/// strip).
class EncoderTarget {
  /// Creates an [EncoderTarget].
  const new({
    required this.id,
    required this.label,
    required this.hint,
    required this.positionOf,
    required this.turn,
    required this.settle,
    this.reset,
    this.action,
  });

  /// The parameter it turns, or another name that is the target's own.
  final String id;

  /// Its name on the strip ("Filter · Resonance").
  final String label;

  /// What turning and pushing do.
  final String hint;

  /// Where the strip's ring stands, 0..1, for [DeviceEditorState].
  final double Function(DeviceEditorState state) positionOf;

  /// Turns it by signed detents: heard at once, not saved.
  final ValueChanged<int> turn;

  /// Saves what the turns did.
  final VoidCallback settle;

  /// Puts it back to the device's default (the encoder's push).
  final VoidCallback? reset;

  /// A button at the strip's end (Undo on the drawn wave).
  final Widget? action;
}

/// The page's encoder: the [EncoderTarget] it turns, its turns heard at once
/// and saved once they stop.
class EditorEncoder extends ValueNotifier<EncoderTarget?> {
  /// Creates an [EditorEncoder] with nothing to turn.
  new() : super(null);

  Timer? _settle;
  bool _disposed = false;
  final _holders = <String, int>{};

  /// The page's focus for a control with no focus of its own (the picture,
  /// the harmonic bars): it takes focus when that control takes the
  /// encoder, so a push reaches [push].
  final focus = FocusNode(debugLabel: 'editor_encoder', skipTraversal: true);

  /// How long after the last detent the turns are saved.
  static const settleAfter = Duration(milliseconds: 400);

  /// Turns the target by [delta] detents.
  void turn(int delta) {
    final target = value;
    if (target == null || delta == 0) return;
    target.turn(delta);
    _settle?.cancel();
    _settle = Timer(settleAfter, target.settle);
  }

  /// Saves turns not saved yet.
  void flush() {
    if (_settle?.isActive ?? false) {
      _settle!.cancel();
      value?.settle();
    }
  }

  /// Points the encoder at [target], saving the last target's turns first.
  void point(EncoderTarget target) {
    if (value?.id != target.id) flush();
    value = target;
  }

  /// The encoder's push: puts the target the strip shows back.
  void push() => value?.reset?.call();

  /// Marks a control on the page that can hold target [id]; [unhold] when
  /// it goes. A control rebuilt in place (a reflow, More settings, a tab
  /// shown again) holds [id] before the one it replaces lets go, so the
  /// target stays.
  void hold(String id) => _holders[id] = (_holders[id] ?? 0) + 1;

  /// Lets go of [hold]: the target [id] goes once no control holds it.
  /// A focused control replaced in place takes its focus with it; the page
  /// takes focus then, where the turn and the push still reach [id].
  void unhold(String id) {
    final left = (_holders[id] ?? 1) - 1;
    if (left > 0) {
      _holders[id] = left;
      if (!_disposed && value?.id == id && !focus.hasFocus) {
        focus.requestFocus();
      }
      return;
    }
    _holders.remove(id);
    release(id);
  }

  /// Lets go of target [id] now (another oscillator, a removed row).
  void release(String id) {
    if (_disposed || value?.id != id) return;
    flush();
    value = null;
  }

  @override
  void dispose() {
    _disposed = true;
    flush();
    _settle?.cancel();
    focus.dispose();
    super.dispose();
  }
}

/// Gives the page's [EditorEncoder] to its controls.
class EditorEncoderScope extends InheritedNotifier<EditorEncoder> {
  /// Creates an [EditorEncoderScope].
  const new({required EditorEncoder encoder, required super.child, super.key})
    : super(notifier: encoder);

  /// The encoder, rebuilding [context] when its target changes.
  static EditorEncoder of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<EditorEncoderScope>()!
      .notifier!;

  /// The encoder, without a dependency.
  static EditorEncoder read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<EditorEncoderScope>()!.notifier!;
}

/// Where [control] stands for [value], 0..1: what its bar fills.
double editorControlPosition(
  EditorControl control,
  AbletonParameter parameter,
  double value,
  int options,
) => switch (control.kind) {
  EditorControlKind.slider => editorPosition(
    control,
    value,
    min: parameter.min,
    max: parameter.max,
  ),
  EditorControlKind.stepper =>
    parameter.max > parameter.min
        ? ((value - parameter.min) / (parameter.max - parameter.min)).clamp(
            0.0,
            1.0,
          )
        : 0.0,
  EditorControlKind.picker || EditorControlKind.selector =>
    options > 1 ? (value.round() / (options - 1)).clamp(0.0, 1.0) : 0.0,
  EditorControlKind.check => value >= 0.5 ? 1.0 : 0.0,
};

/// [control]'s value [delta] detents on from [value].
double editorTurned(
  EditorControl control,
  AbletonParameter parameter,
  double value,
  int delta,
  int options,
) => switch (control.kind) {
  EditorControlKind.slider => editorValueAt(
    control,
    editorPosition(control, value, min: parameter.min, max: parameter.max) +
        delta * (control.fromMiddle ? 0.005 : 0.01),
    min: parameter.min,
    max: parameter.max,
  ),
  EditorControlKind.stepper => (value.roundToDouble() + delta).clamp(
    parameter.min,
    parameter.max,
  ),
  EditorControlKind.picker || EditorControlKind.selector =>
    (value.round() + delta).clamp(0, options - 1).toDouble(),
  EditorControlKind.check => delta > 0 ? 1.0 : 0.0,
};

/// The encoder's target for [control] in [section]: turns move it, the
/// push puts its default back (or does [reset]); [hint] says how else it
/// moves, [label] names it otherwise, [action] ends the strip.
EncoderTarget editorTargetOf(
  BuildContext context, {
  required EditorControl control,
  required AbletonParameter parameter,
  required String section,
  String? hint,
  String? label,
  VoidCallback? reset,
  Widget? action,
}) {
  final l10n = context.l10n;
  final cubit = context.read<DeviceEditorCubit>();
  final options = control.options(l10n).length;
  final name = l10n.deviceEditorControl(control.label);
  return EncoderTarget(
    id: control.parameter,
    label:
        label ??
        (section.isEmpty
            ? name
            : l10n.deviceEditorSectionControl(
                l10n.deviceEditorRow(section),
                name,
              )),
    hint: hint ?? l10n.deviceEditorTurnHint,
    positionOf: (state) => editorControlPosition(
      control,
      parameter,
      state.valueOf(parameter),
      options,
    ),
    turn: (delta) => cubit.move(
      control.parameter,
      editorTurned(
        control,
        parameter,
        cubit.state.valueOf(parameter),
        delta,
        options,
      ),
    ),
    settle: () => unawaited(
      cubit.commit(control.parameter, cubit.state.valueOf(parameter)),
    ),
    reset:
        reset ??
        () =>
            unawaited(cubit.commit(control.parameter, parameter.defaultValue)),
    action: action,
  );
}

/// Sets [mode] to option [value]. A mode hides the other modes' controls: one
/// of them being dragged would never be let go. The encoder's unsaved turns
/// are saved first, so dropping the drag does not drop them.
void editorSetMode(
  BuildContext context,
  DeviceEditorLayout layout,
  EditorControl mode,
  int value,
) {
  EditorEncoderScope.read(context).flush();
  final cubit = context.read<DeviceEditorCubit>();
  if (cubit.state.moving case final moving?
      when layout.hides(mode, value, moving)) {
    cubit.dropMove();
  }
  unawaited(cubit.commit(mode.parameter, value * 1));
}

/// How an [EditorTile] is drawn.
enum EditorTileLook {
  /// The boards' tile (InstrMain): its name, its value large, its bar.
  tile,

  /// An oscillator card's 76 px row (InstrOsc): its name 150 wide, its
  /// value, then its bar across the rest; sky-filled while the encoder
  /// turns it.
  row,
}

/// One control as the boards' tile (InstrMain): its name, its value large
/// and its bar. Touch it and the encoder turns it; drag across it to move
/// it; a double tap or the encoder's push puts back the default. A choice
/// opens its list, a switch flips.
class EditorTile extends StatefulWidget {
  /// Creates an [EditorTile].
  const new({
    required this.layout,
    required this.control,
    required this.parameter,
    required this.value,
    this.section = '',
    this.named = false,
    this.look = EditorTileLook.tile,
    super.key,
  });

  /// The device's layout.
  final DeviceEditorLayout layout;

  /// How it is drawn: a tile, or an oscillator card's row.
  final EditorTileLook look;

  /// The control.
  final EditorControl control;

  /// The parameter it edits.
  final AbletonParameter parameter;

  /// What the parameter plays.
  final double value;

  /// The row label key of its section, or empty.
  final String section;

  /// Whether the tile's name carries its section (the Main tab).
  final bool named;

  @override
  State<EditorTile> createState() => _EditorTileState();
}

class _EditorTileState extends State<EditorTile> {
  final _focus = FocusNode(debugLabel: 'editor_tile');
  late EditorEncoder _encoder;
  double _dragStart = 0;
  double _dragAt = 0;

  EditorControl get _control => widget.control;
  AbletonParameter get _parameter => widget.parameter;

  @override
  void initState() {
    super.initState();
    _encoder = EditorEncoderScope.read(context)..hold(_control.parameter);
  }

  @override
  void didUpdateWidget(EditorTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.control.parameter == _control.parameter) return;
    _encoder
      ..hold(_control.parameter)
      ..unhold(oldWidget.control.parameter);
  }

  @override
  void dispose() {
    final id = _control.parameter;
    final encoder = _encoder;
    // Not while the tree is being torn down: the strip listens.
    WidgetsBinding.instance.addPostFrameCallback((_) => encoder.unhold(id));
    _focus.dispose();
    super.dispose();
  }

  int _options(AppLocalizations l10n) => _control.options(l10n).length;

  String _name(AppLocalizations l10n) {
    final control = l10n.deviceEditorControl(_control.label);
    return widget.named && widget.section.isNotEmpty
        ? l10n.deviceEditorSectionControl(
            l10n.deviceEditorRow(widget.section),
            control,
          )
        : control;
  }

  String _readout(AppLocalizations l10n, double value) =>
      switch (_control.kind) {
        EditorControlKind.picker || EditorControlKind.selector =>
          _control.options(l10n)[value.round().clamp(0, _options(l10n) - 1)],
        EditorControlKind.check =>
          value >= 0.5 ? l10n.toggleOn : l10n.toggleOff,
        _ => _control.readout(value),
      };

  void _point() => _encoder.point(
    editorTargetOf(
      context,
      control: _control,
      parameter: _parameter,
      section: widget.section,
    ),
  );

  Future<void> _choose() async {
    final l10n = context.l10n;
    final label = l10n.deviceEditorControl(_control.label);
    final names = _control.options(l10n);
    final chosen = await showPedalChoicePicker<int>(
      context,
      title: label,
      current: widget.value.round(),
      groups: [
        PedalChoiceGroup(
          label: label,
          id: _control.parameter,
          choices: [
            for (var i = 0; i < names.length; i++)
              PedalChoice(value: i, label: names[i], id: '$i'),
          ],
        ),
      ],
    );
    if (chosen != null && mounted) {
      editorSetMode(context, widget.layout, _control, chosen.value);
    }
  }

  /// A touch makes the tile the encoder's at once, before it is known to
  /// be a tap, a double tap or a drag.
  void _touched(PointerDownEvent event) {
    _focus.requestFocus();
    _point();
  }

  void _tap() {
    switch (_control.kind) {
      case EditorControlKind.picker:
        unawaited(_choose());
      case EditorControlKind.check:
        editorSetMode(
          context,
          widget.layout,
          _control,
          widget.value >= 0.5 ? 0 : 1,
        );
      case EditorControlKind.slider ||
          EditorControlKind.stepper ||
          EditorControlKind.selector:
        break;
    }
  }

  void _reset() {
    _point();
    unawaited(
      context.read<DeviceEditorCubit>().commit(
        _control.parameter,
        _parameter.defaultValue,
      ),
    );
  }

  bool get _drags =>
      _control.kind == EditorControlKind.slider ||
      _control.kind == EditorControlKind.stepper;

  double _valueAt(double position) => switch (_control.kind) {
    EditorControlKind.stepper =>
      (_parameter.min + (_parameter.max - _parameter.min) * position)
          .roundToDouble(),
    _ => editorValueAt(
      _control,
      position,
      min: _parameter.min,
      max: _parameter.max,
    ),
  };

  void _dragStarted(DragStartDetails details) {
    _focus.requestFocus();
    _point();
    _dragStart = editorControlPosition(
      _control,
      _parameter,
      widget.value,
      _options(context.l10n),
    );
    _dragAt = _dragStart;
  }

  void _dragged(DragUpdateDetails details) {
    final width = context.size?.width ?? 1;
    _dragAt = (_dragAt + details.delta.dx / width).clamp(0.0, 1.0);
    context.read<DeviceEditorCubit>().move(
      _control.parameter,
      _valueAt(_dragAt),
    );
  }

  void _dragEnded(DragEndDetails details) => unawaited(
    context.read<DeviceEditorCubit>().commit(
      _control.parameter,
      _valueAt(_dragAt),
    ),
  );

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final delta = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowUp => 1,
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowDown => -1,
      _ => 0,
    };
    if (delta != 0) {
      _point();
      _encoder.turn(delta);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.space) {
      _tap();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final encoder = EditorEncoderScope.of(context);
    final focused = encoder.value?.id == _control.parameter;
    final options = _options(l10n);
    final position = editorControlPosition(
      _control,
      _parameter,
      widget.value,
      options,
    );
    final off = _control.kind == EditorControlKind.check && widget.value < 0.5;
    final readout = _readout(l10n, widget.value);
    final name = _name(l10n);
    final fromMiddle =
        _control.kind == EditorControlKind.slider && _control.fromMiddle;
    final row = widget.look == EditorTileLook.row;
    final modulation = widget.layout.modulation[_control.parameter];
    final sweep = modulation == null
        ? null
        : context.select<DeviceEditorCubit, (double, double)?>(
            (cubit) => editorModulationSweep(cubit.state, modulation),
          );
    return Actions(
      actions: {
        // The encoder's push puts back what the strip shows: this tile,
        // pointed when it took focus.
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _encoder.push();
            return null;
          },
        ),
      },
      child: Focus(
        focusNode: _focus,
        onKeyEvent: _key,
        onFocusChange: (has) {
          if (has) _point();
        },
        child: Semantics(
          button: !_drags,
          slider: _drags,
          label: name,
          value: readout,
          increasedValue: _drags
              ? _readout(
                  l10n,
                  editorTurned(_control, _parameter, widget.value, 1, options),
                )
              : null,
          decreasedValue: _drags
              ? _readout(
                  l10n,
                  editorTurned(_control, _parameter, widget.value, -1, options),
                )
              : null,
          onIncrease: _drags
              ? () {
                  // Saved at once: one step, from the value shown.
                  _point();
                  unawaited(
                    context.read<DeviceEditorCubit>().commit(
                      _control.parameter,
                      editorTurned(
                        _control,
                        _parameter,
                        widget.value,
                        1,
                        options,
                      ),
                    ),
                  );
                }
              : null,
          onDecrease: _drags
              ? () {
                  // Saved at once: one step, from the value shown.
                  _point();
                  unawaited(
                    context.read<DeviceEditorCubit>().commit(
                      _control.parameter,
                      editorTurned(
                        _control,
                        _parameter,
                        widget.value,
                        -1,
                        options,
                      ),
                    ),
                  );
                }
              : null,
          excludeSemantics: true,
          child: Listener(
            onPointerDown: _touched,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _tap,
              onDoubleTap: _control.kind == EditorControlKind.slider
                  ? _reset
                  : null,
              onHorizontalDragStart: _drags ? _dragStarted : null,
              onHorizontalDragUpdate: _drags ? _dragged : null,
              onHorizontalDragEnd: _drags ? _dragEnded : null,
              onHorizontalDragCancel: _drags
                  ? context.read<DeviceEditorCubit>().cancel
                  : null,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                padding: row
                    ? const EdgeInsets.symmetric(horizontal: 18)
                    : const EdgeInsets.fromLTRB(18, 12, 18, 12),
                decoration: BoxDecoration(
                  color: row && focused
                      ? context.stagePalette.focusFill
                      : context.stagePalette.sheet,
                  borderRadius: BorderRadius.circular(row ? 12 : 14),
                  border: Border.all(
                    color: focused
                        ? context.stagePalette.accent
                        : context.stagePalette.toggleOff,
                    width: 2,
                  ),
                  boxShadow: focused && !row
                      ? [
                          BoxShadow(
                            color: context.stagePalette.focusGlow,
                            spreadRadius: 3,
                          ),
                        ]
                      : null,
                ),
                child: row
                    ? Row(
                        spacing: 16,
                        children: [
                          // The name column is 150 wide. A longer name
                          // (Octavas abajo) takes up to 200 from the bar, and
                          // past that (Reset oscillator phase) wraps to a
                          // second line at the same size rather than being
                          // cut.
                          ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 150,
                              maxWidth: 200,
                            ),
                            child: BoardText(
                              name,
                              size: 22,
                              weight: FontWeight.w600,
                              height: 1.1,
                              maxLines: 2,
                              color: context.stagePalette.muted,
                            ),
                          ),
                          // An option list's value is a name, often longer
                          // than a number: it takes the bar's room, on up to
                          // two lines, at the same size.
                          if (options > 0)
                            Expanded(
                              child: BoardText(
                                readout,
                                size: 30,
                                weight: FontWeight.w800,
                                height: 1,
                                maxLines: 2,
                                color: off
                                    ? context.stagePalette.barIdle
                                    : context.stagePalette.ink,
                              ),
                            )
                          else
                            BoardText(
                              readout,
                              size: 30,
                              weight: FontWeight.w800,
                              tabular: true,
                              color: off
                                  ? context.stagePalette.barIdle
                                  : context.stagePalette.ink,
                            ),
                          if (options == 0)
                            Expanded(
                              child: EditorBar(
                                position: position,
                                fromMiddle: fromMiddle,
                                focused: focused,
                                sweep: sweep == null
                                    ? null
                                    : (
                                        position + sweep.$1,
                                        position + sweep.$2,
                                      ),
                              ),
                            ),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            spacing: 8,
                            children: [
                              Expanded(
                                child: BoardText(
                                  name,
                                  size: 22,
                                  weight: FontWeight.w600,
                                  color: context.stagePalette.muted,
                                ),
                              ),
                              if (sweep != null)
                                BoardText(
                                  l10n.deviceEditorModTag,
                                  key: Key('editor_mod_${_control.parameter}'),
                                  size: 17,
                                  weight: FontWeight.w800,
                                  spacing: 1.2,
                                  color: context.stagePalette.accent,
                                ),
                            ],
                          ),
                          BoardText(
                            readout,
                            size: 36,
                            weight: FontWeight.w800,
                            height: 1,
                            tabular: true,
                            color: off
                                ? context.stagePalette.barIdle
                                : context.stagePalette.ink,
                          ),
                          EditorBar(
                            position: position,
                            fromMiddle: fromMiddle,
                            focused: focused,
                            sweep: sweep == null
                                ? null
                                : (position + sweep.$1, position + sweep.$2),
                          ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How far [modulation]'s amounts move their control from where it stands,
/// as fractions of its bar (down, up): each amount's share of its range,
/// the falls summed apart from the rises. Null when every amount is zero.
(double, double)? editorModulationSweep(
  DeviceEditorState state,
  List<EditorModulation> modulation,
) {
  var down = 0.0;
  var up = 0.0;
  for (final (:amount, source: _, offered: _) in modulation) {
    final parameter = state.parameter(amount.parameter);
    if (parameter == null) continue;
    final reach = math.max(parameter.max.abs(), parameter.min.abs());
    if (reach == 0) continue;
    final share = state.valueOf(parameter) / reach;
    if (share > 0) up += share;
    if (share < 0) down += share;
  }
  return down == 0 && up == 0 ? null : (down, up);
}

/// A control's 8 px bar: filled to [position], from the middle when
/// [fromMiddle]; sky while the encoder turns it.
class EditorBar extends StatelessWidget {
  /// Creates an [EditorBar].
  const new({
    required this.position,
    required this.focused,
    this.fromMiddle = false,
    this.height = 8,
    this.sweep,
    super.key,
  });

  /// Where it stands, 0..1.
  final double position;

  /// How far modulation moves it, 0..1 from low to high: a sky band under
  /// the fill (InstrMain's MOD band), or null.
  final (double, double)? sweep;

  /// Whether the encoder turns it.
  final bool focused;

  /// Whether it fills from its middle.
  final bool fromMiddle;

  /// Its height.
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: CustomPaint(
        painter: _BarPainter(
          position: position,
          fromMiddle: fromMiddle,
          fill: focused
              ? context.stagePalette.accent
              : context.stagePalette.barIdle,
          sweep: sweep,
          stagePalette: context.stagePalette,
        ),
      ),
    ),
  );
}

class _BarPainter extends CustomPainter {
  const new({
    required this.position,
    required this.fromMiddle,
    required this.fill,
    required this.stagePalette,
    this.sweep,
  });

  final StagePalette stagePalette;

  final double position;
  final bool fromMiddle;
  final Color fill;
  final (double, double)? sweep;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = stagePalette.tag);
    if (sweep case (final low, final high)) {
      canvas.drawRect(
        Rect.fromLTRB(
          low.clamp(0.0, 1.0) * size.width,
          0,
          high.clamp(0.0, 1.0) * size.width,
          size.height,
        ),
        Paint()..color = stagePalette.modBand,
      );
    }
    final at = position.clamp(0.0, 1.0) * size.width;
    final from = fromMiddle ? size.width / 2 : 0.0;
    canvas.drawRect(
      Rect.fromLTRB(
        at < from ? at : from,
        0,
        at < from ? from : at,
        size.height,
      ),
      Paint()..color = fill,
    );
    if (fromMiddle) {
      canvas.drawRect(
        Rect.fromCenter(
          center: Offset(size.width / 2, size.height / 2),
          width: 2,
          height: size.height,
        ),
        Paint()..color = stagePalette.edgePressed,
      );
    }
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.position != position ||
      old.fromMiddle != fromMiddle ||
      old.fill != fill ||
      old.sweep != sweep ||
      old.stagePalette != stagePalette;
}

/// A choice of four or fewer as the boards' segmented switch (InstrFilter's
/// type and slope), its name before it.
class EditorSegment extends StatelessWidget {
  /// Creates an [EditorSegment].
  const new({
    required this.layout,
    required this.control,
    required this.value,
    super.key,
  });

  /// The device's layout.
  final DeviceEditorLayout layout;

  /// The control.
  final EditorControl control;

  /// What it plays.
  final double value;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final names = control.options(l10n);
    final selected = value.round();
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        BoardText(
          l10n.deviceEditorControl(control.label),
          size: 20,
          color: context.stagePalette.muted,
        ),
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: context.stagePalette.block,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              for (final (i, name) in names.indexed)
                BoardTappable(
                  key: Key('editor_option_${control.parameter}_$i'),
                  semanticLabel: name,
                  selected: i == selected,
                  radius: 9,
                  onTap: () => editorSetMode(context, layout, control, i),
                  builder: (context, pressed) => AnimatedContainer(
                    duration: pressed
                        ? Duration.zero
                        : const Duration(milliseconds: 160),
                    curve: Curves.easeOut,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: i == selected
                          ? context.stagePalette.ink
                          : pressed
                          ? context.stagePalette.buttonPressed
                          : null,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: BoardText(
                      name,
                      size: 22,
                      weight: FontWeight.w800,
                      color: i == selected
                          ? context.stagePalette.band
                          : context.stagePalette.muted,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A caption over a drawing or a section (InstrMain's "FILTER").
class EditorCaption extends StatelessWidget {
  /// Creates an [EditorCaption].
  const new(this.text, {this.color, super.key});

  /// The words, shown in capitals.
  final String text;

  /// Its colour, or null for the usual one.
  final Color? color;

  @override
  Widget build(BuildContext context) => BoardText(
    text.toUpperCase(),
    size: 18,
    weight: FontWeight.w800,
    spacing: 1.6,
    color: color ?? context.stagePalette.faintText,
  );
}

/// A tab's sections: each under its caption (when there are several), its
/// choices of four or fewer as switches, the rest as tiles in [columns]
/// columns. With [fill] the tiles share the height in two rows (InstrMain);
/// otherwise each row is [EditorSections.tileHeight] high and the sections
/// scroll.
class EditorSections extends StatelessWidget {
  /// Creates an [EditorSections].
  const new({
    required this.layout,
    required this.sections,
    required this.state,
    required this.columns,
    this.fill = false,
    this.named = false,
    this.sectionOf = const {},
    super.key,
  });

  /// The device's layout.
  final DeviceEditorLayout layout;

  /// Each control's own section where it is not the one it is listed in
  /// (Main gathers controls from many), by parameter.
  final Map<String, String> sectionOf;

  /// The sections, top to bottom.
  final List<EditorSection> sections;

  /// What the controls show.
  final DeviceEditorState state;

  /// Tiles in a row.
  final int columns;

  /// Whether the tiles fill the height.
  final bool fill;

  /// Whether tiles carry their section in their name (Main).
  final bool named;

  /// A tile row's height when the sections scroll.
  static const double tileHeight = 140;

  /// Whether [sections] fit in two rows of [columns] tiles with no
  /// captions or switches: they then fill the height.
  static bool fits(List<EditorSection> sections, int columns) =>
      sections.length == 1 &&
      sections.single.controls.every(
        (c) => c.kind != EditorControlKind.selector,
      ) &&
      sections.single.controls.length <= columns * 2;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final blocks = [
      for (final section in sections)
        (
          section: section,
          switches: [
            for (final control in section.controls)
              if (control.kind == EditorControlKind.selector)
                if (state.parameter(control.parameter) case final p?)
                  (control: control, parameter: p),
          ],
          tiles: [
            for (final control in section.controls)
              if (control.kind != EditorControlKind.selector)
                if (state.parameter(control.parameter) case final p?)
                  (control: control, parameter: p),
          ],
        ),
    ];
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        for (final (b, block) in blocks.indexed) ...[
          if (sections.length > 1 && block.section.label.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: b == 0 ? 0 : 10),
              child: EditorCaption(l10n.deviceEditorRow(block.section.label)),
            ),
          if (block.switches.isNotEmpty)
            Wrap(
              spacing: 14,
              runSpacing: 12,
              children: [
                for (final s in block.switches)
                  EditorSegment(
                    key: Key('editor_control_${s.control.parameter}'),
                    layout: layout,
                    control: s.control,
                    value: state.valueOf(s.parameter),
                  ),
              ],
            ),
          for (var from = 0; from < block.tiles.length; from += columns)
            if (fill)
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    for (var i = from; i < from + columns; i++)
                      Expanded(
                        child: i < block.tiles.length
                            ? EditorTile(
                                key: Key(
                                  'editor_control_'
                                  '${block.tiles[i].control.parameter}',
                                ),
                                layout: layout,
                                control: block.tiles[i].control,
                                parameter: block.tiles[i].parameter,
                                value: state.valueOf(block.tiles[i].parameter),
                                section:
                                    sectionOf[block
                                        .tiles[i]
                                        .control
                                        .parameter] ??
                                    block.section.label,
                                named: named,
                              )
                            : const SizedBox.shrink(),
                      ),
                  ],
                ),
              )
            else
              SizedBox(
                height: tileHeight,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    for (var i = from; i < from + columns; i++)
                      Expanded(
                        child: i < block.tiles.length
                            ? EditorTile(
                                key: Key(
                                  'editor_control_'
                                  '${block.tiles[i].control.parameter}',
                                ),
                                layout: layout,
                                control: block.tiles[i].control,
                                parameter: block.tiles[i].parameter,
                                value: state.valueOf(block.tiles[i].parameter),
                                section:
                                    sectionOf[block
                                        .tiles[i]
                                        .control
                                        .parameter] ??
                                    block.section.label,
                                named: named,
                              )
                            : const SizedBox.shrink(),
                      ),
                  ],
                ),
              ),
        ],
      ],
    );
    return fill ? column : EditorScroll(child: column);
  }
}

/// A scrolling column with its own controller, so a scrollbar can follow.
class EditorScroll extends StatefulWidget {
  /// Creates an [EditorScroll].
  const new({required this.child, super.key});

  /// What scrolls.
  final Widget child;

  @override
  State<EditorScroll> createState() => _EditorScrollState();
}

class _EditorScrollState extends State<EditorScroll> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: _scroll,
    // Room for a focused tile's glow at the edges.
    padding: const EdgeInsets.all(4),
    child: widget.child,
  );
}
