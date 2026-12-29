import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/double_tap.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/fx_labels.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_pedal.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_spec.dart';
import 'package:segno/looper/view/sound/board/board_controls.dart';
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/looper/view/sound/board/board_header.dart';
import 'package:segno/looper/view/sound/board/board_pedals.dart';
import 'package:segno/looper/view/sound/board/board_touch.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// Sets a parameter of the pedal seen close up.
typedef BoardSetParam = void Function(int param, double value);

/// The controls of one pedal, beside it, and what can be done with it.
class BoardCloseUp extends StatelessWidget {
  /// Creates a [BoardCloseUp] on [pedal].
  const new({
    required this.pedal,
    required this.controls,
    required this.selected,
    required this.copying,
    required this.onSelect,
    required this.onSet,
    required this.onKept,
    required this.onChoose,
    required this.onSwap,
    required this.onCopy,
    required this.onReset,
    required this.onFootswitch,
    required this.onRemove,
    this.footswitchOpen = false,
    this.footswitchKey,
    super.key,
  });

  /// The pedal.
  final BoardPedal pedal;

  /// Its controls.
  final List<BoardControl> controls;

  /// The control the encoder turns.
  final int selected;

  /// Whether a tile of the bottom row takes a copy.
  final bool copying;

  /// Told which control was touched.
  final ValueChanged<int> onSelect;

  /// See [BoardSetParam].
  final BoardSetParam onSet;

  /// Told what the parameters were before the change that ended.
  final ValueChanged<Map<int, double>> onKept;

  /// Opens the positions of a choice.
  final ValueChanged<int> onChoose;

  /// Opens the shelf for another pedal in its place.
  final VoidCallback onSwap;

  /// Shows the tiles that can take a copy, or hides them.
  final VoidCallback onCopy;

  /// Puts every setting back to how the pedal comes.
  final VoidCallback onReset;

  /// Opens the footswitches that can turn it on and off.
  final VoidCallback onFootswitch;

  /// Whether they are open.
  final bool footswitchOpen;

  /// Finds the button that opens them.
  final Key? footswitchKey;

  /// Takes it off the board.
  final VoidCallback onRemove;

