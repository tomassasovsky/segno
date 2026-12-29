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
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/control/view/pedal_setup/pedal_control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/fade_time_label.dart';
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

/// The reading of the expression pedal on [jack], or `null` when the jack
/// reports none.
int? expressionReading(PedalState state, PedalCtrlJack jack) {
  if (state.status != PedalLinkStatus.connected) return null;
  final reading = state.ctrl[PedalCtrlInput(jack, PedalCtrlContact.tip)];
  return reading?.kind == PedalCtrlKind.expression ? reading?.raw : null;
}

/// Where the expression pedal on [jack] is, 0 at the heel to 1 at the toe,
/// or `null` when the jack reports none.
double? expressionPosition(
  PedalState state,
  PedalCtrlJack jack,
  ExpressionCalibration? calibration,
) {
  final raw = expressionReading(state, jack);
  if (raw == null) return null;
  return calibration?.positionOf(raw) ?? raw / 255;
}

/// A small-caps tag (PRESS, HOLD, HEEL), faint: 16/700 on the pages, and
/// larger and 800 on the setup sheets.
class BoardCapsTag extends StatelessWidget {
  /// Creates a [BoardCapsTag].
  const new(this.text, {this.size = 16, this.color, super.key});

  /// The words.
  final String text;

  /// The size.
  final double size;

  /// The colour, or null for the usual one.
  final Color? color;

  @override
  Widget build(BuildContext context) => BoardText(
    text,
    size: size,
    weight: size > 16 ? FontWeight.w800 : FontWeight.w700,
    color: color ?? context.pedalBoardPalette.faint,
    spacing: size > 16 ? 1.4 : 1.2,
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
    this.ruled = true,
    this.sheet = false,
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

  /// Whether a line runs under the row.
  final bool ruled;

  /// Whether the row is on a setup sheet, where it is drawn larger.
  final bool sheet;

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
      height: sheet ? 104 : 96,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            context.pedalBoardPalette.pictureMiddle.withValues(
              alpha: selected ? 1 : 0,
            ),
            context.pedalBoardPalette.pictureMiddle.withValues(alpha: 0),
          ],
        ),
        border: ruled
            ? Border(
                bottom: BorderSide(
                  color: sheet
                      ? context.pedalBoardPalette.sheetRule
                      : context.stagePalette.bandRule,
                  width: 2,
                ),
              )
            : null,
      ),
      child: Row(
        children: [
          // The dot stands under the tiles' words, inside the row's wash.
          if (pressed != null) const SizedBox(width: 16),
          if (pressed case final pressed?)
            Padding(
              padding: const EdgeInsets.only(right: 18),
              child: AnimatedContainer(
                key: Key('${id}_dot'),
                duration: boardPressEase(pressed),
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: pressed
                      ? context.stagePalette.ink
                      : context.pedalBoardPalette.dotOff,
                  boxShadow: [
                    BoxShadow(
                      color: context.stagePalette.ink.withValues(
                        alpha: pressed ? 1 : 0,
                      ),
                      blurRadius: 10,
                    ),
                  ],
                ),
              ),
            ),
          SizedBox(
            // The cells' own 8 px makes the board's 18 and 24 px gaps.
            width: sheet ? 146 : 100,
            child: BoardText(
              name,
              size: 24,
              weight: FontWeight.w700,
              spacing: sheet ? 1.6 : null,
            ),
          ),
          for (final (index, gesture) in gestures.indexed)
            Expanded(
              // The last cell holds the chevron too.
              flex: index == gestures.length - 1 ? 52 : 48,
              child: _GestureCell(
                key: Key('${id}_${gesture.name}'),
                tag: switch (gesture) {
                  SwitchGesture.press => l10n.extPressTag,
                  SwitchGesture.hold => l10n.extHoldTag,
                  SwitchGesture.change => l10n.extChangeTag,
                },
                action: switchActionOf(setup, gesture),
                chevron: index == gestures.length - 1,
                sheet: sheet,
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
    required this.sheet,
    required this.onTap,
    super.key,
  });

  final String tag;
  final ControlAction? action;
  final bool chevron;
  final bool sheet;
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
        padding: const EdgeInsets.only(left: 8),
        decoration: BoxDecoration(
          color: pressed
              ? context.stagePalette.buttonPressed
              : context.stagePalette.buttonPressed.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  BoardCapsTag(tag, size: sheet ? 17 : 16),
                  if (!sheet) const SizedBox(height: 2),
                  BoardText(
                    label,
                    size: sheet ? 30 : 24,
                    weight: FontWeight.w700,
                    color: action == null
                        ? context.pedalBoardPalette.faint
                        : context.stagePalette.ink,
                  ),
                ],
              ),
            ),
            if (chevron)
              BoardGlyphView(
                glyph: BoardGlyph.chevron,
                color: context.stagePalette.dim,
                size: 26,
              ),
          ],
        ),
      ),
    );
  }
}

