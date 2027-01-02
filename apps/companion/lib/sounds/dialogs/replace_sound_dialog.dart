import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Asks whether another sound takes the place of the saved one called [name].
Future<bool> askSoundReplacement(
  BuildContext context, {
  required String name,
}) async =>
    await showCompanionDialog<bool>(
      context: context,
      builder: (_) => _ReplaceSoundDialog(name: name),
    ) ??
    false;

class const _ReplaceSoundDialog({required final String name})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return CompanionDialog(
      title: l10n.soundsReplaceTitle(name),
      actions: [
        CompanionButton(
          label: l10n.cancel,
          ground: CompanionButtonGround.raised,
          onPressed: () => Navigator.pop(context),
        ),
        CompanionButton(
          label: l10n.soundsReplace,
          ground: CompanionButtonGround.ink,
          onPressed: () => Navigator.pop(context, true),
        ),
      ],
      child: Text(
        l10n.soundsReplaceText,
        style: context.type.label.copyWith(color: context.colors.label),
      ),
    );
  }
}
