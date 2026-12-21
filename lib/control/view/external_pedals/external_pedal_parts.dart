import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/control/view/pedal_setup/expression_position_panel.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/control/view/pedal_setup/pedal_control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/pedal_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// What a footswitch is asked to do.
enum SwitchGesture {
  /// A momentary switch's press.
  press,

  /// A momentary switch's hold.
  hold,

  /// A latching switch's flip.
  change,
}

/// The words for [action] on this rig, or None.
String externalActionLabel(BuildContext context, ControlAction? action) {
  final l10n = context.l10n;
  if (action == null) return l10n.actionNone;
  return controlActionLabel(
    l10n,
    context.read<TracksCubit>().state.names,
    action,
    instruments: context.read<ControlCubit>().state.rig.instrumentNames,
  );
}

/// The action [setup] runs on [gesture].
ControlAction? switchActionOf(
  ExternalSwitchSetup setup,
  SwitchGesture gesture,
) => switch (gesture) {
  SwitchGesture.press => setup.gestures.press,
  SwitchGesture.hold => setup.gestures.hold,
  SwitchGesture.change => setup.change,
};

/// [setup] with [action] on [gesture].
ExternalSwitchSetup withSwitchAction(
  ExternalSwitchSetup setup,
  SwitchGesture gesture,
  ControlAction? action,
) => switch (gesture) {
  SwitchGesture.press => setup.copyWith(
    gestures: setup.gestures.withPress(action),
  ),
  SwitchGesture.hold => setup.copyWith(
    gestures: setup.gestures.withHold(action),
  ),
  SwitchGesture.change => setup.copyWith(
    change: action,
    clearChange: action == null,
  ),
};

/// Asks for what [setup] does on [gesture], titled [title]. Returns the
/// switch with the answer, or `null` when the picker was closed.
Future<ExternalSwitchSetup?> pickSwitchAction(
  BuildContext context, {
  required String title,
  required ExternalSwitchSetup setup,
  required SwitchGesture gesture,
}) async {
  final picked = await showControlActionPicker(
    context,
    title: title,
    current: switchActionOf(setup, gesture),
    trackNames: context.read<TracksCubit>().state.names,
  );
  if (picked == null) return null;
  return withSwitchAction(setup, gesture, picked.value);
}

/// Whether the contact [input] is closed now.
bool contactClosed(PedalState state, PedalCtrlInput input) {
  if (state.status != PedalLinkStatus.connected) return false;
  final reading = state.ctrl[input];
  return reading?.kind == PedalCtrlKind.switchPedal && reading!.value != 0;
}

/// A small-caps tag (PRESS, HOLD, HEEL): 15/800, spaced, faint.
class BoardCapsTag extends StatelessWidget {
  /// Creates a [BoardCapsTag].
  const new(this.text, {this.color = PedalBoardPalette.faint, super.key});

  /// The words.
  final String text;

  /// The colour.
  final Color color;

  @override
  Widget build(BuildContext context) => BoardText(
    text,
    size: 16,
    weight: FontWeight.w800,
    color: color,
    spacing: 1.4,
  );
}

/// One footswitch's row: its name, then what each gesture does (PRESS and
/// HOLD, or ON CHANGE), then a chevron. Each cell opens its own picker.
class SwitchActionRow extends StatelessWidget {
  /// Creates a [SwitchActionRow].
  const new({
    required this.name,
    required this.setup,
    required this.onPick,
    required this.id,
    this.pressed,
    this.selected = false,
    this.nameWidth = 108,
    this.nameSize = 25,
    this.height = 96,
    super.key,
  });

  /// The switch's name: Tip, Ring, LEFT.
  final String name;

  /// The switch.
  final ExternalSwitchSetup setup;

  /// Opens the picker for a gesture.
  final ValueChanged<SwitchGesture> onPick;

  /// The keys' stem.
  final String id;

  /// Whether the switch is held now, or null for no live dot.
  final bool? pressed;

  /// Whether the row is the one picked.
  final bool selected;

  /// The name column's width.
  final double nameWidth;

  /// The name's size.
  final double nameSize;

