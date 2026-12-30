import 'package:companion/connect/cubit/connect_cubit.dart';
import 'package:companion/connect/view/code_step.dart';
import 'package:companion/connect/view/console_step.dart';
import 'package:companion/connect/view/link_notice.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Finds a console and connects to it, on a card over the page.
class const ConnectPage({
  /// Whether it says how long the link takes, for the checks on the hardware.
  final bool measures = appFlavor == 'development',
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => ConnectCubit(
      console: context.read<ConsoleRepository>(),
      measures: measures,
    ),
    child: const ConnectView(),
  );
}

class const ConnectView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<ConnectCubit>().state;
    return BlocListener<ConnectCubit, ConnectState>(
      listenWhen: (before, now) => !before.isDone && now.isDone,
      listener: (context, state) {
        if (state.chosen case final console? when !state.isPretend) {
          CompanionToasts.of(context).show(l10n.connectDone(console.name));
        }
      },
      child: _Closing(
        closes: state.isDone && (ModalRoute.isCurrentOf(context) ?? true),
        child: CompanionDialog(
          title: _titleOf(l10n, state),
          closeLabel: l10n.close,
          child: switch (state.pairing) {
            final pairing? => CodeStep(pairing: pairing),
            null => const ConsoleStep(),
          },
        ),
      ),
    );
  }

  static String _titleOf(AppLocalizations l10n, ConnectState state) {
    if (state.pairing != null) return l10n.connectCodeTitle;
    return switch (state.console.link) {
      ConsoleLinkStatus.connecting => switch (state.chosen) {
        final console? => l10n.connectConnectingTo(console.name),
        null => l10n.connectConnecting,
      },
      ConsoleLinkStatus.quiet => l10n.connectQuiet,
      ConsoleLinkStatus.online =>
        state.isPretend ? l10n.connectNotReal : l10n.segnoOn,
      _ => LinkNotice.of(l10n, state.console).title,
    };
  }
}

/// Closes the page it is on when [closes] becomes true. That waits until
/// nothing lies over the page: a pop would close the licences, or the question
/// that is asked, in its place.
class const _Closing({required final bool closes, required final Widget child})
    extends StatefulWidget {
  @override
  State<_Closing> createState() => _ClosingState();
}

class _ClosingState extends State<_Closing> {
  @override
  void didUpdateWidget(_Closing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.closes || oldWidget.closes) return;
    // The navigator takes nothing while it builds.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.pop(context);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
