import 'dart:async';

import 'package:companion/app/router/routes.dart';
import 'package:companion/connect/cubit/link_cubit.dart';
import 'package:companion/connect/view/link_notice.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// In place of a page that needs the console, while there is none.
class const LinkOffPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<LinkCubit>().state.console;
    final notice = LinkNotice.of(l10n, state, forPage: true);
    final isFirst = state.link == ConsoleLinkStatus.none;

    void act() {
      final link = context.read<LinkCubit>();
      switch (notice.step) {
        case LinkStep.again:
          unawaited(link.tryAgain());
        // The page for it asks for the code at once.
        case LinkStep.find || LinkStep.pairAgain:
          unawaited(const ConnectRoute().push<void>(context));
      }
    }

    return _LinkPage(
      title: notice.title,
      text: notice.text,
      actions: [
        _LargeButton(label: notice.stepLabel, onPressed: act),
        if (isFirst)
          CompanionButton(
            label: l10n.connectTry,
            onPressed: () => unawaited(context.read<LinkCubit>().tryPretend()),
          ),
      ],
    );
  }
}

/// While the first link opens.
class const LinkConnectingPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final console = context.watch<LinkCubit>().state.console.console;
    final l10n = context.l10n;
    return _LinkPage(
      title: console == null
          ? l10n.connectConnecting
          : l10n.connectConnectingTo(console.name),
      // Its room, so that the title does not jump when the link fails.
      text: '',
      actions: const [],
    );
  }
}

class const _LinkPage({
  required final String title,
  required final String text,
  required final List<Widget> actions,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(scale(26)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: scale(14),
          children: [
            CompanionIcon(
              CompanionIcons.mix,
              size: scale(54),
              color: colors.dim,
              stroke: 1.5,
            ),
            Semantics(
              header: true,
              liveRegion: true,
              child: Text(
                title,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
            if (text.isNotEmpty)
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: scale(508)),
                child: Text(
                  text,
                  textAlign: TextAlign.center,
                  style: context.type.name.copyWith(
                    color: colors.sub,
                    fontWeight: FontWeight.w500,
                    height: 1.5,
                  ),
                ),
              ),
            ...actions,
          ],
        ),
      ),
    );
  }
}

/// The one thing to do on the page.
class const _LargeButton({
  required final String label,
  required final VoidCallback onPressed,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    return CompanionTap(
      onTap: onPressed,
      radius: context.spacing.pill,
      ground: context.colors.ink,
      minSize: Size(scale(118), scale(72)),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: scale(28), vertical: 4),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: context.type.play.copyWith(color: context.colors.onInk),
          ),
        ),
      ),
    );
  }
}