  /// The row's height.
  final double height;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final latching = setup.hardware == ExternalSwitchHardware.latching;
    final gestures = latching
        ? const [SwitchGesture.change]
        : const [SwitchGesture.press, SwitchGesture.hold];
    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      height: height,
      decoration: BoxDecoration(
        color: selected
            ? PedalBoardPalette.pictureMiddle
            : PedalBoardPalette.pictureMiddle.withValues(alpha: 0),
        border: const Border(
          bottom: BorderSide(color: PedalBoardPalette.sheetRule, width: 2),
        ),
      ),
      child: Row(
        children: [
          if (pressed case final pressed?)
            Padding(
              padding: const EdgeInsets.only(left: 2, right: 16),
              child: AnimatedContainer(
                key: Key('${id}_dot'),
                duration: boardPressEase(pressed),
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: pressed ? StagePalette.ink : PedalBoardPalette.dotOff,
                ),
              ),
            ),
          SizedBox(
            width: nameWidth,
            child: BoardText(
              name,
              size: nameSize,
              weight: FontWeight.w700,
              spacing: nameSize < 25 ? 1.2 : null,
            ),
          ),
          for (final (index, gesture) in gestures.indexed)
            Expanded(
              child: _GestureCell(
                key: Key('${id}_${gesture.name}'),
                tag: switch (gesture) {
                  SwitchGesture.press => l10n.extPressTag,
                  SwitchGesture.hold => l10n.extHoldTag,
                  SwitchGesture.change => l10n.extChangeTag,
                },
                action: switchActionOf(setup, gesture),
                chevron: index == gestures.length - 1,
                onTap: () => onPick(gesture),
              ),
            ),
        ],
      ),
    );
  }
}

class _GestureCell extends StatelessWidget {
  const new({
    required this.tag,
    required this.action,
    required this.chevron,
    required this.onTap,
    super.key,
  });

  final String tag;
  final ControlAction? action;
  final bool chevron;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = externalActionLabel(context, action);
    return BoardTappable(
      semanticLabel: '$tag, $label',
      onTap: onTap,
      builder: (context, pressed) => AnimatedContainer(
        duration: boardPressEase(pressed),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: pressed
              ? StagePalette.buttonPressed
              : StagePalette.buttonPressed.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  BoardCapsTag(tag),
                  const SizedBox(height: 4),
                  BoardText(
                    label,
                    size: 25,
                    weight: FontWeight.w700,
                    color: action == null
                        ? StagePalette.muted
                        : StagePalette.ink,
                  ),
                ],
              ),
            ),
            if (chevron)
              const BoardGlyphView(
                glyph: BoardGlyph.chevron,
                color: StagePalette.muted,
                size: 26,
              ),
          ],
        ),
      ),
    );
  }
}

/// The colour of an expression value's dot and range.
Color expressionValueColor(ControlValueTarget target) => switch (target) {
  FxParamTarget() => PedalBoardPalette.fxValue,
  _ => PedalBoardPalette.mixValue,
};

/// One value an expression pedal moves, as the jacks board draws it: dot,
/// name, heel, the range over the control's whole span, toe, where the
/// pedal has it now, and a chevron.
class ExpressionValueRow extends StatelessWidget {
  /// Creates an [ExpressionValueRow].
  const new({
    required this.jack,
    required this.mapping,
    required this.calibration,
    required this.onTap,
    super.key,
  });

  /// The jack the pedal is on.
  final PedalCtrlJack jack;

  /// The value and its range.
  final ExpressionMapping mapping;

  /// The pedal's travel, or null until it is taught.
  final ExpressionCalibration? calibration;

  /// Opens the value.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final labels = PedalControlLabels.watch(context, PedalSweep(mapping));
    final target = mapping.target;
    final colour = expressionValueColor(target);
    final top = target.mappingTop;
    final raw = context.select<PedalCubit, int?>(
      (cubit) => expressionReading(cubit.state, jack),
    );
    final position = raw == null
        ? null
        : calibration?.positionOf(raw) ?? raw / 255;
    final now = position == null ? null : mapping.valueAt(position);
    return BoardTappable(
      key: Key('ext_value_${target.canonicalString()}'),
      semanticLabel: labels.name,
      onTap: onTap,
      builder: (context, pressed) => AnimatedContainer(
        duration: boardPressEase(pressed),
        curve: Curves.easeOut,
        height: 94,
        decoration: BoxDecoration(
          color: pressed
              ? StagePalette.buttonPressed
              : StagePalette.buttonPressed.withValues(alpha: 0),
          border: const Border(
            bottom: BorderSide(color: PedalBoardPalette.sheetRule, width: 2),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(color: colour, shape: BoxShape.circle),
            ),
            const SizedBox(width: 18),
            Expanded(
              child: BoardText(
                labels.name,
                size: 25,
                weight: FontWeight.w700,
                color: labels.available ? StagePalette.ink : StagePalette.muted,
              ),
            ),
            SizedBox(
              width: 80,
              child: BoardText(
                controlValueReadout(l10n, target, mapping.heel),
                size: 16,
                weight: FontWeight.w600,
                color: PedalBoardPalette.faint,
                align: TextAlign.end,
              ),
            ),
            const SizedBox(width: 14),
            SizedBox(
              width: 300,
              height: 24,
              child: CustomPaint(
                painter: _RangePainter(
                  heel: mapping.heel / top,
                  toe: mapping.toe / top,
                  now: now == null ? null : now / top,
                  colour: colour,
                ),
              ),
            ),
            const SizedBox(width: 18),
            SizedBox(
              width: 80,
              child: BoardText(
                controlValueReadout(l10n, target, mapping.toe),
                size: 16,
                weight: FontWeight.w600,
                color: PedalBoardPalette.faint,
              ),
            ),
            SizedBox(
              width: 124,
              child: BoardText(
                now == null
                    ? l10n.extNoReading
                    : controlValueReadout(l10n, target, now),
                key: Key('ext_value_now_${target.canonicalString()}'),
                size: 27,
                weight: FontWeight.w700,
                color: colour,
                align: TextAlign.end,
                tabular: true,
              ),
            ),
            const SizedBox(width: 18),
            const BoardGlyphView(
              glyph: BoardGlyph.chevron,
              color: StagePalette.muted,
              size: 26,
            ),
          ],
        ),
      ),
    );
  }
}

