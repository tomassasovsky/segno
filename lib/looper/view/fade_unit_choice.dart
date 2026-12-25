import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fade_durations_cubit.dart';
import 'package:segno/looper/view/fade_time_label.dart';
import 'package:segno/looper/view/sound/sound_kit.dart';
import 'package:settings_repository/settings_repository.dart' show FadeUnit;

/// What Fade times count in, Loops or Seconds, for every track (SEG-192).
class FadeUnitChoice extends StatelessWidget {
  /// Creates a [FadeUnitChoice].
  const new({
    required this.unit,
    this.height = 44,
    this.fontSize = 19,
    this.padding = 12,
    super.key,
  });

  /// The unit in use.
  final FadeUnit unit;

  /// Each option's height.
  final double height;

  /// The words' size.
  final double fontSize;

  /// Each option's side padding.
  final double padding;

  @override
  Widget build(BuildContext context) => StageSegmented<FadeUnit>(
    options: [
      for (final unit in FadeUnit.values)
        (unit, fadeUnitLabel(context.l10n, unit)),
    ],
    value: unit,
    onChanged: context.read<FadeDurationsCubit>().setUnit,
    height: height,
    fontSize: fontSize,
    padding: padding,
    minWidth: 96,
  );
}
