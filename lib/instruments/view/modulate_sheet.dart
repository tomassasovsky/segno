import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/editor_controls.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// Opens the Modulate sheet (InstrModulate) for the control the encoder
/// turns: every source that can move it, each with its amount. Touch a
/// source and the encoder turns its amount; Done gives the encoder back to
/// the control.
///
/// The sheet opens in 160 ms and closes in 120 ms, ease-out, over the
/// editor dimmed to 45%; with reduced motion it only fades. It keeps one
/// size: one row per source, whatever the amounts.
Future<void> showModulateSheet(
  BuildContext context, {
  required EncoderTarget control,
  required List<EditorModulation> sources,
}) async {
  final cubit = context.read<DeviceEditorCubit>();
  final encoder = EditorEncoderScope.read(context);
  await Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: false,
      barrierDismissible: true,
      barrierColor: context.stagePalette.popupScrim,
      barrierLabel: context.l10n.deviceEditorDone,
      transitionDuration: const Duration(milliseconds: 160),
      reverseTransitionDuration: const Duration(milliseconds: 120),
      pageBuilder: (context, animation, secondaryAnimation) =>
          BlocProvider.value(
            value: cubit,
            child: EditorEncoderScope(
              encoder: encoder,
              child: Actions(
                actions: {
                  EncoderTurnIntent: EncoderDraftAction(
                    isDrafting: () => encoder.value != null,
                    onTurn: encoder.turn,
                  ),
                },
                child: ModulateSheet(control: control, sources: sources),
              ),
            ),
          ),
      transitionsBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOut,
          reverseCurve: Curves.easeOut.flipped,
        );
        final faded = FadeTransition(opacity: curved, child: child);
        if (MediaQuery.disableAnimationsOf(context)) return faded;
        return ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
          child: faded,
        );
      },
    ),
  );
  // Back to the control, its source's turns saved first.
  encoder.point(control);
}

/// The Modulate sheet's body (InstrModulate): 720 wide at the board's
/// place, its title with how many sources move the control and Done, then
/// a row per source.
class ModulateSheet extends StatelessWidget {
  /// Creates a [ModulateSheet].
  const new({required this.control, required this.sources, super.key});

  /// The control the sources move.
  final EncoderTarget control;

  /// Every source that can move it.
  final List<EditorModulation> sources;

  /// The rows shown before the list scrolls.
  static const _shown = 6;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<DeviceEditorCubit>().state;
    final moving = [
      for (final source in sources)
        if (state.values[source.amount.parameter] case final value?
            when value != 0)
          source,
    ].length;
    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 600, top: 236),
        child: Material(
          type: MaterialType.transparency,
          child: Container(
            key: const Key('editor_modulate_sheet'),
            width: 720,
            padding: const EdgeInsets.fromLTRB(32, 26, 32, 22),
            decoration: BoxDecoration(
              color: context.stagePalette.popup,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: context.stagePalette.popupEdge,
                width: 2,
              ),
              boxShadow: [
                BoxShadow(
                  color: context.stagePalette.popupShadow,
                  offset: const Offset(0, 30),
                  blurRadius: 80,
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    spacing: 16,
                    children: [
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          spacing: 16,
                          children: [
                            Flexible(
                              child: BoardText(
                                l10n.deviceEditorModulateTitle(
                                  l10n.deviceEditorControl(
                                    sources.first.amount.label,
                                  ),
                                ),
                                size: 34,
                                weight: FontWeight.w800,
                              ),
                            ),
                            BoardText(
                              l10n.deviceEditorModulateCount(moving),
                              key: const Key('editor_modulate_count'),
                              size: 22,
                              color: context.stagePalette.muted,
                            ),
                          ],
                        ),
                      ),
                      BoardTappable(
                        key: const Key('editor_modulate_done'),
                        semanticLabel: l10n.deviceEditorDone,
                        radius: 8,
                        onTap: () => Navigator.of(context).pop(),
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
                                l10n.deviceEditorDone,
                                size: 24,
                                weight: FontWeight.w700,
                                color: color,
                              ),
                            ),
                      ),
                    ],
                  ),
                ),
                // Six rows show, as the board draws; more scroll. The sheet
                // keeps this height whatever the amounts.
                SizedBox(
                  height:
                      _SourceRow.height *
                      (sources.length < _shown ? sources.length : _shown),
                  child: EditorScroll(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final source in sources)
                          if (state.parameter(source.amount.parameter)
                              case final parameter?)
                            _SourceRow(
                              key: Key('editor_modulate_${source.source}'),
                              control: control,
                              source: source,
                              parameter: parameter,
                              value: state.valueOf(parameter),
                            ),
                      ],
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

/// A source's row: its name, its amount's bar from the middle, and the
/// amount. Touch it and the encoder turns the amount; drag across it to
/// set it; the encoder's push puts 0 back.
class _SourceRow extends StatefulWidget {
  const new({
    required this.control,
    required this.source,
    required this.parameter,
    required this.value,
    super.key,
  });

  final EncoderTarget control;
  final EditorModulation source;
  final AbletonParameter parameter;
  final double value;

  /// A row's height, its rule included.
  static const double height = 62;

  @override
  State<_SourceRow> createState() => _SourceRowState();
}

