import 'dart:async';

import 'package:companion/app/router/routes.dart';
import 'package:companion/connect/cubit/link_cubit.dart';
import 'package:companion/connect/view/link_status.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// Whether the console is on, for a phone. A tap opens the connection.
class const WayToConsole({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final isPretend = context.select<LinkCubit, bool>(
      (link) => link.state.isPretend,
    );
    if (!isPretend) return const LinkStatus();
    // The line above the page says already that it is not a real one. The way
    // to a real one stays here.
    return ConsoleStatus(
      on: false,
      label: context.l10n.connectFind,
      onTap: () => unawaited(const ConnectRoute().push<void>(context)),
    );
  }
}
