import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_labels.dart';
import 'package:segno/looper/view/loop_settings/loop_select.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// Editor intentions forwarded to the FX owner by stable effect/group ID.
/// Indices remain a rendering detail and never identify a write.
typedef FxEdits = ({
  void Function({required bool enabled}) setChainEnabled,
  void Function(String slotId, {required bool enabled}) setEnabled,
  void Function(String groupId, {required bool enabled}) setGroupEnabled,
  void Function(String slotId, int param, double value) setParam,
  void Function(String groupId, FxChannels channels) setChannels,
  void Function(String groupId, FxPlacement placement) setPlacement,
});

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

/// One row of an effect editor (`fxEditorControls`): a parameter's own
/// control, or, for a time set by note or by time, the two ways to set it.
class FxEntryParamControl extends StatelessWidget {
  /// Creates an [FxEntryParamControl].
  const new({
    required this.effect,
    required this.index,
    required this.labelKey,
    required this.width,
    required this.onParam,
    super.key,
  });

  /// The entry whose parameter this is.
  final BuiltInEffect effect;

  /// The parameter's index in [effect]'s type.
  final int index;

  /// The parameter key the row is named by.
  final String labelKey;

  /// How wide the control is drawn.
  final double width;

  /// Reports a new value of a parameter.
  final void Function(int param, double value) onParam;

  @override
  Widget build(BuildContext context) {
    for (final time in fxNoteTimes(effect.type)) {
      if (time.note == index) {
        return _NoteTimeControl(
          effect: effect,
          time: time,
          label: context.l10n.fxParamKeyName(labelKey),
          width: width,
          onParam: onParam,
        );
      }
    }
    return FxBuiltInParamControl(
      effect: effect,
      index: index,
      labelKey: labelKey,
      width: width,
      onChanged: (value) => onParam(index, value),
    );
  }
}

/// A time set by note or by time (SEG-218): its name, a Note and a Time
/// button, and under them the note list or the time's slider.
///
/// Going to the time takes the length the note has at the live tempo, so the
/// change is not heard. Going back finds the note as it was left.
class _NoteTimeControl extends StatelessWidget {
  const new({
    required this.effect,
    required this.time,
    required this.label,
    required this.width,
    required this.onParam,
  });

  final BuiltInEffect effect;
  final FxNoteTime time;
  final String label;
  final double width;
  final void Function(int param, double value) onParam;

  void _choose(BuildContext context, int way) {
    // A tap on the way it is already set would copy over the time.
    if ((way == 1) == time.onTime(effect)) return;
    if (way == 1) {
      final tempo = context.read<TempoCubit>().state;
      // The time first: each write is heard on its own.
      onParam(
        time.time,
        time.settingOfNote(
          effect,
          bpm: context.read<LooperBloc>().state.loopBpm ?? tempo.bpm,
          tsNum: tempo.tsNum,
          tsDen: tempo.tsDen,
        ),
      );
    }
    onParam(time.choice, way.toDouble());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final params = effect.type.params;
    final FxParamInfo(key: choiceKey) = params[time.choice];
    final onTime = time.onTime(effect);
    final shown = onTime ? time.time : time.note;
    final param = params[shown];
    final value = effect.params[shown];
    final gap = context.spacing.sm;
    return SizedBox(
      width: width,
      child: Semantics(
        container: true,
        label: label,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Named once, by the container: the title is its visible copy.
            ExcludeSemantics(
              child: _ParamTitle(
                label: label,
                valueText: onTime ? l10n.fxParamValueText(param, value) : null,
              ),
            ),
            const SizedBox(height: 14),
            LoopChoiceRow<int>(
              values: const [0, 1],
              labelOf: (k) =>
                  l10n.fxParamValueText(params[time.choice], k.toDouble()),
              keyOf: (k) => Key('fx_choice_${choiceKey}_$k'),
              selected: onTime ? 1 : 0,
              onSelected: (k) => _choose(context, k),
              width: width,
              height: 64,
              gap: gap,
              fontSize: _ChoicePicker.fontSize,
            ),
            SizedBox(height: gap),
            if (onTime)
              // As tall as the list, so the rows below stay where they are.
              SizedBox(
                height: 64,
                child: Center(
                  child: LoopSlider(
                    value: value,
                    width: width,
                    semanticLabel: label,
                    semanticValueBuilder: (v) =>
                        l10n.fxParamValueText(param, v),
                    onChanged: (v) => onParam(shown, v),
                    onDoubleTap: () => onParam(shown, param.defaultValue),
                  ),
                ),
              )
            else
              _ChoicePicker(
                paramKey: param.key,
                choices: [
                  for (var k = 0; k < param.steps; k++)
                    l10n.fxParamValueText(param, k / (param.steps - 1)),
                ],
                selected: param.positionOf(value),
                onSelected: (k) => onParam(shown, k / (param.steps - 1)),
              ),
          ],
        ),
      ),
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

/// The footer both editors share: placement, the channel handling around the
/// instance, its balance, and — for a rack — its own level.
///
/// It reads and writes the whole GROUP. The engine applies channel handling per
/// entry, so a rack's input choice lands on its first module and its output
/// side on its last; [FxChainGroup.channels] and [fxGroupChannelWrites] are the
/// one statement of that rule.
class FxChannelFooter extends StatelessWidget {
  /// Creates an [FxChannelFooter].
  const new({
    required this.group,
    required this.destination,
    required this.onPlacement,
    required this.onChannels,
    super.key,
  });

  /// The rack or single effect being edited.
  final FxChainGroup group;

