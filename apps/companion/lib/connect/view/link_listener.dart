import 'package:companion/connect/cubit/link_cubit.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// Tells the player what the console did not do, over any page. One message
/// takes the place of the other.
class const LinkListener({required final Widget child, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocListener<LinkCubit, LinkState>(
    listenWhen: (before, now) => before.refusal != now.refusal,
    listener: (context, state) =>
        CompanionToasts.of(context)
            .show(_wordsFor(context.l10n, state.refusal!)),
    child: child,
  );
}

String _wordsFor(AppLocalizations l10n, LinkRefusal refusal) {
  if (!refusal.wasOnline) return l10n.connectQuiet;
  return switch (refusal.reason) {
    CommandReason.staleRevision ||
    CommandReason.tooLate => l10n.connectRefusedLate,
    CommandReason.wouldInterrupt => l10n.connectRefusedInterrupt,
    CommandReason.sessionBusy => l10n.connectRefusedBusy,
    CommandReason.locked => l10n.connectRefusedLocked,
    CommandReason.externalClock => l10n.connectRefusedClock,
    CommandReason.notFound => l10n.connectRefusedGone,
    CommandReason.noRoom => l10n.connectRefusedRoom,
    CommandReason.notReady => l10n.connectRefusedNotReady,
    CommandReason.notSaved => l10n.connectRefusedNotSaved,
    CommandReason.invalid ||
    CommandReason.replaced ||
    CommandReason.unsupported ||
    CommandReason.failed => l10n.connectRefusedFailed,
  };
}
