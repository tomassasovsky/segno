import 'package:companion/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

class const SoundsPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => const SoundsView();
}

class const SoundsView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Center(
    child: Semantics(
      header: true,
      child: Text(
        context.l10n.tabSounds,
        style: Theme.of(context).textTheme.headlineSmall,
      ),
    ),
  );
}
