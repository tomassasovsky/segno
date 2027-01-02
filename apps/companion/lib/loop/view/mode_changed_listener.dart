import 'package:companion/l10n/l10n.dart';
import 'package:companion/loop/cubit/loop_cubit.dart';
import 'package:companion/loop/view/loop_mode_text.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// Says that the loop mode was switched, with a way back where it cleared
/// tracks. It goes at the next change, which is the one that an undo would
/// take back.
class const ModeChangedListener({required final Widget child, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocListener<LoopCubit, LoopState>(
    listenWhen: (before, now) =>
        now.changed != null && before.changed != now.changed,
    listener: (context, state) {
      final l10n = context.l10n;
      final cubit = context.read<LoopCubit>();
      final changed = state.changed!;
      final ModeChanged(:mode, :stopped, :cleared, :canUndo) = changed;
      final name = l10n.nameOfMode(mode);
      final hasUndo = cleared.isNotEmpty && canUndo;
      CompanionToasts.of(context).show(
        switch (cleared.length) {
          0 when stopped => l10n.loopModeSwitchedStopped(name),
          0 => l10n.loopModeSwitched(name),
          final count => l10n.loopModeSwitchedCleared(
            count,
            name,
            l10n.listOf(cleared),
          ),
        },
        action: hasUndo ? l10n.undo : null,
        onAction: hasUndo ? cubit.undo : null,
        until: cubit.stream.where((state) => state.changed != changed),
      );
    },
    child: child,
  );
}
