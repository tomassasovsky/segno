import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_panel.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/instruments/view/operator_editor_layout.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

const _names = ['A', 'B', 'C', 'D'];

/// Operator's drawn wave (pen 54 `Operator editor · Drawn wave`): the
/// harmonics of one oscillator's wave as bars a finger draws across, the
/// level of the one touched last under them, and Undo.
class OperatorWavePanel extends StatefulWidget {
  /// Creates an [OperatorWavePanel].
  const new({
    required this.layout,
    required this.state,
    required this.rows,
    super.key,
  });

  /// Operator's layout.
  final DeviceEditorLayout layout;

  /// What the sound plays.
  final DeviceEditorState state;

  /// How many rows the panel has room for, the bars and the row under them.
  final int rows;

  @override
  State<OperatorWavePanel> createState() => _OperatorWavePanelState();
}

class _OperatorWavePanelState extends State<OperatorWavePanel> {
  /// The oscillator shown, 0..3.
  int _oscillator = 0;

  /// The harmonic Level sets.
  int _harmonic = 0;

  /// What each saved change of an oscillator's harmonics replaced, the last
  /// one last.
  final List<List<Map<String, double>>> _history = [
    for (final _ in _names) <Map<String, double>>[],
  ];

  /// What Undo has just put back: its own save is not a change to undo.
  Map<String, double>? _undone;

  /// The most changes Undo goes back through.
  static const _undos = 50;

  @override
  void didUpdateWidget(OperatorWavePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.state.sound?.values;
    final after = widget.state.sound?.values;
    if (before == null || after == null || identical(before, after)) return;
    for (final (i, history) in _history.indexed) {
      final replaced = <String, double>{};
      var undone = _undone != null;
      for (var k = 0; k < 64; k++) {
        final name = operatorHarmonic(i, k);
        final value = after[name] ?? 0;
        if ((before[name] ?? 0) == value) continue;
        replaced[name] = before[name] ?? 0;
        undone &= _undone?[name] == value;
      }
      if (replaced.isEmpty) continue;
      if (undone) continue;
      history.add(replaced);
      if (history.length > _undos) history.removeAt(0);
    }
  }

