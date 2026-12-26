import 'package:companion/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

class const EditPage({required final String takeId, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => const EditView();
}

class const EditView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Center(
    child: Semantics(
      header: true,
      child: Text(
        context.l10n.editTitle,
        style: Theme.of(context).textTheme.headlineSmall,
      ),
    ),
  );
}
