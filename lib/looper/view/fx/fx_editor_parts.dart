import 'dart:math' as math;

import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_labels.dart';
import 'package:segno/looper/view/loop_settings/loop_select.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// Whether [param] is a choice: a few named positions ([FxParamUnit.choice],
/// stepped), which its control offers by name rather than as a slider.
bool fxParamIsChoice(FxParamInfo param) =>
    param.unit == FxParamUnit.choice && param.isStepped;

/// Built-in parameter [index] of [effect] as a control: its localized name,
/// and, for a continuous parameter, an [FxParamControl] with its value in its
/// descriptor's units; for a choice ([fxParamIsChoice]), its named positions
/// to pick from (#1730).
///
/// A choice writes the setting of the position picked, which is where the
/// engine reads every setting of that position, so the parameter does what
/// it did under the slider.
class FxBuiltInParamControl extends StatelessWidget {
  /// Creates an [FxBuiltInParamControl].
  const new({
    required this.effect,
    required this.index,
    required this.width,
    required this.onChanged,
    this.labelKey,
    super.key,
  });

  /// The entry whose parameter this is.
  final BuiltInEffect effect;

  /// The parameter key to name it by instead of its own, as a rack variant
  /// renames one (`FxModuleBuild.labels`), or `null`.
  final String? labelKey;

  /// The parameter's index in [effect]'s type.
  final int index;

  /// How wide the control is drawn.
  final double width;

  /// Reports a new value.
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // A rack variant may show a narrower range than its kind's: the
    // control works in that range and reports the kind's setting.
    final param = fxEntryParam(effect, index);
    final setting = fxEntryShownSetting(effect, index);
    final label = l10n.fxParamKeyName(labelKey ?? param.key);
    if (fxParamIsChoice(param)) {
      final last = param.steps - 1;
      return SizedBox(
        width: width,
        child: _ChoiceParamControl(
          label: label,
          paramKey: param.key,
          choices: [
            for (var k = 0; k <= last; k++)
              l10n.fxParamValueText(param, k / last),
          ],
          selected: param.positionOf(setting),
          onSelected: (k) =>
              onChanged(fxEntryKindSetting(effect, index, k / last)),
        ),
      );
    }
    return FxParamControl(
      label: label,
      value: setting,
      valueText: l10n.fxParamValueText(param, setting),
      defaultValue: param.defaultValue,
      width: width,
      onChanged: (v) => onChanged(fxEntryKindSetting(effect, index, v)),
    );
  }
}

/// One parameter: its name, its value text and the slider.
class FxParamControl extends StatelessWidget {
  /// Creates an [FxParamControl].
  const new({
    required this.label,
    required this.value,
    required this.valueText,
    required this.defaultValue,
    required this.width,
    required this.onChanged,
    super.key,
  });

  /// The parameter's own name.
  final String label;

  /// Its normalized value.
  final double value;

  /// What the row prints beside the name for [value].
  final String valueText;

  /// The normalized value a double tap sets.
  final double defaultValue;

  /// How wide the control is drawn, which differs between the two editors.
  final double width;

  /// Reports a new value.
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ParamTitle(label: label, valueText: valueText),
          const SizedBox(height: 14),
          LoopSlider(
            value: value,
            width: width,
            semanticLabel: label,
            onChanged: onChanged,
            onDoubleTap: () => onChanged(defaultValue),
          ),
        ],
      ),
    );
  }
}

/// A control's name, and its value text beside it when it has one.
class _ParamTitle extends StatelessWidget {
  const new({required this.label, this.valueText});

  final String label;
  final String? valueText;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final valueText = this.valueText;
    return Row(
      children: [
        Expanded(
          child: AppText(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: surface.textPrimary,
              fontSize: 22,
              height: 1,
            ),
          ),
        ),
        if (valueText != null)
          AppText(
            valueText,
            style: TextStyle(
              color: surface.textSecondary,
              fontFamily: SurfaceTheme.monoFont,
              fontSize: 20,
              height: 1,
            ),
          ),
      ],
    );
  }
}