class _RangePainter extends CustomPainter {
  const new({
    required this.heel,
    required this.toe,
    required this.now,
    required this.colour,
  });

  final double heel;
  final double toe;
  final double? now;
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    final track = RRect.fromLTRBR(
      0,
      mid - 5,
      size.width,
      mid + 5,
      const Radius.circular(5),
    );
    canvas.drawRRect(track, Paint()..color = PedalBoardPalette.rangeGround);
    final from = heel.clamp(0.0, 1.0) * size.width;
    final to = toe.clamp(0.0, 1.0) * size.width;
    canvas.drawRRect(
      RRect.fromLTRBR(
        from < to ? from : to,
        mid - 5,
        from < to ? to : from,
        mid + 5,
        const Radius.circular(5),
      ),
      Paint()..color = colour.withValues(alpha: 0.6),
    );
    if (now case final now?) {
      final x = now.clamp(0.0, 1.0) * size.width;
      canvas.drawRRect(
        RRect.fromLTRBR(x - 3, 0, x + 3, size.height, const Radius.circular(3)),
        Paint()..color = colour,
      );
    }
  }

  @override
  bool shouldRepaint(_RangePainter oldDelegate) =>
      oldDelegate.heel != heel ||
      oldDelegate.toe != toe ||
      oldDelegate.now != now ||
      oldDelegate.colour != colour;
}

/// A setup popup: the sheet fades and grows from 96 % over 160 ms, and
/// shrinks back over 120 ms, ease-out; with reduced motion it only fades.
class BoardSheetRoute<T> extends PopupRoute<T> {
  /// Creates a [BoardSheetRoute] showing [builder]'s sheet.
  new({required this.builder});

  /// Builds the sheet.
  final WidgetBuilder builder;

  @override
  Color? get barrierColor => StagePalette.scrim;

  @override
  bool get barrierDismissible => false;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 160);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => builder(context);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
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
  }
}

/// The setup sheet: 1080 wide and [height] tall whatever step it shows, with
/// a title, a line under it, Cancel at the top right and [child] under them.
/// A new step crossfades in place.
class BoardSetupSheet extends StatelessWidget {
  /// Creates a [BoardSetupSheet].
  const new({
    required this.height,
    required this.step,
    required this.title,
    required this.subtitle,
    required this.onCancel,
    required this.child,
    super.key,
  });

  /// The sheet's one height, sized for its tallest step.
  final double height;

  /// Names the step, so a new one crossfades.
  final Object step;

  /// The title.
  final String title;

  /// The line under it.
  final String subtitle;

  /// Closes the sheet.
  final VoidCallback onCancel;

  /// The step's content.
  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
    child: Container(
      key: const Key('board_setup_sheet'),
      width: 1080,
      height: height,
      decoration: BoxDecoration(
        color: PedalBoardPalette.sheet,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: PedalBoardPalette.sheetEdge, width: 2),
        boxShadow: const [
          BoxShadow(
            color: StagePalette.shadow,
            blurRadius: 120,
            spreadRadius: 30,
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(52, 44, 52, 44),
      child: Material(
        type: MaterialType.transparency,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 160),
          reverseDuration: const Duration(milliseconds: 120),
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeOut,
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.topLeft,
            children: [...previous, ?current],
          ),
          child: Column(
            key: ValueKey(step),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        BoardText(
                          title,
                          key: const Key('board_setup_sheet_title'),
                          size: 46,
                          weight: FontWeight.w800,
                        ),
                        const SizedBox(height: 6),
                        BoardText(
                          subtitle,
                          size: 25,
                          color: StagePalette.muted,
                          maxLines: 2,
                        ),
                      ],
                    ),
                  ),
                  BoardTappable(
                    key: const Key('board_setup_sheet_cancel'),
                    semanticLabel: context.l10n.extCancel,
                    onTap: onCancel,
                    builder: (context, pressed) => AnimatedOpacity(
                      duration: boardPressEase(pressed),
                      opacity: pressed ? 0.6 : 1,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 0, 8),
                        child: BoardText(
                          context.l10n.extCancel,
                          size: 24,
                          weight: FontWeight.w700,
                          color: StagePalette.muted,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Expanded(child: child),
            ],
          ),
        ),
      ),
    ),
  );
}
