import 'package:companion/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

class const MixPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => const MixView();
}

class const MixView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Center(
    child: Semantics(
      header: true,
      child: Text(
        context.l10n.tabMix,
        style: Theme.of(context).textTheme.headlineSmall,
      ),
    ),
  );
}
