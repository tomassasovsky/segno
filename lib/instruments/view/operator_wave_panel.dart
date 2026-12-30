import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/editor_controls.dart';
import 'package:segno/instruments/view/operator_editor_layout.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

const _names = ['A', 'B', 'C', 'D'];

/// Operator's drawn wave (InstrDrawWave): on the left the wave the
/// harmonics make and which oscillator's it is; on the right the harmonics
/// as bars a finger draws across, the oscillator's wave settings under
/// them. The encoder turns the bar touched last; Undo sits on its strip.
class OperatorWavePanel extends StatefulWidget {
  /// Creates an [OperatorWavePanel].
  const new({required this.layout, required this.state, super.key});

  /// Operator's layout.
  final DeviceEditorLayout layout;

  /// What the sound plays.
  final DeviceEditorState state;

  @override
  State<OperatorWavePanel> createState() => _OperatorWavePanelState();
}

class _OperatorWavePanelState extends State<OperatorWavePanel> {
  /// The oscillator shown, 0..3.
  int _oscillator = 0;

  /// The harmonic the encoder turns.
  int _harmonic = 0;

  /// What each saved change of an oscillator's harmonics replaced, the last
  /// one last.
  final List<List<Map<String, double>>> _history = [
    for (final _ in _names) <Map<String, double>>[],
  ];

  /// What Undo has just put back: its own save is not a change to undo.
  Map<String, double>? _undone;

  /// Whether Undo has something to put back, for the strip's button.
  final ValueNotifier<bool> _canUndo = ValueNotifier(false);

  late EditorEncoder _encoder;

  /// The most changes Undo goes back through.
  static const _undos = 50;

  @override
  void initState() {
    super.initState();
    _encoder = EditorEncoderScope.read(context)..hold(_targetId);
  }