/// A choice parameter: its name over its named positions, across the width
/// its parent gives it.
class _ChoiceParamControl extends StatelessWidget {
  const new({
    required this.label,
    required this.paramKey,
    required this.choices,
    required this.selected,
    required this.onSelected,
  });

  /// The parameter's own name.
  final String label;

  /// The parameter's stable key, which names each position's widget key.
  final String paramKey;

  /// Each position's name, in order.
  final List<String> choices;

  /// The current position.
  final int selected;

  /// Reports the position picked.
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: label,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Named once, by the container: the title is its visible copy.
          ExcludeSemantics(child: _ParamTitle(label: label)),
          const SizedBox(height: 14),
          _ChoicePicker(
            paramKey: paramKey,
            choices: choices,
            selected: selected,
            onSelected: onSelected,
          ),
        ],
      ),
    );
  }
}

/// A choice's named positions, across the width its parent gives them.
///
/// A row of [LoopChoiceButton]s, the way Loop settings shows its choices,
/// while every name fits its button at full size; a [LoopSelect], as the
/// footer's input choice is, when one would have to shrink to fit, as the
/// Guitar Rack Mod's three modes would in a rack pedal's column.
class _ChoicePicker extends StatelessWidget {
  const new({
    required this.paramKey,
    required this.choices,
    required this.selected,
    required this.onSelected,
  });

  /// The parameter's stable key, which names each position's widget key.
  final String paramKey;

  /// Each position's name, in order.
  final List<String> choices;

  /// The current position.
  final int selected;

  /// Reports the position picked.
  final ValueChanged<int> onSelected;

  /// The size the position names are set in.
  static const double fontSize = 22;

  /// The room a [LoopChoiceButton] keeps either side of its label.
  static const double _labelPadding = 24;

  @override
  Widget build(BuildContext context) {
    final positions = [for (var k = 0; k < choices.length; k++) k];
    Key keyOf(int k) => Key('fx_choice_${paramKey}_$k');
    final gap = context.spacing.sm;
    // Measured as the button sets it: its Material's body style.
    final nameStyle =
        (Theme.of(context).textTheme.bodyMedium ?? const TextStyle()).merge(
          const TextStyle(fontSize: fontSize, height: 1),
        );
    final scaler = MediaQuery.textScalerOf(context);
    double nameWidth(String name) {
      final painter = TextPainter(
        text: TextSpan(text: name, style: nameStyle),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    final widest = choices.map(nameWidth).reduce(math.max);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        // LoopChoiceRow's equal buttons, less their label padding.
        final room = (width - gap * (choices.length - 1)) / choices.length;
        return room - _labelPadding >= widest
            ? LoopChoiceRow<int>(
                values: positions,
                labelOf: (k) => choices[k],
                keyOf: keyOf,
                selected: selected,
                onSelected: onSelected,
                width: width,
                height: 64,
                gap: gap,
                fontSize: fontSize,
              )
            : LoopSelect<int>(
                key: Key('fx_choice_$paramKey'),
                value: selected,
                onSelected: onSelected,
                width: width,
                items: [
                  for (final k in positions)
                    LoopSelectItem(key: keyOf(k), value: k, label: choices[k]),
                ],
              );
      },
    );
  }
}

/// One captioned control of the footer, with an optional consequence line.
class FxBlock extends StatelessWidget {
  /// Creates an [FxBlock].
  const new({required this.caption, required this.child, this.hint, super.key});

  /// What the control is called.
  final String caption;

  /// The control.
  final Widget child;

