import 'dart:async';

import 'package:companion/app/router/routes.dart';
import 'package:companion/connect/cubit/link_cubit.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// The link in a few words.
String linkWords(AppLocalizations l10n, LinkState state) =>
    switch (state.console.link) {
      ConsoleLinkStatus.connecting => l10n.connectConnecting,
      ConsoleLinkStatus.quiet => l10n.connectQuiet,
      ConsoleLinkStatus.online when state.isPretend => l10n.connectNotReal,
      ConsoleLinkStatus.online => l10n.segnoOn,
      ConsoleLinkStatus.refused || ConsoleLinkStatus.none => l10n.connectNot,
      ConsoleLinkStatus.searching || ConsoleLinkStatus.lost => l10n.segnoOff,
    };

/// Whether the console is on. A tap opens the connection.
class const LinkStatus({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final state = context.watch<LinkCubit>().state;
    return ConsoleStatus(
      on: state.console.link == ConsoleLinkStatus.online && !state.isPretend,
      label: linkWords(context.l10n, state),
      onTap: () => unawaited(const ConnectRoute().push<void>(context)),
    );
  }
}