class _SourceRowState extends State<_SourceRow> {
  final _focus = FocusNode(debugLabel: 'modulate_source');
  late EditorEncoder _encoder;

  /// Where a drag has taken the amount, as its share of [_reach] (-1 to
  /// 1, the bar's middle at 0); null until the finger moves.
  double? _dragShare;

  EditorControl get _amount => widget.source.amount;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _encoder = EditorEncoderScope.read(context);
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _point() {
    final l10n = context.l10n;
    final cubit = context.read<DeviceEditorCubit>();
    _encoder.point(
      editorTargetOf(
        context,
        control: _amount,
        parameter: widget.parameter,
        section: '',
        label: l10n.deviceEditorModulateAmount(
          widget.control.label,
          l10n.deviceEditorRow(widget.source.source),
        ),
        hint: l10n.deviceEditorModulateHint,
        reset: () => unawaited(cubit.commit(_amount.parameter, 0)),
      ),
    );
  }

  /// How far the amount reaches either way: the bar's half width.
  double get _reach {
    final p = widget.parameter;
    return p.max.abs() > p.min.abs() ? p.max.abs() : p.min.abs();
  }

  /// The amount at [share] of [_reach], as the bar draws it.
  double _valueAt(double share) =>
      (share * _reach).clamp(widget.parameter.min, widget.parameter.max);

  /// The bar's width: the row less the name, the readout and the gaps.
  static const double _barWidth = 720 - 64 - 210 - 80 - 2 * 18;

  KeyEventResult _key(FocusNode node, KeyEvent event) {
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
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final focused =
        EditorEncoderScope.of(context).value?.id == _amount.parameter;
    final value = widget.value;
    final reach = _reach;
    final share = reach == 0 ? 0.0 : (value / reach).clamp(-1.0, 1.0);
    final readout = _amount.readout(value);
    final name = l10n.deviceEditorRow(widget.source.source);
    // The push sets the amount the strip shows to nothing.
    return Actions(
      actions: {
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
          slider: true,
          label: name,
          value: readout,
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              _focus.requestFocus();
              _point();
            },
            // A drag moves the amount from where it stands, by the distance
            // the finger travels along the bar; half the bar is the whole
            // reach either way.
            onHorizontalDragStart: (_) => _point(),
            onHorizontalDragUpdate: (details) {
              final from = _dragShare ?? share;
              final next = (from + details.delta.dx / (_barWidth / 2)).clamp(
                -1.0,
                1.0,
              );
              _dragShare = next;
              context.read<DeviceEditorCubit>().move(
                _amount.parameter,
                _valueAt(next),
              );
            },
            onHorizontalDragEnd: (_) {
              final moved = _dragShare;
              _dragShare = null;
              // A drag that never moved changes nothing.
              if (moved == null) return;
              unawaited(
                context.read<DeviceEditorCubit>().commit(
                  _amount.parameter,
                  _valueAt(moved),
                ),
              );
            },
            onHorizontalDragCancel: () {
              if (_dragShare == null) return;
              _dragShare = null;
              context.read<DeviceEditorCubit>().dropMove();
            },
            child: Container(
              height: _SourceRow.height,
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: context.stagePalette.drawRule,
                    width: 2,
                  ),
                ),
              ),
              child: Row(
                spacing: 18,
                children: [
                  SizedBox(
                    width: 210,
                    child: BoardText(
                      name,
                      size: 24,
                      weight: FontWeight.w700,
                      color: value == 0
                          ? context.stagePalette.muted
                          : context.stagePalette.ink,
                    ),
                  ),
                  Expanded(
                    child: SizedBox(
                      height: 20,
                      child: CustomPaint(
                        painter: _AmountPainter(
                          share,
                          stagePalette: context.stagePalette,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 80,
                    child: BoardText(
                      readout,
                      size: 24,
                      weight: FontWeight.w700,
                      tabular: true,
                      align: TextAlign.end,
                      color: focused
                          ? context.stagePalette.accent
                          : value == 0
                          ? context.stagePalette.faintText
                          : context.stagePalette.ink,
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

/// An amount's 12 px bar, filled from its middle by [share] (-1..1), with
/// the middle marked past its edges.
class _AmountPainter extends CustomPainter {
  const new(this.share, {required this.stagePalette});

  final StagePalette stagePalette;

  final double share;

  @override
  void paint(Canvas canvas, Size size) {
    final bar = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: size.width,
      height: 12,
    );
    canvas
      ..save()
      ..clipRRect(RRect.fromRectAndRadius(bar, const Radius.circular(6)))
      ..drawRect(bar, Paint()..color = stagePalette.tag);
    final middle = bar.center.dx;
    final at = middle + share * bar.width / 2;
    if (share != 0) {
      canvas.drawRect(
        Rect.fromLTRB(
          at < middle ? at : middle,
          bar.top,
          at < middle ? middle : at,
          bar.bottom,
        ),
        Paint()..color = stagePalette.accent,
      );
    }
    canvas
      ..restore()
      ..drawRect(
        Rect.fromCenter(
          center: Offset(middle, bar.center.dy),
          width: 2,
          height: 20,
        ),
        Paint()..color = stagePalette.edgePressed,
      );
  }

  @override
  bool shouldRepaint(_AmountPainter old) =>
      old.share != share || old.stagePalette != stagePalette;
}
