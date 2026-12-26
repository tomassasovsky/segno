import 'package:companion/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

class const BeatPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => const BeatView();
}

class const BeatView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Center(
    child: Semantics(
      header: true,
      child: Text(
        context.l10n.tabBeat,
        style: Theme.of(context).textTheme.headlineSmall,
      ),
    ),
  );
}
