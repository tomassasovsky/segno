import 'package:companion/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

class const TakesPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => const TakesView();
}

class const TakesView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Center(
    child: Semantics(
      header: true,
      child: Text(
        context.l10n.tabTakes,
        style: Theme.of(context).textTheme.headlineSmall,
      ),
    ),
  );
}
