import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fade_durations_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

/// The unit Fade times are in, for a widget that shows one; it rebuilds when
/// the unit changes.
FadeUnit watchFadeUnit(BuildContext context) =>
    context.select<FadeDurationsCubit, FadeUnit>(
      (cubit) => (cubit.state ?? FadeDurations.defaults).unit,
    );

/// What Fade times count in, by name.
String fadeUnitLabel(AppLocalizations l10n, FadeUnit unit) => switch (unit) {
  FadeUnit.loops => l10n.fadeUnitLoops,
  FadeUnit.seconds => l10n.fadeUnitSeconds,
};

/// A Fade time as it reads: loop passes as Speed's numbers do (`0.5×`), or
/// seconds (`4.0 s`).
String fadeTimeLabel(AppLocalizations l10n, FadeUnit unit, num time) =>
    switch (unit) {
      FadeUnit.loops => fadePassesLabel(time),
      FadeUnit.seconds => l10n.footFadeSecondsSpaced(
        (time / 1000).toStringAsFixed(1),
      ),
    };

/// Loop passes: `0.25×`, `0.5×`, `1×` to `8×`.
String fadePassesLabel(num passes) =>
    '${passes % 1 == 0 ? passes.toInt() : passes}×';
