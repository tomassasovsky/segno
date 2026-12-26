import 'package:companion/connect/cubit/link_cubit.dart';
import 'package:companion/connect/view/link_line.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Says above [child] that the console is not a real one.
class const PretendFrame({
  required final Widget child,

  /// Whether nothing else on the screen says it.
  final bool isShown = true,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final saysIt =
        context.select<LinkCubit, bool>((link) => link.state.isPretend) &&
        isShown;
    return Column(
      children: [
        if (saysIt)
          // Over a page that covers the tabs, no other Material gives its text
          // a style.
          Material(
            type: MaterialType.transparency,
            child: SafeArea(
              bottom: false,
              child: LinkLine(context.l10n.connectNotReal),
            ),
          ),
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: saysIt,
            child: child,
          ),
        ),
      ],
    );
  }
}
