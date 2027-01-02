import 'package:companion/common/titled_row.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/cubit/spot_settings_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// A fade [time] of [unit] as it is written.
String fadeText(AppLocalizations l10n, FadeUnit unit, num time) =>
    switch (unit) {
      FadeUnit.seconds => l10n.moreFadeSeconds(
        (time / 1000).toStringAsFixed(1),
      ),
      FadeUnit.loops when time == .25 => l10n.moreFadePart('¼'),
      FadeUnit.loops when time == .5 => l10n.moreFadePart('½'),
      FadeUnit.loops => l10n.moreFadeLoops(time.round()),
    };

/// How long the track takes to [fade], and what that counts in.
class const SpotFadeTime({required final SpotFade fade, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SpotSettingsCubit>();
    final (:unit, :time, :rest) = fade;
    final last = unit.steps - 1;
    final isWide = context.isWide;
    num timeAt(double value) => unit.at((value * last).round());
    return TitledRow(
      title: l10n.moreFadeTime,
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          spacing: context.scale(20),
          children: [
            Expanded(
              child: LevelSlider(
                // Another unit has other steps, which a finger on the slider
                // did not start with.
                key: ValueKey(unit),
                label: l10n.moreFade,
                text: fadeText(l10n, unit, time),
                textAt: (value) => fadeText(l10n, unit, timeAt(value)),
                value: unit.stepOf(time) / last,
                steps: unit.steps,
                resetValue: unit.stepOf(rest) / last,
                onChanged: (value) => cubit.turnFade(timeAt(value).toDouble()),
                onEnd: cubit.releaseFade,
              ),
            ),
            SizedBox(
              // A phone shares the row between both.
              width: isWide ? null : constraints.maxWidth / 2,
              child: CompanionSegmented<FadeUnit>(
                segments: {
                  FadeUnit.loops: l10n.moreFadeInLoops,
                  FadeUnit.seconds: l10n.moreFadeInSeconds,
                },
                selected: unit,
                onSelected: cubit.setFadeUnit,
                expanded: !isWide,
                even: false,
                onCard: true,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
