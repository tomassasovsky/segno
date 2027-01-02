import 'package:companion/l10n/l10n.dart';
import 'package:companion/loop/cubit/loop_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Some settings that belong together, under a [title].
class const LoopCard({
  required final String title,
  required final List<Widget> children,
  super.key,
}) extends StatelessWidget {
  /// What is between two settings.
  static const double between = 18 - LoopField.above;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.card,
        borderRadius: BorderRadius.circular(scale(18)),
      ),
      child: Padding(
        padding: context.isWide
            ? EdgeInsets.all(scale(20)).copyWith(top: scale(18))
            : EdgeInsets.all(scale(16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: scale(between),
          children: [
            Semantics(
              header: true,
              child: Text(
                title,
                style: context.type.dialog.copyWith(fontSize: scale(20)),
              ),
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// One setting: its [title], what sets it, and under it what that does.
class const LoopField({
  required final String title,
  required final List<Widget> children,
  final String? help,

  /// What the chosen track can have of its own here.
  final LoopSetting? setting,
  super.key,
}) extends StatelessWidget {
  /// The room over the title, which the button beside it takes too.
  static const double above = 10;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    return Stack(
      children: [
        Padding(
          padding: EdgeInsets.only(top: scale(above)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: context.spacing.gap,
            children: [
              ExcludeSemantics(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: scale(24)),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    heightFactor: 1,
                    child: Text(
                      title,
                      style: context.type.label.copyWith(
                        fontSize: scale(15),
                        color: colors.sub,
                      ),
                    ),
                  ),
                ),
              ),
              Semantics(
                container: true,
                explicitChildNodes: true,
                label: title,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: context.spacing.gap,
                  children: children,
                ),
              ),
              if (help case final help?)
                Text(
                  help,
                  style: context.type.small.copyWith(color: colors.dim),
                ),
            ],
          ),
        ),
        if (setting case final setting?)
          PositionedDirectional(
            top: 0,
            end: 0,
            child: _UseDefault(setting: setting),
          ),
      ],
    );
  }
}

/// Takes the chosen track's own value away. It is there only when the track
/// has one.
class const _UseDefault({required final LoopSetting setting})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final (channel, hasOwn) = context.select<LoopCubit, (int?, bool)>(
      (cubit) => (
        cubit.state.channel,
        cubit.state.hasOwn(setting, cubit.state.channel),
      ),
    );
    if (channel == null || !hasOwn) return const SizedBox.shrink();
    return CompanionTap(
      onTap: () => context.read<LoopCubit>().useDefault(setting),
      radius: context.spacing.pill,
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(
          context.l10n.loopUseDefault,
          style: context.type.small.copyWith(
            fontWeight: FontWeight.w600,
            color: context.colors.track(channel),
          ),
        ),
      ),
    );
  }
}