  /// The one line that says what choosing this does.
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Padding(
      padding: const EdgeInsets.only(top: 21),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppText(
            caption,
            style: TextStyle(
              color: surface.textSecondary,
              fontSize: 18,
              height: 1,
            ),
          ),
          const SizedBox(height: 10),
          child,
          if (hint case final hint?) ...[
            const SizedBox(height: 10),
            AppText(
              hint,
              key: const Key('fx_placement_hint'),
              style: TextStyle(
                color: surface.textTertiary,
                fontSize: 18,
                height: 1,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Which of the input's channels an effect takes, picked from the pen's
/// dropdown.
class FxInputChoice extends StatelessWidget {
  /// Creates an [FxInputChoice].
  const new({required this.value, required this.onChanged, super.key});

  /// The input it takes.
  final FxChannelInput value;

  /// Reports the input picked.
  final ValueChanged<FxChannelInput> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    String label(FxChannelInput input) => switch (input) {
      FxChannelInput.stereo => l10n.fxChannelStereo,
      FxChannelInput.left => l10n.fxChannelLeft,
      FxChannelInput.right => l10n.fxChannelRight,
      FxChannelInput.monoSum => l10n.fxChannelMonoSum,
    };
    return LoopSelect<FxChannelInput>(
      key: const Key('fx_input_choice'),
      value: value,
      onSelected: onChanged,
      width: 210,
      items: [
        for (final input in FxChannelInput.values)
          LoopSelectItem(
            key: Key('fx_input_${input.name}'),
            value: input,
            label: label(input),
          ),
      ],
    );
  }
}

/// Whether an effect's output is stereo or mono, as two buttons.
class FxOutputChoice extends StatelessWidget {
  /// Creates an [FxOutputChoice].
  const new({required this.value, required this.onChanged, super.key});

  /// The output it gives.
  final FxChannelOutput value;

  /// Reports the output picked.
  final ValueChanged<FxChannelOutput> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mono = value == FxChannelOutput.mono;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        LoopChoiceButton(
          key: const Key('fx_output_stereo'),
          label: l10n.fxChannelStereo,
          selected: !mono,
          onTap: () => onChanged(FxChannelOutput.stereo),
          width: 109,
          height: 64,
          fontSize: 22,
        ),
        SizedBox(width: context.spacing.sm),
        LoopChoiceButton(
          key: const Key('fx_output_mono'),
          label: l10n.fxChannelMono,
          selected: mono,
          onTap: () => onChanged(FxChannelOutput.mono),
          width: 99,
          height: 64,
          fontSize: 22,
        ),
      ],
    );
  }
}

/// How the balance or pan control reads [placement] (`-1..1`): Centre, or
/// the placement to two decimals.
String fxBalanceText(AppLocalizations l10n, double placement) =>
    placement == 0 ? l10n.fxCentre : placement.toStringAsFixed(2);

/// The balance or pan slider, with its ends named: where an effect's output
/// sits between left and right, its balance on a stereo output and its pan
/// on a mono one ([label]).
class FxBalanceControl extends StatelessWidget {
  /// Creates an [FxBalanceControl].
  const new({
    required this.label,
    required this.value,
    required this.onChanged,
    super.key,
  });

  /// What this control is doing right now: Balance on stereo, Pan on mono.
  final String label;

  /// The placement, `-1` (left) .. `1` (right).
  final double value;

  /// Reports a new placement.
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    return LayoutBuilder(
      builder: (context, constraints) => Padding(
        padding: const EdgeInsets.only(top: 21),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: AppText(
                    label,
                    style: TextStyle(
                      color: surface.textPrimary,
                      fontSize: 22,
                      height: 1,
                    ),
                  ),
                ),
                AppText(
                  fxBalanceText(l10n, value),
                  key: const Key('fx_balance_readout'),
                  style: TextStyle(
                    color: surface.textSecondary,
                    fontFamily: SurfaceTheme.monoFont,
                    fontSize: 20,
                    height: 1,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LoopSlider(
              key: const Key('fx_balance'),
              // Stored `-1..1`, driven `0..1`: the slider is a position on a
              // rail and the control is a placement between two sides.
              value: (value + 1) / 2,
              width: constraints.maxWidth,
              semanticLabel: label,
              onChanged: (fraction) => onChanged(fraction * 2 - 1),
              onDoubleTap: () => onChanged(FxChannels.defaults.placement),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                AppText(
                  l10n.fxLeft,
                  style: TextStyle(color: surface.textTertiary, fontSize: 16),
                ),
                AppText(
                  l10n.fxRight,
                  style: TextStyle(color: surface.textTertiary, fontSize: 16),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
