import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Whether the two sides of the chosen output play the same.
class const StereoOrMono({super.key}) extends StatelessWidget {
  static const double _top = 8;

  /// The height it takes: what a finger needs, and the ground around it.
  static double heightOf(BuildContext context) => _top + context.scale(52);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mono = context.select<SoundsCubit, bool?>(
      (cubit) => cubit.state.output?.mix.mono,
    );
    if (mono == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: _top),
      child: CompanionSegmented<bool>(
        segments: {false: l10n.soundsStereo, true: l10n.soundsMono},
        selected: mono,
        onSelected: (mono) => context.read<SoundsCubit>().setMono(mono: mono),
        expanded: true,
      ),
    );
  }
}
