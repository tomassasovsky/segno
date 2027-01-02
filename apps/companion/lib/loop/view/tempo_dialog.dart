import 'package:companion/l10n/l10n.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Asks for a tempo, with [tempo] in the field. The future holds null when
/// none was set.
Future<double?> showTempoDialog(BuildContext context, int? tempo) =>
    showCompanionDialog<double>(
      context: context,
      builder: (_) => _TempoDialog(tempo: tempo),
    );

class const _TempoDialog({required final int? tempo}) extends StatefulWidget {
  @override
  State<_TempoDialog> createState() => _TempoDialogState();
}

class _TempoDialogState extends State<_TempoDialog> {
  static const int _mostDigits = 6;

  late final TextEditingController _text;

  @override
  void initState() {
    super.initState();
    final text = '${widget.tempo ?? ''}';
    _text = TextEditingController(text: text)
      ..selection = TextSelection(baseOffset: 0, extentOffset: text.length);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _set() {
    final bpm = double.tryParse(_text.text.trim().replaceFirst(',', '.'));
    if (bpm == null ||
        bpm < TransportState.minTempo ||
        bpm > TransportState.maxTempo) {
      CompanionToasts.of(context).show(context.l10n.loopTempoRange);
      return;
    }
    Navigator.pop(context, bpm);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return CompanionDialog(
      title: l10n.loopTempo,
      actions: [
        CompanionButton(
          label: l10n.cancel,
          ground: CompanionButtonGround.raised,
          onPressed: () => Navigator.pop(context),
        ),
        CompanionButton(
          label: l10n.loopSetTempo,
          ground: CompanionButtonGround.ink,
          onPressed: _set,
        ),
      ],
      child: CompanionField(
        controller: _text,
        label: l10n.loopTempo,
        maxLength: _mostDigits,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onSubmitted: (_) => _set(),
      ),
    );
  }
}
