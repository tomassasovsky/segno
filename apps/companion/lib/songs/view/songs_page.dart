import 'package:companion/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

class const SongsPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => const SongsView();
}

class const SongsView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Center(
    child: Semantics(
      header: true,
      child: Text(
        context.l10n.tabSongs,
        style: Theme.of(context).textTheme.headlineSmall,
      ),
    ),
  );
}
