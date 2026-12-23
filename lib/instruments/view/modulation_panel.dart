import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/editor_controls.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// A device's modulation matrix by source (InstrModTab): the sources on the
/// left with how many controls each moves, and on the right what the
/// picked source moves, each amount turned, dragged or removed, then a row
/// to add another control for it to move.
class ModulationPanel extends StatefulWidget {
  /// Creates a [ModulationPanel].
  const new({
    required this.layout,
    required this.matrix,
    required this.state,
    super.key,
  });

  /// The device's layout.
  final DeviceEditorLayout layout;

  /// The matrix shown.
  final EditorMatrix matrix;

  /// What the sound plays.
  final DeviceEditorState state;

  @override
  State<ModulationPanel> createState() => _ModulationPanelState();
}

class _ModulationPanelState extends State<ModulationPanel> {
  late String _page = widget.matrix.pages.first;

  /// The source shown: the first that moves something, else the first.
  late String _source =
      widget.matrix.sources.where((s) => _countOf(s) > 0).firstOrNull ??
      widget.matrix.sources.first;

  /// Amounts added while at zero, so they show until the source changes.
  final _added = <String>{};

  double _amount(String parameter) => widget.state.values[parameter] ?? 0;

  List<EditorControl> _targetsOf(String source) => [
    for (final row in widget.matrix.rowsOf(_page, source))
      for (final control in row.controls)
        if (control.kind == EditorControlKind.slider) control,
  ];

  /// Each amount's target picker, the control just before it in the
  /// matrix's rows (Sampler's connections), by the amount's parameter.
  Map<String, EditorControl> _pickersOf(String source) {
    final controls = [
      for (final row in widget.matrix.rowsOf(_page, source)) ...row.controls,
    ];
    return {
      for (final (i, control) in controls.indexed)
        if (i > 0 &&
            control.kind == EditorControlKind.slider &&
            controls[i - 1].kind == EditorControlKind.picker)
          control.parameter: controls[i - 1],
    };
  }

  int _countOf(String source) =>
      _targetsOf(source).where((c) => _amount(c.parameter) != 0).length;

  void _show({required String page, required String source}) {
    EditorEncoderScope.read(context).flush();
    context.read<DeviceEditorCubit>().dropMove();
    setState(() {
      _page = page;
      _source = source;
      _added.clear();
    });
  }

