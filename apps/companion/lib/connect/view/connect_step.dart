import 'package:companion/connect/cubit/connect_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// One step on the way to a console, with its [title] and the way back to the
/// consoles.
class const ConnectStep({
  required final String title,
  required final Widget child,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final wide = context.isWide;
    return Padding(
      padding: wide
          ? EdgeInsets.fromLTRB(scale(24), scale(16), scale(24), scale(20))
          : EdgeInsets.all(scale(12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: scale(14),
        children: [
          Row(
            spacing: scale(8),
            children: [
              CompanionButton.icon(
                icon: CompanionIcons.back,
                label: MaterialLocalizations.of(context).backButtonTooltip,
                onPressed: context.read<ConnectCubit>().back,
              ),
              Expanded(
                child: Semantics(
                  header: true,
                  namesRoute: true,
                  child: Text(title, style: context.type.dialog),
                ),
              ),
            ],
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// A column as wide as a hand, in the middle of the page. It scrolls where
/// there is no room for it.
class const ConnectColumn({
  required final List<Widget> children,
  final EdgeInsets padding = EdgeInsets.zero,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: padding,
      child: SizedBox(
        width: context.scale(432),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: context.scale(16),
          children: children,
        ),
      ),
    ),
  );
}