  Future<void> _undo() async {
    final cubit = context.read<DeviceEditorCubit>()..dropMove();
    final undone = _history[_oscillator].removeLast();
    setState(() => _undone = undone);
    await cubit.commitAll(
      undone,
      moving: operatorHarmonic(_oscillator, _harmonic),
    );
    // Its save shows by the end of the frame.
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) setState(() => _undone = null);
  }

  Map<String, double> _named(Map<int, double> levels) => {
    for (final MapEntry(:key, :value) in levels.entries)
      operatorHarmonic(_oscillator, key): value,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<DeviceEditorCubit>();
    final values = widget.state.values;
    final count =
        16 << (values[operatorHarmonicCount(_oscillator)] ?? 0).round();
    final harmonic = math.min(_harmonic, count - 1);
    final level =
        widget.layout.controls[operatorHarmonic(_oscillator, harmonic)]!;
    final waveForm = widget.layout.controls[operatorWaveForm(_oscillator)]!;
    final wave = (values[waveForm.parameter] ?? 0).round();
    final plays = wave == operatorDrawnWave;
    final row = widget.layout.tabs
        .firstWhere((tab) => tab.panel == EditorTabPanel.drawnWave)
        .rows[_oscillator];
    final barsHeight = (widget.rows - 1) * EditorRows.rowPitch - 56;
    return Stack(
      children: [
        Positioned(
          right: 0,
          top: 0,
          child: Row(
            spacing: 12,
            children: [
              PanelButton(
                key: const Key('editor_wave_undo'),
                padding: 24,
                tone: PanelButtonTone.quiet,
                label: l10n.deviceEditorUndo,
                onTap: _history[_oscillator].isEmpty || _undone != null
                    ? null
                    : () => unawaited(_undo()),
              ),
              for (final (i, name) in _names.indexed)
                PanelButton(
                  key: Key('editor_wave_$name'),
                  width: 72,
                  selected: i == _oscillator,
                  semanticLabel: l10n.deviceEditorRow('osc$name'),
                  tone: i == _oscillator
                      ? PanelButtonTone.selected
                      : PanelButtonTone.plain,
                  label: name,
                  onTap: () {
                    // A wave being drawn would never be let go.
                    cubit.dropMove();
                    setState(() => _oscillator = i);
                  },
                ),
            ],
          ),
        ),
        Positioned(
          left: 0,
          top: EditorRows.panelTop,
          child: PanelBox(
            width: EditorRows.width,
            height: EditorRows.heightOf(widget.rows),
            child: Stack(
              children: [
                Positioned(
                  left: 32,
                  right: 32,
                  top: 24,
                  height: barsHeight,
                  child: _HarmonicBars(
                    key: ValueKey(('editor_wave_bars', _oscillator)),
                    levels: [
                      for (var k = 0; k < count; k++)
                        values[operatorHarmonic(_oscillator, k)] ?? 0,
                    ],
                    selected: harmonic,
                    enabled: plays,
                    label: l10n.deviceEditorTab('drawnWave'),
                    valueOf: (k, level) =>
                        '${l10n.deviceEditorHarmonic(k + 1)}, '
                        '${editorReadout(EditorUnit.percent, level)}',
                    onStep: (delta) => setState(
                      () => _harmonic = (math.min(_harmonic, count - 1) + delta)
                          .clamp(0, count - 1),
                    ),
                    onDraw: (levels, at) {
                      setState(() => _harmonic = at);
                      cubit.moveAll(
                        _named(levels),
                        moving: operatorHarmonic(_oscillator, at),
                      );
                    },
                    onDrawEnd: (level, at) => unawaited(
                      cubit.commit(operatorHarmonic(_oscillator, at), level),
                    ),
                    onDrawCancel: cubit.cancel,
                  ),
                ),
                if (!plays)
                  Positioned(
                    left: 32,
                    right: 32,
                    top: 24,
                    height: barsHeight,
                    child: Center(
                      child: _NotPlayed(
                        message: l10n.deviceEditorWaveNotPlayed(
                          _names[_oscillator],
                          waveForm.options(l10n)[wave],
                        ),
                        onUse: () => unawaited(
                          cubit.commit(
                            waveForm.parameter,
                            operatorDrawnWave * 1,
                          ),
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  left: 32,
                  top: 72 + (widget.rows - 1) * EditorRows.rowPitch,
                  height: LoopSlider.height,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: PanelText(
                      l10n.deviceEditorHarmonic(harmonic + 1),
                      key: const Key('editor_wave_harmonic'),
                      size: 24,
                      color: context.surface.panelQuiet,
                    ),
                  ),
                ),
                for (final control in [level, ...row.controls])
                  if (widget.state.parameter(control.parameter)
                      case final parameter?)
                    Positioned(
                      left: EditorRows.leftOf(control.column),
                      top: 37 + (widget.rows - 1) * EditorRows.rowPitch,
                      child: EditorControlView(
                        key: Key('editor_control_${control.parameter}'),
                        layout: widget.layout,
                        control: control,
                        parameter: parameter,
                        value: widget.state.valueOf(parameter),
                      ),
                    ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Over the bars of a wave its oscillator does not play.
class _NotPlayed extends StatelessWidget {
  const new({required this.message, required this.onUse});

  final String message;
  final VoidCallback onUse;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: surface.frameControlFill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: surface.panelSelectedLine),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 28,
        children: [
          Flexible(
            child: PanelText(
              message,
              key: const Key('editor_wave_unheard'),
              size: 22,
            ),
          ),
          PanelButton(
            key: const Key('editor_wave_use'),
            padding: 24,
            tone: PanelButtonTone.selected,
            label: context.l10n.deviceEditorUseDrawnWave,
            onTap: onUse,
          ),
        ],
      ),
    );
  }
}

/// The bars. A finger sets the level of every bar it crosses; with the
/// encoder, a press lets a turn choose the bar, and another press ends it.
class _HarmonicBars extends StatefulWidget {
  const new({
    required this.levels,
    required this.selected,
    required this.enabled,
    required this.label,
    required this.valueOf,
    required this.onStep,
    required this.onDraw,
    required this.onDrawEnd,
    required this.onDrawCancel,
    super.key,
  });

  /// Each bar's level, 0..1.
  final List<double> levels;

  /// The chosen bar.
  final int selected;

  /// Whether it can be drawn on.
  final bool enabled;

  final String label;

  /// How bar `k` at a level reads.
  final String Function(int k, double level) valueOf;

  /// Chooses the bar this many to the right, its level unchanged.
  final ValueChanged<int> onStep;

  /// The finger crossed these bars, and is on the last argument's.
  final void Function(Map<int, double> levels, int at) onDraw;

  /// The finger let go of a bar at a level.
  final void Function(double level, int at) onDrawEnd;
  final VoidCallback onDrawCancel;

  @override
  State<_HarmonicBars> createState() => _HarmonicBarsState();
}

class _HarmonicBarsState extends State<_HarmonicBars> {
  /// The finger drawing; others are ignored.
  int? _pointer;

  /// Where it was last: the bar and its level.
  (int, double)? _last;

  /// Whether an encoder turn chooses a bar.
  bool _choosing = false;

  /// The space around the bars, so a finger reaches 0 and 100%.
  static const double inset = 4;

  // Any of these can come after the bars are gone: the finger is still down.
  void _down(PointerDownEvent event) {
    if (_pointer != null) return;
    _pointer = event.pointer;
    _draw(event.localPosition);
  }

  void _move(PointerMoveEvent event) {
    if (mounted && event.pointer == _pointer) _draw(event.localPosition);
  }

  void _up(PointerUpEvent event) {
    if (!mounted || event.pointer != _pointer) return;
    final (at, level) = _last!;
    _pointer = null;
    _last = null;
    widget.onDrawEnd(level, at);
  }

  void _cancel(PointerCancelEvent event) {
    if (!mounted || event.pointer != _pointer) return;
    _pointer = null;
    _last = null;
    widget.onDrawCancel();
  }

  void _draw(Offset position) {
    final size = context.size!;
    final count = widget.levels.length;
    final at = ((position.dx - inset) / (size.width - inset * 2) * count)
        .floor()
        .clamp(0, count - 1);
    final raw = 1 - (position.dy - inset) / (size.height - inset * 2);
    final level = (raw.clamp(0.0, 1.0) * 100).round() / 100;
    final (from, start) = _last ?? (at, level);
    if (_last == (at, level)) return;
    final span = (at - from).abs();
    _last = (at, level);
    widget.onDraw({
      // A fast finger skips bars: those between take the line it made.
      for (var i = 1; i < span; i++)
        from + (at - from).sign * i: start + (level - start) * i / span,
      at: level,
    }, at);
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (!_choosing || event is KeyUpEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowLeft:
        widget.onStep(-1);
      case LogicalKeyboardKey.arrowRight:
        widget.onStep(1);
      case LogicalKeyboardKey.escape:
        setState(() => _choosing = false);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final selected = widget.selected;
    final last = widget.levels.length - 1;
    String read(int k) {
      final at = k.clamp(0, last);
      return widget.valueOf(at, widget.levels[at]);
    }

    return Actions(
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            setState(() => _choosing = !_choosing);
            return null;
          },
        ),
        EncoderTurnIntent: EncoderDraftAction(
          isDrafting: () => _choosing,
          onTurn: (delta) => widget.onStep(delta),
        ),
      },
      child: Focus(
        canRequestFocus: widget.enabled,
        onKeyEvent: _key,
        onFocusChange: (focused) {
          if (!focused && _choosing) setState(() => _choosing = false);
        },
        child: Builder(
          builder: (context) {
            final focused = Focus.of(context).hasFocus;
            return Semantics(
              slider: true,
              enabled: widget.enabled,
              label: widget.label,
              value: read(selected),
              increasedValue: read(selected + 1),
              decreasedValue: read(selected - 1),
              onIncrease: widget.enabled && selected < last
                  ? () => widget.onStep(1)
                  : null,
              onDecrease: widget.enabled && selected > 0
                  ? () => widget.onStep(-1)
                  : null,
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: widget.enabled ? _down : null,
                onPointerMove: _move,
                onPointerUp: _up,
                onPointerCancel: _cancel,
                child: Container(
                  decoration: BoxDecoration(
                    color: surface.panelSliderGround,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: focused
                          ? surface.encoderFocus
                          : surface.menuArtLine,
                      width: focused ? 3 : 1,
                    ),
                  ),
                  child: Opacity(
                    opacity: widget.enabled ? 1 : surface.disabledOpacity,
                    child: CustomPaint(
                      size: Size.infinite,
                      painter: _BarsPainter(
                        levels: widget.levels,
                        selected: selected,
                        fill: surface.panelSliderFill,
                        selectedFill: surface.panelSliderEdge,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  const new({
    required this.levels,
    required this.selected,
    required this.fill,
    required this.selectedFill,
  });

  final List<double> levels;
  final int selected;
  final Color fill;
  final Color selectedFill;

  /// How tall a silent bar is drawn, so it can be seen and found.
  static const double _foot = 4;

  @override
  void paint(Canvas canvas, Size size) {
    const inset = _HarmonicBarsState.inset;
    final pitch = (size.width - inset * 2) / levels.length;
    final height = size.height - inset * 2;
    for (final (k, level) in levels.indexed) {
      final tall = math.max(_foot, height * level);
      canvas.drawRect(
        Rect.fromLTWH(
          inset + k * pitch + 2,
          inset + height - tall,
          pitch - 4,
          tall,
        ),
        Paint()..color = k == selected ? selectedFill : fill,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) => true;
}