  @override
  void dispose() {
    final encoder = _encoder;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => encoder.unhold(_targetId),
    );
    _canUndo.dispose();
    super.dispose();
  }

  /// The encoder target's id: the wave's own, whichever bar it turns.
  static const _targetId = 'editor_wave_bars';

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
    // Not while the tree builds: the strip's Undo listens.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _canUndo.value = _history[_oscillator].isNotEmpty && _undone == null;
      }
    });
  }

  Future<void> _undo() async {
    _encoder.flush();
    final cubit = context.read<DeviceEditorCubit>()..dropMove();
    final history = _history[_oscillator];
    if (history.isEmpty) return;
    final undone = history.removeLast();
    _undone = undone;
    _canUndo.value = false;
    await cubit.commitAll(
      undone,
      moving: operatorHarmonic(_oscillator, _harmonic),
    );
    // Its save shows by the end of the frame.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    _undone = null;
    _canUndo.value = _history[_oscillator].isNotEmpty;
  }

  Map<String, double> _named(Map<int, double> levels) => {
    for (final MapEntry(:key, :value) in levels.entries)
      operatorHarmonic(_oscillator, key): value,
  };

  int get _count =>
      16 <<
      (widget.state.values[operatorHarmonicCount(_oscillator)] ?? 0).round();

  /// Points the encoder at harmonic [k].
  void _point(int k) {
    final l10n = context.l10n;
    final name = operatorHarmonic(_oscillator, k);
    final control = widget.layout.controls[name]!;
    final parameter = widget.state.parameter(name);
    if (parameter == null) return;
    final target = editorTargetOf(
      context,
      control: control,
      parameter: parameter,
      section: '',
      label: l10n.deviceEditorHarmonic(k + 1),
      hint: l10n.deviceEditorDrawHint,
      reset: () => unawaited(context.read<DeviceEditorCubit>().commit(name, 0)),
      action: _UndoButton(canUndo: _canUndo, onUndo: () => unawaited(_undo())),
    );
    _encoder.point(
      EncoderTarget(
        id: _targetId,
        label: target.label,
        hint: target.hint,
        positionOf: target.positionOf,
        turn: target.turn,
        settle: target.settle,
        reset: target.reset,
        action: target.action,
      ),
    );
  }

  void _pick(int oscillator) {
    // A wave being drawn would never be let go.
    _encoder.flush();
    context.read<DeviceEditorCubit>().dropMove();
    _encoder.release(_targetId);
    setState(() {
      _oscillator = oscillator;
      _harmonic = 0;
    });
    _canUndo.value = _history[oscillator].isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<DeviceEditorCubit>();
    final values = widget.state.values;
    final count = _count;
    final harmonic = math.min(_harmonic, count - 1);
    final focused = EditorEncoderScope.of(context).value?.id == _targetId;
    final waveForm = widget.layout.controls[operatorWaveForm(_oscillator)]!;
    final wave = (values[waveForm.parameter] ?? 0).round();
    final plays = wave == operatorDrawnWave;
    final row = widget.layout.tabs
        .firstWhere((tab) => tab.panel == EditorTabPanel.drawnWave)
        .rows[_oscillator];
    final levels = [
      for (var k = 0; k < count; k++)
        values[operatorHarmonic(_oscillator, k)] ?? 0.0,
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 18,
      children: [
        SizedBox(
          width: 720,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 14,
            children: [
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: context.stagePalette.detail,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: context.stagePalette.detailEdge,
                      width: 2,
                    ),
                  ),
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 12,
                    children: [
                      EditorCaption(l10n.deviceEditorTheWave),
                      Expanded(
                        child: CustomPaint(
                          key: const Key('editor_wave_shape'),
                          size: Size.infinite,
                          painter: _WavePainter(
                            levels,
                            stagePalette: context.stagePalette,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                height: 64,
                child: Row(
                  spacing: 12,
                  children: [
                    BoardText(
                      l10n.deviceEditorOscillator,
                      size: 22,
                      color: context.stagePalette.muted,
                    ),
                    for (final (i, name) in _names.indexed)
                      Expanded(
                        child: BoardOption(
                          key: Key('editor_wave_$name'),
                          label: name,
                          selected: i == _oscillator,
                          onTap: () => _pick(i),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            decoration: BoxDecoration(
              color: context.stagePalette.detail,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: focused
                    ? context.stagePalette.accent
                    : context.stagePalette.detailEdge,
                width: 2,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 14,
              children: [
                EditorCaption(
                  l10n.deviceEditorHarmonicsCaption,
                  color: focused
                      ? context.stagePalette.accent
                      : context.stagePalette.faintText,
                ),
                Expanded(
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: _HarmonicBars(
                          key: ValueKey(('editor_wave_bars', _oscillator)),
                          levels: levels,
                          selected: harmonic,
                          focused: focused,
                          enabled: plays,
                          label: l10n.deviceEditorTab('drawnWave'),
                          valueOf: (k, level) =>
                              '${l10n.deviceEditorHarmonic(k + 1)}, '
                              '${editorReadout(EditorUnit.percent, level)}',
                          onFocus: () =>
                              _point(math.min(_harmonic, _count - 1)),
                          onStep: (delta) {
                            final at = (math.min(_harmonic, _count - 1) + delta)
                                .clamp(0, _count - 1);
                            setState(() => _harmonic = at);
                            _point(at);
                          },
                          onDraw: (levels, at) {
                            if (at != _harmonic || !focused) {
                              setState(() => _harmonic = at);
                              _point(at);
                            }
                            cubit.moveAll(
                              _named(levels),
                              moving: operatorHarmonic(_oscillator, at),
                            );
                          },
                          onDrawEnd: (level, at) => unawaited(
                            cubit.commit(
                              operatorHarmonic(_oscillator, at),
                              level,
                            ),
                          ),
                          onDrawCancel: cubit.cancel,
                        ),
                      ),
                      if (!plays)
                        Positioned.fill(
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
                    ],
                  ),
                ),
                Row(
                  spacing: 14,
                  children: [
                    for (final control in row.controls)
                      if (widget.state.parameter(control.parameter)
                          case final parameter?)
                        if (control.kind == EditorControlKind.selector)
                          EditorSegment(
                            key: Key('editor_control_${control.parameter}'),
                            layout: widget.layout,
                            control: control,
                            value: widget.state.valueOf(parameter),
                          )
                        else
                          Expanded(
                            child: SizedBox(
                              height: 112,
                              child: EditorTile(
                                key: Key('editor_control_${control.parameter}'),
                                layout: widget.layout,
                                control: control,
                                parameter: parameter,
                                value: widget.state.valueOf(parameter),
                              ),
                            ),
                          ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// The strip's Undo: it goes back through the drawn wave's changes.
class _UndoButton extends StatelessWidget {
  const new({required this.canUndo, required this.onUndo});

  final ValueListenable<bool> canUndo;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: canUndo,
    builder: (context, can, _) => BoardButton(
      key: const Key('editor_wave_undo'),
      label: context.l10n.deviceEditorUndo,
      onTap: can ? onUndo : null,
    ),
  );
}

/// Over the bars of a wave its oscillator does not play.
class _NotPlayed extends StatelessWidget {
  const new({required this.message, required this.onUse});

  final String message;
  final VoidCallback onUse;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(24),
    decoration: BoxDecoration(
      color: context.stagePalette.sheet,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: context.stagePalette.edge, width: 2),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 28,
      children: [
        Flexible(
          child: BoardText(
            message,
            key: const Key('editor_wave_unheard'),
            size: 22,
          ),
        ),
        BoardButton(
          key: const Key('editor_wave_use'),
          primary: true,
          label: context.l10n.deviceEditorUseDrawnWave,
          onTap: onUse,
        ),
      ],
    ),
  );
}

/// One cycle of the wave the harmonics make, each a sine at its level,
/// scaled to fill the box, on a centre rule.
class _WavePainter extends CustomPainter {
  const new(this.levels, {required this.stagePalette});

  final StagePalette stagePalette;

  final List<double> levels;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    canvas.drawLine(
      Offset(0, mid),
      Offset(size.width, mid),
      Paint()
        ..color = stagePalette.drawRule
        ..strokeWidth = 2,
    );
    const steps = 360;
    final samples = [
      for (var i = 0; i <= steps; i++)
        [
          for (final (k, level) in levels.indexed)
            if (level > 0) level * math.sin((k + 1) * 2 * math.pi * i / steps),
        ].fold<double>(0, (a, b) => a + b),
    ];
    final peak = samples.fold<double>(0, (a, b) => math.max(a, b.abs()));
    if (peak == 0) return;
    final path = Path();
    for (final (i, sample) in samples.indexed) {
      final x = size.width * i / steps;
      final y = mid - sample / peak * (mid - 4);
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = stagePalette.ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      !listEquals(old.levels, levels) || old.stagePalette != stagePalette;
}

/// The bars, numbered under them. A finger sets the level of every bar it
/// crosses; the arrow keys choose the bar the encoder turns.
class _HarmonicBars extends StatefulWidget {
  const new({
    required this.levels,
    required this.selected,
    required this.focused,
    required this.enabled,
    required this.label,
    required this.valueOf,
    required this.onFocus,
    required this.onStep,
    required this.onDraw,
    required this.onDrawEnd,
    required this.onDrawCancel,
    super.key,
  });

  /// Each bar's level, 0..1.
  final List<double> levels;

  /// The bar the encoder turns.
  final int selected;

  /// Whether the encoder turns them.
  final bool focused;

  /// Whether it can be drawn on.
  final bool enabled;

  final String label;

  /// How bar `k` at a level reads.
  final String Function(int k, double level) valueOf;

  /// The bars took the focus.
  final VoidCallback onFocus;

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
  final _focus = FocusNode(debugLabel: 'editor_wave_bars');

  /// The finger drawing; others are ignored.
  int? _pointer;

  /// Where it was last: the bar and its level.
  (int, double)? _last;

  /// The room under the bars for their numbers.
  static const double numbers = 40;

  /// The room over the bars for the chosen bar's knob.
  static const double head = 20;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  // Any of these can come after the bars are gone: the finger is still down.
  void _down(PointerDownEvent event) {
    if (_pointer != null) return;
    _pointer = event.pointer;
    _focus.requestFocus();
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
    final at = (position.dx / size.width * count).floor().clamp(0, count - 1);
    final height = size.height - numbers - head;
    final raw = 1 - (position.dy - head) / height;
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
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowLeft:
        widget.onStep(-1);
      case LogicalKeyboardKey.arrowRight:
        widget.onStep(1);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    final last = widget.levels.length - 1;
    String read(int k) {
      final at = k.clamp(0, last);
      return widget.valueOf(at, widget.levels[at]);
    }

    // The push sets the harmonic the strip shows to nothing.
    return Actions(
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            EditorEncoderScope.read(context).push();
            return null;
          },
        ),
      },
      child: Focus(
        focusNode: _focus,
        canRequestFocus: widget.enabled,
        onKeyEvent: _key,
        onFocusChange: (focused) {
          if (focused) widget.onFocus();
        },
        child: Semantics(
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
            child: Opacity(
              opacity: widget.enabled ? 1 : 0.3,
              child: CustomPaint(
                size: Size.infinite,
                painter: _BarsPainter(
                  levels: widget.levels,
                  selected: selected,
                  focused: widget.focused,
                  stagePalette: context.stagePalette,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The bars (InstrDrawWave): grey, the one the encoder turns sky with its
/// knob on top, each numbered under it; with 32 or 64 bars every fourth
/// or eighth number, and the first.
class _BarsPainter extends CustomPainter {
  const new({
    required this.levels,
    required this.selected,
    required this.focused,
    required this.stagePalette,
  });

  final StagePalette stagePalette;

  final List<double> levels;
  final int selected;
  final bool focused;

  /// How tall a silent bar is drawn, so it can be seen and found.
  static const double _foot = 4;

  @override
  void paint(Canvas canvas, Size size) {
    const head = _HarmonicBarsState.head;
    const numbers = _HarmonicBarsState.numbers;
    final pitch = size.width / levels.length;
    final double gap = math.min(12, pitch * 0.18);
    final height = size.height - head - numbers;
    final every = levels.length ~/ 16;
    for (final (k, level) in levels.indexed) {
      final tall = math.max(_foot, height * level);
      final on = k == selected;
      final bar = Rect.fromLTWH(
        k * pitch + gap / 2,
        head + height - tall,
        pitch - gap,
        tall,
      );
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          bar,
          topLeft: const Radius.circular(3),
          topRight: const Radius.circular(3),
        ),
        Paint()
          ..color = on && focused ? stagePalette.accent : stagePalette.barIdle,
      );
      if (on && focused) {
        final knob = Offset(bar.center.dx, bar.top);
        final double radius = math.min(30, pitch / 2);
        canvas
          ..save()
          ..clipRect(Rect.fromLTRB(0, 0, size.width, knob.dy))
          ..drawCircle(knob, radius, Paint()..color = stagePalette.tag)
          ..restore()
          ..save()
          ..clipRect(Rect.fromLTRB(0, knob.dy, size.width, size.height))
          ..drawCircle(knob, radius, Paint()..color = stagePalette.sliderFill)
          ..restore()
          ..drawCircle(
            knob,
            radius,
            Paint()
              ..color = stagePalette.ink
              ..style = PaintingStyle.stroke
              ..strokeWidth = 3,
          );
      }
      if (k == 0 || (k + 1) % every == 0 || on) {
        final label = TextPainter(
          text: TextSpan(
            text: '${k + 1}',
            style: TextStyle(
              fontFamily: SurfaceTheme.displayFont,
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: on && focused ? stagePalette.accent : stagePalette.muted,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        label
          ..paint(
            canvas,
            Offset(
              bar.center.dx - label.width / 2,
              head + height + numbers / 2 - label.height / 2,
            ),
          )
          ..dispose();
      }
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) => true;
}