  /// Where it lives, which decides whether placement is the player's to
  /// choose.
  final FxDestination destination;

  /// Moves the whole group to the other stage.
  final ValueChanged<FxPlacement> onPlacement;

  /// Reports the group's new channel handling.
  final ValueChanged<FxChannels> onChannels;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final channels = group.channels;
    final mono = channels.output == FxChannelOutput.mono;
    final isRack = group.isRack;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Outputs and All tracks omit the switch entirely, because their
        // stage is fixed after their respective mixes and a control that
        // could not move would be a promise the rig cannot keep.
        if (destination.placementIsEditable) ...[
          FxBlock(
            caption: l10n.fxPlacementCaption,
            hint: group.placement == FxPlacement.pre
                ? l10n.fxPlacementPreHint
                : l10n.fxPlacementPostHint,
            child: Row(
              children: [
                LoopChoiceButton(
                  key: const Key('fx_placement_pre'),
                  label: l10n.fxPlacementPre,
                  selected: group.placement == FxPlacement.pre,
                  onTap: () => onPlacement(FxPlacement.pre),
                  width: 76,
                  height: 64,
                  fontSize: 22,
                ),
                SizedBox(width: context.spacing.sm),
                LoopChoiceButton(
                  key: const Key('fx_placement_post'),
                  label: l10n.fxPlacementPost,
                  selected: group.placement == FxPlacement.post,
                  onTap: () => onPlacement(FxPlacement.post),
                  width: 87,
                  height: 64,
                  fontSize: 22,
                ),
              ],
            ),
          ),
          const SizedBox(width: 24),
        ],
        FxBlock(
          caption: isRack ? l10n.fxRackInput : l10n.fxEffectInput,
          child: FxInputChoice(
            value: channels.input,
            onChanged: (input) => onChannels(channels.copyWith(input: input)),
          ),
        ),
        const SizedBox(width: 24),
        FxBlock(
          caption: isRack ? l10n.fxRackOutput : l10n.fxEffectOutput,
          child: FxOutputChoice(
            value: channels.output,
            onChanged: (output) =>
                onChannels(channels.copyWith(output: output)),
          ),
        ),
        const SizedBox(width: 24),
        // Balance on a stereo output, Pan on a mono one — the same control
        // doing two different jobs, so it is named for the job it is doing.
        Expanded(
          child: FxBalanceControl(
            label: mono ? l10n.fxPan : l10n.fxBalance,
            value: channels.placement,
            onChanged: (value) =>
                onChannels(channels.copyWith(placement: value)),
          ),
        ),
        // A rack has its own level after its pedals; a single effect does not,
        // which is the pen's own distinction and not an omission.
        if (isRack) ...[
          const SizedBox(width: 24),
          Padding(
            padding: const EdgeInsets.only(top: 21),
            child: FxParamControl(
              key: const Key('fx_rack_level'),
              label: l10n.fxRackLevel,
              // The Looper X's Master Vol scale: -12 to +12 dB in 0.1 dB
              // steps, unity in the middle. Stored as a gain.
              value: fxRackLevelSetting(channels.level),
              valueText: l10n.fxValueDb(fxRackLevelDb(channels.level)),
              defaultValue: fxRackLevelSetting(FxChannels.defaults.level),
              width: 250,
              onChanged: (setting) => onChannels(
                channels.copyWith(level: fxRackLevelGainAt(setting)),
              ),
            ),
          ),
        ],
      ],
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

/// The edited track's Solo, in the editor's titlebar (pen `Track Solo while
/// editing FX`): the player hears the track on its own while shaping its
/// effects, without leaving the editor.
///
/// The same Solo as the Mixer strip's: a toggle event on the track, read back
/// from the rig, so a Solo set here shows on the Mixer and the other way
/// round. Absent for every destination that is not one recorded track (a live
/// input, All tracks, an output), since only a track has a Solo.
class FxTrackSolo extends StatelessWidget {
  /// Creates an [FxTrackSolo] for [destination].
  const new({required this.destination, super.key});

  /// What the editor is editing.
  final FxDestination destination;

  /// The pen's chip: 49 by 24, 16 pt label.
  static const double width = 49;
  static const double height = 24;

  @override
  Widget build(BuildContext context) {
    if (destination.kind != FxDestinationKind.recordedTrack ||
        destination.isAllTracks) {
      return const SizedBox.shrink();
    }
    final channel = destination.index;
    final soloed = context.select<LooperBloc, bool>((bloc) {
      final tracks = bloc.state.tracks;
      return channel < tracks.length && tracks[channel].solo;
    });
    final l10n = context.l10n;
    final surface = context.surface;
    void toggle() =>
        context.read<LooperBloc>().add(LooperTrackSoloToggled(channel));
    return Semantics(
      button: true,
      selected: soloed,
      label: soloed
          ? l10n.a11yMixerUnsolo(channel + 1)
          : l10n.a11yMixerSolo(channel + 1),
      excludeSemantics: true,
      child: LoopFocusable(
        onActivate: toggle,
        child: Material(
          key: const Key('fx_track_solo'),
          color: soloed ? surface.accent : surface.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(4),
            side: BorderSide(
              color: soloed ? surface.accent : surface.borderStrong,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            canRequestFocus: false,
            onTap: toggle,
            child: SizedBox(
              width: width,
              height: height,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: AppText(
                    l10n.mixerSolo,
                    maxLines: 1,
                    style: TextStyle(
                      fontFamily: SurfaceTheme.displayFont,
                      fontSize: 16,
                      height: 1,
                      color: soloed ? surface.onAccent : surface.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
