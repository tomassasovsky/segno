import 'package:companion/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

class const ConnectPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => const ConnectView();
}

class const ConnectView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Center(
    child: Semantics(
      header: true,
      child: Text(
        context.l10n.connectTitle,
        style: Theme.of(context).textTheme.headlineSmall,
      ),
    ),
  );
}