  Future<void> _add() async {
    final l10n = context.l10n;
    final source = l10n.deviceEditorRow(_source);
    final free = [
      for (final control in _targetsOf(_source))
        if (_amount(control.parameter) == 0 &&
            !_added.contains(control.parameter))
          control,
    ];
    final chosen = await showPedalChoicePicker<String>(
      context,
      title: l10n.deviceEditorModAddTitle(source),
      current: '',
      groups: [
        PedalChoiceGroup(
          label: l10n.deviceEditorModAddTitle(source),
          id: 'targets',
          choices: [
            for (final control in free)
              PedalChoice(
                value: control.parameter,
                id: control.parameter,
                label: l10n.deviceEditorControl(control.label),
              ),
          ],
        ),
      ],
    );
    if (chosen != null && mounted) setState(() => _added.add(chosen.value));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final focused = EditorEncoderScope.of(context).value?.id;
    final source = _source;
    final shown = [
      for (final control in _targetsOf(source))
        if (_amount(control.parameter) != 0 ||
            _added.contains(control.parameter) ||
            control.parameter == focused)
          control,
    ];
    final free = _targetsOf(source).length > shown.length;
    final pickers = _pickersOf(source);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        Container(
          width: 420,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: context.stagePalette.detail,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: context.stagePalette.detailEdge,
              width: 2,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                child: EditorCaption(l10n.deviceEditorModSources),
              ),
              if (widget.matrix.pages.length > 1)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    spacing: 6,
                    children: [
                      for (final page in widget.matrix.pages)
                        Expanded(
                          child: BoardOption(
                            key: Key('editor_mod_page_$page'),
                            label: l10n.deviceEditorRow(page),
                            selected: page == _page,
                            onTap: () => _show(page: page, source: source),
                          ),
                        ),
                    ],
                  ),
                ),
              Expanded(
                child: EditorScroll(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 6,
                    children: [
                      for (final s in widget.matrix.sources)
                        if (_countOf(s) > 0 ||
                            !widget.matrix.unoffered.contains(s))
                          _Source(
                            key: Key('editor_mod_source_$s'),
                            name: l10n.deviceEditorRow(s),
                            count: _countOf(s),
                            selected: s == source,
                            onTap: () => _show(page: _page, source: s),
                          ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              BoardText(
                l10n.deviceEditorModMoves(l10n.deviceEditorRow(source)),
                key: const Key('editor_mod_title'),
                size: 30,
                weight: FontWeight.w700,
              ),
              Expanded(
                child: EditorScroll(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      if (shown.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: BoardText(
                            l10n.deviceEditorModNothing(
                              l10n.deviceEditorRow(source),
                            ),
                            key: const Key('editor_mod_nothing'),
                            size: 22,
                            color: context.stagePalette.muted,
                          ),
                        ),
                      for (final control in shown) ...[
                        // An amount whose target is chosen (Sampler's
                        // connections) shows its target's picker first.
                        if (pickers[control.parameter] case final picker?)
                          if (widget.state.parameter(picker.parameter)
                              case final target?)
                            SizedBox(
                              height: _Destination.height,
                              child: EditorTile(
                                key: Key('editor_control_${picker.parameter}'),
                                layout: widget.layout,
                                control: picker,
                                parameter: target,
                                value: widget.state.valueOf(target),
                                look: EditorTileLook.row,
                              ),
                            ),
                        if (widget.state.parameter(control.parameter)
                            case final parameter?)
                          _Destination(
                            key: Key('editor_control_${control.parameter}'),
                            source: source,
                            control: control,
                            parameter: parameter,
                            value: widget.state.valueOf(parameter),
                            onRemoved: () => setState(
                              () => _added.remove(control.parameter),
                            ),
                          ),
                      ],
                      if (free)
                        BoardTappable(
                          key: const Key('editor_mod_add'),
                          semanticLabel: l10n.deviceEditorModAdd(
                            l10n.deviceEditorRow(source),
                          ),
                          radius: 14,
                          onTap: () => unawaited(_add()),
                          builder: (context, pressed) => CustomPaint(
                            painter: _DashedBox(
                              stagePalette: context.stagePalette,
                            ),
                            child: SizedBox(
                              height: 84,
                              child: Center(
                                child: BoardText(
                                  l10n.deviceEditorModAdd(
                                    l10n.deviceEditorRow(source),
                                  ),
                                  size: 24,
                                  weight: FontWeight.w700,
                                  color: pressed
                                      ? context.stagePalette.ink
                                      : context.stagePalette.muted,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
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

/// A source in the list: its name and how many controls it moves; the
/// picked one white.
class _Source extends StatelessWidget {
  const new({
    required this.name,
    required this.count,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String name;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => BoardTappable(
    semanticLabel: count == 0 ? name : '$name, $count',
    selected: selected,
    onTap: onTap,
    builder: (context, pressed) => AnimatedContainer(
      duration: pressed ? Duration.zero : const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      height: 58,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: selected
            ? context.stagePalette.ink
            : pressed
            ? context.stagePalette.buttonPressed
            : null,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Expanded(
            child: BoardText(
              name,
              size: 24,
              weight: FontWeight.w700,
              color: selected
                  ? context.stagePalette.band
                  : count > 0
                  ? context.stagePalette.ink
                  : context.stagePalette.muted,
            ),
          ),
          if (count > 0)
            BoardText(
              '$count',
              size: 20,
              weight: FontWeight.w700,
              color: selected
                  ? context.stagePalette.sliderFill
                  : context.stagePalette.faintText,
            ),
        ],
      ),
    ),
  );
}

/// What a source moves and by how much: the amount's bar from its middle,
/// the amount, and Remove. Touch it and the encoder turns the amount; drag
/// across it to set it.
class _Destination extends StatefulWidget {
  const new({
    required this.source,
    required this.control,
    required this.parameter,
    required this.value,
    required this.onRemoved,
    super.key,
  });

  final String source;
  final EditorControl control;
  final AbletonParameter parameter;
  final double value;

  /// Remove was tapped: the row goes, even one added with Add.
  final VoidCallback onRemoved;

  /// The row's height; a target's picker above it matches.
  static const double height = 96;

  @override
  State<_Destination> createState() => _DestinationState();
}

class _DestinationState extends State<_Destination> {
  final _focus = FocusNode(debugLabel: 'editor_mod_amount');
  late EditorEncoder _encoder;
  double _at = 0;

  @override
  void initState() {
    super.initState();
    _encoder = EditorEncoderScope.read(context)..hold(widget.control.parameter);
  }

  @override
  void didUpdateWidget(_Destination oldWidget) {
    super.didUpdateWidget(oldWidget);
    final id = widget.control.parameter;
    if (oldWidget.control.parameter == id) return;
    _encoder
      ..hold(id)
      ..unhold(oldWidget.control.parameter);
  }

  @override
  void dispose() {
    final id = widget.control.parameter;
    final encoder = _encoder;
    WidgetsBinding.instance.addPostFrameCallback((_) => encoder.unhold(id));
    _focus.dispose();
    super.dispose();
  }

  void _point() {
    final l10n = context.l10n;
    final cubit = context.read<DeviceEditorCubit>();
    final control = widget.control;
    _encoder.point(
      editorTargetOf(
        context,
        control: control,
        parameter: widget.parameter,
        section: '',
        label: l10n.deviceEditorModRoute(
          l10n.deviceEditorRow(widget.source),
          l10n.deviceEditorControl(control.label),
        ),
        hint: l10n.deviceEditorZeroHint,
        // The push sets the amount to nothing, not to a default.
        reset: () => unawaited(cubit.commit(control.parameter, 0)),
      ),
    );
  }

  double _position(double value) => editorPosition(
    widget.control,
    value,
    min: widget.parameter.min,
    max: widget.parameter.max,
  );

  double _valueAt(double position) => editorValueAt(
    widget.control,
    position,
    min: widget.parameter.min,
    max: widget.parameter.max,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<DeviceEditorCubit>();
    final focused =
        EditorEncoderScope.of(context).value?.id == widget.control.parameter;
    final name = l10n.deviceEditorControl(widget.control.label);
    final readout = widget.control.readout(widget.value);
    return Actions(
      actions: {
        // The push puts back what the strip shows: this amount, pointed
        // when it took focus.
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _encoder.push();
            return null;
          },
        ),
      },
      child: Focus(
        focusNode: _focus,
        onFocusChange: (has) {
          if (has) _point();
        },
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
            return KeyEventResult.ignored;
          }
          final delta = switch (event.logicalKey) {
            LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowUp => 1,
            LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowDown => -1,
            _ => 0,
          };
          if (delta == 0) return KeyEventResult.ignored;
          _point();
          _encoder.turn(delta);
          return KeyEventResult.handled;
        },
        child: Semantics(
          slider: true,
          label: name,
          value: readout,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              _focus.requestFocus();
              _point();
            },
            onHorizontalDragStart: (_) {
              _focus.requestFocus();
              _point();
              _at = _position(widget.value);
            },
            onHorizontalDragUpdate: (details) {
              final width = context.size?.width ?? 1;
              _at = (_at + details.delta.dx / width).clamp(0.0, 1.0);
              cubit.move(widget.control.parameter, _valueAt(_at));
            },
            onHorizontalDragEnd: (_) => unawaited(
              cubit.commit(widget.control.parameter, _valueAt(_at)),
            ),
            onHorizontalDragCancel: cubit.cancel,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              height: _Destination.height,
              padding: const EdgeInsets.symmetric(horizontal: 24),
              decoration: BoxDecoration(
                color: focused
                    ? context.stagePalette.focusFill
                    : context.stagePalette.sheet,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: focused
                      ? context.stagePalette.accent
                      : context.stagePalette.toggleOff,
                  width: 2,
                ),
              ),
              child: Row(
                spacing: 24,
                children: [
                  SizedBox(
                    width: 300,
                    child: BoardText(name, size: 28, weight: FontWeight.w700),
                  ),
                  Expanded(
                    child: EditorBar(
                      position: _position(widget.value),
                      focused: focused,
                      fromMiddle: true,
                      height: 12,
                    ),
                  ),
                  SizedBox(
                    width: 90,
                    child: BoardText(
                      readout,
                      size: 30,
                      weight: FontWeight.w700,
                      tabular: true,
                      align: TextAlign.end,
                      color: focused
                          ? context.stagePalette.accent
                          : context.stagePalette.ink,
                    ),
                  ),
                  BoardTappable(
                    key: Key('editor_mod_remove_${widget.control.parameter}'),
                    semanticLabel: '${l10n.deviceEditorModRemove}, $name',
                    onTap: () {
                      _encoder.release(widget.control.parameter);
                      unawaited(cubit.commit(widget.control.parameter, 0));
                      widget.onRemoved();
                    },
                    builder: (context, pressed) =>
                        TweenAnimationBuilder<Color?>(
                          tween: ColorTween(
                            end: pressed
                                ? context.stagePalette.ink
                                : context.stagePalette.muted,
                          ),
                          duration: boardPressEase(pressed),
                          curve: Curves.easeOut,
                          builder: (context, color, _) => BoardText(
                            l10n.deviceEditorModRemove,
                            size: 22,
                            weight: FontWeight.w700,
                            color: color,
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

/// The 2 px dashed edge of the add row, radius 14.
class _DashedBox extends CustomPainter {
  const new({required this.stagePalette});

  final StagePalette stagePalette;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(1),
          const Radius.circular(14),
        ),
      );
    final paint = Paint()
      ..color = stagePalette.addEdge
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 14) {
        canvas.drawPath(metric.extractPath(d, d + 8), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBox old) => old.stagePalette != stagePalette;
}