  void _way(BuildContext context, BoardControl control, {required bool time}) {
    final ways = control.time;
    if (ways == null || control.onTime == time) return;
    final entry = control.entry;
    onKept({
      ways.time: entry.params[ways.time],
      ways.choice: entry.params[ways.choice],
    });
    if (time) {
      final tempo = context.read<TempoCubit>().state;
      // The time first, as long as the note is now: the change is not heard.
      onSet(
        ways.time,
        ways.settingOfNote(
          entry,
          bpm: context.read<LooperBloc>().state.loopBpm ?? tempo.bpm,
          tsNum: tempo.tsNum,
          tsDen: tempo.tsDen,
        ),
      );
    }
    onSet(ways.choice, time ? 1 : 0);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final count = controls.length;
    final columns = count <= 3 ? math.max(1, count) : (count == 4 ? 2 : 3);
    final size = count <= 3 ? 270.0 : 158.0;
    final scrolls = count > 6;
    final spec = kFxStompSpecs[pedal.art?.look];
    final knobs = Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 20,
      children: [
        for (var row = 0; row * columns < count; row++)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: count > 3
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            spacing: 10,
            children: [
              for (var i = row * columns; i < row * columns + columns; i++)
                SizedBox(
                  width: count == 4 ? 380 : 320,
                  child: i >= count
                      ? null
                      : Center(
                          child: _Control(
                            key: Key('board_control_$i'),
                            control: controls[i],
                            spec: spec,
                            size: size,
                            selected: i == selected,
                            sideways: scrolls,
                            onSelect: () => onSelect(i),
                            onSet: onSet,
                            onKept: onKept,
                            onChoose: () => onChoose(i),
                            onWay: (time) =>
                                _way(context, controls[i], time: time),
                          ),
                        ),
                ),
            ],
          ),
      ],
    );
    return Column(
      children: [
        SizedBox(
          height: 630,
          child: scrolls
              ? ScrollEdgeFade(
                  axis: Axis.vertical,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: knobs,
                  ),
                )
              : Center(child: knobs),
        ),
        SizedBox(
          height: 90,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              spacing: 10,
              children: [
                BoardButton(
                  key: const Key('board_swap'),
                  label: l10n.boardSwap,
                  glyph: BoardGlyph.swap,
                  onTap: onSwap,
                ),
                BoardButton(
                  key: const Key('board_copy'),
                  label: l10n.boardCopyTo,
                  glyph: BoardGlyph.copy,
                  on: copying,
                  onTap: onCopy,
                ),
                BoardButton(
                  key: const Key('board_reset'),
                  label: l10n.boardReset,
                  glyph: BoardGlyph.reset,
                  onTap: onReset,
                ),
                KeyedSubtree(
                  key: footswitchKey,
                  child: BoardButton(
                    key: const Key('board_footswitch'),
                    label: l10n.boardFootswitch,
                    glyph: BoardGlyph.footswitch,
                    on: footswitchOpen,
                    onTap: onFootswitch,
                  ),
                ),
                BoardButton(
                  key: const Key('board_remove'),
                  label: l10n.boardRemove,
                  glyph: BoardGlyph.trash,
                  onTap: onRemove,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Control extends StatefulWidget {
  const new({
    required this.control,
    required this.spec,
    required this.size,
    required this.selected,
    required this.sideways,
    required this.onSelect,
    required this.onSet,
    required this.onKept,
    required this.onChoose,
    required this.onWay,
    super.key,
  });

  final BoardControl control;
  final FxStompSpec? spec;
  final double size;
  final bool selected;

  /// Whether only a sideways drag turns it: the controls scroll.
  final bool sideways;
  final VoidCallback onSelect;
  final BoardSetParam onSet;
  final ValueChanged<Map<int, double>> onKept;
  final VoidCallback onChoose;
  final ValueChanged<bool> onWay;

  @override
  State<_Control> createState() => _ControlState();
}

class _ControlState extends State<_Control> {
  double _from = 0;
  double _before = 0;

  /// The last value written: what is on show can be a frame behind it.
  double _to = 0;
  Offset _start = Offset.zero;
  final DoubleTap _taps = DoubleTap();
  bool _turning = false;

  void _down(PointerDownEvent event) {
    final control = widget.control;
    if (_taps.pressed(event) && widget.selected) {
      final before = control.entry.params[control.index];
      final to = control.written(control.resting);
      if (to != before) {
        widget
          ..onSet(control.index, to)
          ..onKept({control.index: before});
      }
    }
    widget.onSelect();
  }

  void _begin(DragStartDetails details) {
    final control = widget.control;
    _start = details.localPosition;
    _from = control.setting;
    _before = _to = control.entry.params[control.index];
    setState(() => _turning = true);
  }

  void _turn(DragUpdateDetails details) {
    if (!_turning) return;
    final moved = details.localPosition - _start;
    final by = widget.sideways ? moved.dx : moved.dx - moved.dy;
    final control = widget.control;
    _to = control.written(_from + by / 420);
    widget.onSet(control.index, _to);
  }

  void _end() {
    if (!_turning) return;
    setState(() => _turning = false);
    if ((_to - _before).abs() > 0.004) {
      widget.onKept({widget.control.index: _before});
    }
  }

  /// Another pedal took its place under the finger: the turn ends here, and
  /// is kept once the page is built.
  @override
  void dispose() {
    if (_turning && (_to - _before).abs() > 0.004) {
      final before = {widget.control.index: _before};
      scheduleMicrotask(() => widget.onKept(before));
    }
    super.dispose();
  }

  void _step(int way) {
    final control = widget.control;
    final before = control.entry.params[control.index];
    widget
      ..onSet(
        control.index,
        control.written(control.setting + way * control.step),
      )
      ..onKept({control.index: before});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final control = widget.control;
    final text = control.text(l10n);
    final name = _ControlName(
      text: control.label,
      selected: widget.selected,
      active: _turning,
    );
    if (control.isChoice) {
      return SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 50),
            SizedBox(
              height: widget.size,
              child: Center(
                child: BoardTap(
                  semanticLabel: '${control.label}, $text',
                  borderRadius: 44,
                  color: context.soundBoardPalette.disc,
                  pressedColor: context.soundBoardPalette.choice,
                  back: Duration.zero,
                  onTap: () {
                    widget.onSelect();
                    widget.onChoose();
                  },
                  child: Container(
                    height: 88,
                    constraints: const BoxConstraints(
                      minWidth: 190,
                      maxWidth: 300,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 30),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(44),
                      border: Border(
                        top: BorderSide(
                          color: context.soundBoardPalette.outline,
                          width: 2,
                        ),
                      ),
                    ),
                    child: Center(
                      widthFactor: 1,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: AppText(
                          text,
                          maxLines: 1,
                          style: TextStyle(
                            color: context.soundBoardPalette.ink,
                            fontSize: 32,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            name,
          ],
        ),
      );
    }
    final spec = widget.spec;
    final knob = Listener(
      onPointerDown: _down,
      onPointerMove: _taps.moved,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: widget.sideways ? null : _begin,
        onPanUpdate: widget.sideways ? null : _turn,
        onPanEnd: widget.sideways ? null : (_) => _end(),
        onPanCancel: widget.sideways ? null : _end,
        onHorizontalDragStart: widget.sideways ? _begin : null,
        onHorizontalDragUpdate: widget.sideways ? _turn : null,
        onHorizontalDragEnd: widget.sideways ? (_) => _end() : null,
        onHorizontalDragCancel: widget.sideways ? _end : null,
        child: Semantics(
          slider: true,
          label: control.label,
          value: text,
          increasedValue: control.text(
            context.l10n,
            at: control.setting + control.step,
          ),
          decreasedValue: control.text(
            context.l10n,
            at: control.setting - control.step,
          ),
          onIncrease: () => _step(1),
          onDecrease: () => _step(-1),
          child: ExcludeSemantics(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 44,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: AppText(
                      text,
                      maxLines: 1,
                      style: TextStyle(
                        color: context.soundBoardPalette.ink,
                        fontSize: 36,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                RepaintBoundary(
                  child: CustomPaint(
                    size: Size.square(widget.size),
                    painter: _KnobPainter(
                      setting: control.setting,
                      ring: spec?.led ?? context.soundBoardPalette.ink,
                      style: spec?.knob ?? FxStompKnobStyle.black,
                      cap: spec?.knobCap,
                      accent: spec?.accent ?? context.soundBoardPalette.ink,
                      soundBoardPalette: context.soundBoardPalette,
                    ),
                  ),
                ),
                name,
              ],
            ),
          ),
        ),
      ),
    );
    return SizedBox(
      width: 300,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(width: 250 < widget.size ? widget.size : 250, child: knob),
          if (control.time != null) ...[
            const SizedBox(height: 6),
            _NoteOrTime(control: control, onWay: widget.onWay),
          ],
        ],
      ),
    );
  }
}

class _ControlName extends StatelessWidget {
  const new({required this.text, required this.selected, required this.active});

  final String text;
  final bool selected;
  final bool active;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Container(
      height: 44,
      constraints: const BoxConstraints(maxWidth: 300),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: selected
                ? context.soundBoardPalette.sky
                : context.soundBoardPalette.skyClear,
            width: 5,
          ),
        ),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: AppText(
          text,
          maxLines: 1,
          style: TextStyle(
            color: selected || active
                ? context.soundBoardPalette.ink
                : context.soundBoardPalette.muted,
            fontSize: 26,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
  );
}

/// The two ways to set a time: by note, or by time.
class _NoteOrTime extends StatelessWidget {
  const new({required this.control, required this.onWay});

  final BoardControl control;
  final ValueChanged<bool> onWay;

  @override
  Widget build(BuildContext context) {
    final ways = control.entry.type.params[control.time!.choice];
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: context.soundBoardPalette.disc,
        borderRadius: BorderRadius.circular(30),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final time in const [false, true])
            StageTap(
              selected: control.onTime == time,
              borderRadius: 26,
              onTap: () => onWay(time),
              child: Container(
                height: 52,
                padding: const EdgeInsets.symmetric(horizontal: 22),
                decoration: BoxDecoration(
                  color: control.onTime == time
                      ? context.soundBoardPalette.ink
                      : context.soundBoardPalette.inkClear,
                  borderRadius: BorderRadius.circular(26),
                ),
                child: Center(
                  widthFactor: 1,
                  child: AppText(
                    context.l10n.fxParamValueText(ways, time ? 1 : 0),
                    style: TextStyle(
                      color: control.onTime == time
                          ? context.soundBoardPalette.onInk
                          : context.soundBoardPalette.muted,
                      fontSize: 24,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A knob in its pedal's style, in a ring that shows its setting.
class _KnobPainter extends CustomPainter {
  const new({
    required this.setting,
    required this.ring,
    required this.style,
    required this.cap,
    required this.accent,
    required this.soundBoardPalette,
  });

  final SoundBoardPalette soundBoardPalette;

  final double setting;
  final Color ring;
  final FxStompKnobStyle style;
  final Color? cap;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final unit = size.width / 148;
    final centre = size.center(Offset.zero);
    final box = Rect.fromCircle(center: centre, radius: 66 * unit);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 8 * unit;
    const start = -225 * math.pi / 180;
    const whole = 270 * math.pi / 180;
    canvas
      ..drawArc(
        box,
        start,
        whole,
        false,
        stroke..color = soundBoardPalette.dialTrack,
      )
      ..drawArc(
        box,
        start,
        math.max(0.001, whole * setting.clamp(0.0, 1.0)),
        false,
        stroke..color = ring,
      )
      ..save()
      ..translate(centre.dx - 50 * unit, centre.dy - 50 * unit);
    paintFxStompKnob(
      canvas,
      50 * unit,
      style: style,
      cap: cap,
      accent: accent,
      setting: setting,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_KnobPainter old) =>
      old.setting != setting ||
      old.ring != ring ||
      old.style != style ||
      old.cap != cap ||
      old.accent != accent ||
      old.soundBoardPalette != soundBoardPalette;
}
