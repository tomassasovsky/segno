import 'package:companion/connect/cubit/connect_cubit.dart';
import 'package:companion/connect/view/code_step.dart';
import 'package:companion/connect/view/console_step.dart';
import 'package:companion/connect/view/scan_step.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Finds a console and connects to it.
class const ConnectPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) =>
        ConnectCubit(console: context.read<ConsoleRepository>()),
    child: const ConnectView(),
  );
}

class const ConnectView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<ConnectCubit>().state;
    final isPastList = state.isScanning || state.pairing != null;
    return BlocListener<ConnectCubit, ConnectState>(
      listenWhen: (before, now) => !before.isDone && now.isDone,
      listener: (context, state) {
        if (state.chosen case final console? when !state.isPretend) {
          CompanionToasts.of(context).show(l10n.connectDone(console.name));
        }
      },
      child: _Closing(
        closes: state.isDone && (ModalRoute.isCurrentOf(context) ?? true),
        child: PopScope(
          canPop: !isPastList,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) context.read<ConnectCubit>().back();
          },
          child: state.isScanning
              ? const ScanStep()
              : state.pairing != null
              ? const CodeStep()
              : const ConsoleStep(),
        ),
      ),
    );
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
