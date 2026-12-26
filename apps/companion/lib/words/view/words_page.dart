import 'package:companion/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

class const WordsPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => const WordsView();
}

class const WordsView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Center(
    child: Semantics(
      header: true,
      child: Text(
        context.l10n.tabWords,
        style: Theme.of(context).textTheme.headlineSmall,
      ),
    ),
  );
}
