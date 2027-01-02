import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/board/spot_look.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// Says that a pedal was copied or reset, with a way back. It goes at the next
/// change, which is the one that an undo would take back.
class const PedalDoneListener({required final Widget child, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocListener<SoundsCubit, SoundsState>(
    listenWhen: (before, now) => now.done != null && before.done != now.done,
    listener: (context, state) {
      final l10n = context.l10n;
      final cubit = context.read<SoundsCubit>();
      final done = state.done!;
      CompanionToasts.of(context).show(
        switch (done) {
          PedalCopied(:final pedal, :final to) => l10n.soundsCopied(
            pedal,
            state.nameOf(to, l10n),
          ),
          PedalReset() => l10n.soundsWasReset,
        },
        action: done.canUndo ? l10n.undo : null,
        onAction: done.canUndo ? cubit.undo : null,
        until: cubit.stream.where((state) => state.done != done),
      );
    },
    child: child,
  );
}