/// The colour of an expression value's dot and range.
Color expressionValueColor(
  PedalBoardPalette pedalBoardPalette,
  ControlValueTarget target,
) => switch (target) {
  FxParamTarget() => pedalBoardPalette.fxValue,
  _ => pedalBoardPalette.mixValue,
};

/// The dot before a control's name, with the space around it: where a
/// switch's own dot and name stand, so the rows of a jack share both edges.
class ControlDot extends StatelessWidget {
  /// Creates a [ControlDot].
  const new({required this.color, super.key});

  /// The control's colour.
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 16, right: 18),
    child: Container(
      width: 14,
      height: 14,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    ),
  );
}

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
    required this.onChooseAnother,
    this.ruled = true,
    super.key,
  });

  /// Whether a line runs under the row.
  final bool ruled;

  /// The jack the pedal is on.
  final PedalCtrlJack jack;

  /// The value and its range.
  final ExpressionMapping mapping;

  /// The pedal's travel, or null until it is taught.
  final ExpressionCalibration? calibration;

  /// Opens the value.
  final VoidCallback onTap;

  /// Moves another value over the same range, once this one's effect was
  /// removed.
  final VoidCallback onChooseAnother;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final labels = PedalControlLabels.watch(context, PedalSweep(mapping));
    final target = mapping.target;
    if (labels.effectRemoved) {
      return RemovedEffectRow(
        id: 'ext_value_${target.canonicalString()}',
        place: labels.destination,
        ruled: ruled,
        onTap: onTap,
        onChooseAnother: onChooseAnother,
      );
    }
    final colour = expressionValueColor(context.pedalBoardPalette, target);
    final top = target.mappingTop;
    final position = context.select<PedalCubit, double?>(
      (cubit) => expressionPosition(cubit.state, jack, calibration),
    );
    final now = position == null ? null : mapping.valueAt(position);
    final fadeUnit = watchFadeUnit(context);
    return BoardTappable(
      key: Key('ext_value_${target.canonicalString()}'),
      semanticLabel: labels.full,
      onTap: onTap,
      builder: (context, pressed) => AnimatedContainer(
        duration: boardPressEase(pressed),
        curve: Curves.easeOut,
        height: ruled ? 94 : 92,
        decoration: BoxDecoration(
          color: pressed
              ? context.stagePalette.buttonPressed
              : context.stagePalette.buttonPressed.withValues(alpha: 0),
          border: ruled
              ? Border(
                  bottom: BorderSide(
                    color: context.stagePalette.bandRule,
                    width: 2,
                  ),
                )
              : null,
        ),
        child: Row(
          children: [
            ControlDot(color: colour),
            SizedBox(
              width: 218,
              child: BoardText(
                labels.full,
                size: 24,
                weight: FontWeight.w700,
                maxLines: 2,
                color: labels.available
                    ? context.stagePalette.ink
                    : context.stagePalette.muted,
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 72,
              child: BoardText(
                controlValueReadout(
                  l10n,
                  target,
                  mapping.heel,
                  fadeUnit: fadeUnit,
                ),
                size: 16,
                weight: FontWeight.w700,
                color: context.pedalBoardPalette.faint,
                align: TextAlign.end,
              ),
            ),
            const SizedBox(width: 18),
            Expanded(
              child: SizedBox(
                height: 28,
                child: CustomPaint(
                  painter: _RangePainter(
                    heel: mapping.heel / top,
                    toe: mapping.toe / top,
                    now: now == null ? null : now / top,
                    colour: colour,
                    pedalBoardPalette: context.pedalBoardPalette,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 18),
            SizedBox(
              width: 72,
              child: BoardText(
                controlValueReadout(
                  l10n,
                  target,
                  mapping.toe,
                  fadeUnit: fadeUnit,
                ),
                size: 16,
                weight: FontWeight.w700,
                color: context.pedalBoardPalette.faint,
              ),
            ),
            SizedBox(
              width: 124,
              child: BoardText(
                now == null
                    ? l10n.extNoReading
                    : controlValueReadout(
                        l10n,
                        target,
                        now,
                        fadeUnit: fadeUnit,
                      ),
                key: Key('ext_value_now_${target.canonicalString()}'),
                size: 26,
                weight: FontWeight.w700,
                color: colour,
                align: TextAlign.end,
                tabular: true,
              ),
            ),
            const SizedBox(width: 18),
            BoardGlyphView(
              glyph: BoardGlyph.chevron,
              color: context.stagePalette.dim,
              size: 26,
            ),
          ],
        ),
      ),
    );
  }
}

/// The row of a control whose effect was removed: where the effect was, that
/// it is gone, and "Choose another". The rest of the row opens the control.
class RemovedEffectRow extends StatelessWidget {
  /// Creates a [RemovedEffectRow].
  const new({
    required this.id,
    required this.place,
    required this.onTap,
    required this.onChooseAnother,
    this.ruled = true,
    super.key,
  });

  /// The row's key; its button's is this with `_choose` after it.
  final String id;

  /// Where the effect was.
  final String place;

  /// Whether a line runs under the row.
  final bool ruled;

  /// Opens the control.
  final VoidCallback onTap;

  /// Chooses something else in its place.
  final VoidCallback onChooseAnother;

  /// The row's height without its rule: the button clear of both edges.
  static const double height = 92;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      height: height + (ruled ? 2 : 0),
      decoration: ruled
          ? BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: context.stagePalette.bandRule,
                  width: 2,
                ),
              ),
            )
          : null,
      child: Row(
        children: [
          Expanded(
            child: BoardTappable(
              key: Key(id),
              semanticLabel: '$place, ${l10n.bindingEffectRemoved}',
              onTap: onTap,
              builder: (context, pressed) => AnimatedContainer(
                duration: boardPressEase(pressed),
                curve: Curves.easeOut,
                height: height,
                color: pressed
                    ? context.stagePalette.buttonPressed
                    : context.stagePalette.buttonPressed.withValues(alpha: 0),
                child: Row(
                  children: [
                    // Grey: there is nothing to move.
                    ControlDot(color: context.pedalBoardPalette.faint),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 3,
                        children: [
                          BoardText(place, size: 23, weight: FontWeight.w700),
                          BoardText(
                            l10n.bindingEffectRemoved,
                            size: 18,
                            color: context.stagePalette.amber,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 18),
          BoardButton(
            key: Key('${id}_choose'),
            label: l10n.bindingChooseAnother,
            anchor: AlignmentDirectional.centerEnd,
            onTap: onChooseAnother,
          ),
          // The row's own way in, past the button.
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTap: onTap,
            child: SizedBox(
              height: height,
              child: Padding(
                padding: const EdgeInsets.only(left: 18),
                child: Center(
                  child: BoardGlyphView(
                    glyph: BoardGlyph.chevron,
                    color: context.stagePalette.dim,
                    size: 26,
                    stroke: 2.6,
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

class _RangePainter extends CustomPainter {
  const new({
    required this.heel,
    required this.toe,
    required this.now,
    required this.colour,
    required this.pedalBoardPalette,
  });

  final PedalBoardPalette pedalBoardPalette;

  final double heel;
  final double toe;
  final double? now;
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    final track = RRect.fromLTRBR(
      0,
      mid - 6,
      size.width,
      mid + 6,
      const Radius.circular(6),
    );
    canvas.drawRRect(track, Paint()..color = pedalBoardPalette.rangeGround);
    final from = heel.clamp(0.0, 1.0) * size.width;
    final to = toe.clamp(0.0, 1.0) * size.width;
    canvas.drawRRect(
      RRect.fromLTRBR(
        from < to ? from : to,
        mid - 6,
        from < to ? to : from,
        mid + 6,
        const Radius.circular(6),
      ),
      Paint()..color = colour.withValues(alpha: 0.45),
    );
    if (now case final now?) {
      final x = now.clamp(0.0, 1.0) * size.width;
      final marker = RRect.fromLTRBR(
        x - 3,
        0,
        x + 3,
        size.height,
        const Radius.circular(3),
      );
      canvas
        ..drawRRect(
          marker,
          Paint()
            ..color = colour
            ..maskFilter = MaskFilter.blur(
              BlurStyle.normal,
              Shadow.convertRadiusToSigma(12),
            ),
        )
        ..drawRRect(marker, Paint()..color = colour);
    }
  }

  @override
  bool shouldRepaint(_RangePainter oldDelegate) =>
      oldDelegate.heel != heel ||
      oldDelegate.toe != toe ||
      oldDelegate.now != now ||
      oldDelegate.colour != colour ||
      oldDelegate.pedalBoardPalette != pedalBoardPalette;
}

/// A setup popup: the sheet fades and grows from 96 % over 160 ms, and
/// shrinks back over 120 ms, ease-out; with reduced motion it only fades.
class BoardSheetRoute<T> extends PopupRoute<T> {
  /// Creates a [BoardSheetRoute] showing [builder]'s sheet.
  new({required this.builder});

  /// Builds the sheet.
  final WidgetBuilder builder;

  @override
  Color? get barrierColor => navigator!.context.stagePalette.scrim;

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

/// Fades [child] out before the one that replaces it fades in, so their words
/// are never drawn over each other.
class BoardSwap extends StatelessWidget {
  /// Creates a [BoardSwap].
  const new({
    required this.child,
    this.alignment = Alignment.topLeft,
    this.fit = StackFit.loose,
    super.key,
  });

  /// What shows. One with another key replaces it.
  final Widget child;

  /// Where the two sit against each other.
  final Alignment alignment;

  /// How they fill the room they are given.
  final StackFit fit;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 160),
    switchInCurve: const Interval(0.5, 1, curve: Curves.easeOut),
    switchOutCurve: const Interval(0.5, 1, curve: Curves.easeOut),
    layoutBuilder: (current, previous) => Stack(
      alignment: alignment,
      fit: fit,
      children: [...previous, ?current],
    ),
    child: child,
  );
}

/// The setup sheet: 1080 wide and [height] tall whatever step it shows, with
/// a title, a line under it, Cancel at the top right and [child] under them.
/// A new step fades in place; Cancel stays, and so does a [child] of the same
/// kind as the one before.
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

  /// Names the step, so a new one's words fade in.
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
  Widget build(BuildContext context) => Padding(
    // The boards centre the sheet 56 % down the screen.
    padding: EdgeInsets.only(top: MediaQuery.heightOf(context) * 0.12),
    child: Center(
      child: Container(
        key: const Key('board_setup_sheet'),
        width: 1080,
        height: height,
        decoration: BoxDecoration(
          color: context.pedalBoardPalette.sheet,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: context.pedalBoardPalette.sheetEdge,
            width: 2,
          ),
          boxShadow: [
            BoxShadow(
              color: context.pedalBoardPalette.chooserShadow,
              blurRadius: 80,
              offset: const Offset(0, 30),
            ),
          ],
        ),
        padding: const EdgeInsets.fromLTRB(52, 44, 52, 44),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: BoardSwap(
                      child: Column(
                        key: ValueKey(step),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          BoardText(
                            title,
                            key: const Key('board_setup_sheet_title'),
                            size: 44,
                            weight: FontWeight.w700,
                            height: 1.1,
                          ),
                          const SizedBox(height: 8),
                          BoardText(
                            subtitle,
                            size: 26,
                            color: context.stagePalette.muted,
                            maxLines: 2,
                          ),
                        ],
                      ),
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
                        padding: const EdgeInsets.fromLTRB(16, 10, 0, 10),
                        child: BoardText(
                          context.l10n.extCancel,
                          size: 24,
                          weight: FontWeight.w600,
                          color: context.stagePalette.muted,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Expanded(
                child: BoardSwap(
                  fit: StackFit.expand,
                  child: KeyedSubtree(
                    key: ValueKey(child.runtimeType),
                    child: child,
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
