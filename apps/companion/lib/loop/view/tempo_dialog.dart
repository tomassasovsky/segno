import 'dart:async';

import 'package:companion/common/cubit_dialog.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Opens [TempoDialog] over the page, with the page's [TransportCubit]. It goes
/// away when the tempo can no longer be set.
Future<void> showTempoDialog(BuildContext context) =>
    showCubitDialog<TransportCubit, TransportState>(
      context,
      const TempoDialog(),
      staysWhile: (state) => state.tempoLock == null,
    );

/// Types the tempo.
class const TempoDialog({super.key}) extends StatefulWidget {
  @override
  State<TempoDialog> createState() => _TempoDialogState();
}

class _TempoDialogState extends State<TempoDialog> {
  static const int _mostDigits = 6;

  late final TextEditingController _text;

  @override
  void initState() {
    super.initState();
    final text = '${context.read<TransportCubit>().state.tempo ?? ''}';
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
    unawaited(context.read<TransportCubit>().setTempo(bpm));
    Navigator.pop(context);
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
