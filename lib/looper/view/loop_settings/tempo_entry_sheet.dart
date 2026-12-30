import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/on_screen_keyboard/keyboard_panel.dart';
import 'package:segno/common/on_screen_keyboard/on_screen_keyboard.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/tempo_entry.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/theme/theme.dart';

/// Asks for an exact tempo on the console's numeric keypad (#1653): BPM in
/// [kTempoRange] with up to two decimals. Resolves to the tempo, or null when
/// it was cancelled or nothing was typed.
///
/// The same sheet as `showConsoleRenameSheet`, with the keypad layout of
/// the console's keyboard built in.
Future<double?> showTempoEntrySheet(
  BuildContext context, {
  required double current,
}) => showKeyboardPanel<double>(
  context,
  builder: (_) => _TempoEntrySheet(current: current),
);

class _TempoEntrySheet extends StatefulWidget {
  const new({required this.current});

  final double current;

  @override
  State<_TempoEntrySheet> createState() => _TempoEntrySheetState();
}

class _TempoEntrySheetState extends State<_TempoEntrySheet> {
  String _text = '';

  /// Whether the last Set was outside the range; typing clears it.
  bool _rejected = false;

  void _type(String key) {
    final next = typeTempoKey(_text, key);
    if (next == null) return;
    setState(() {
      _text = next;
      _rejected = false;
    });
  }

  void _backspace() {
    if (_text.isEmpty) return;
    setState(() {
      _text = _text.substring(0, _text.length - 1);
      _rejected = false;
    });
  }

  /// Takes the typed tempo, or says why not and keeps the sheet up. Set on
  /// an empty field leaves the tempo as it is.
  void _submit() {
    if (_text.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    final bpm = parseTempoEntry(_text);
    if (bpm == null) {
      setState(() => _rejected = true);
      return;
    }
    Navigator.of(context).pop(bpm);
  }

  /// Physical keys too: a desktop build, or a console with a USB keyboard.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.backspace) {
      _backspace();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _submit();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    // Not a character here, and not a press of the key the knob is on.
    if (key == LogicalKeyboardKey.space) return KeyEventResult.handled;
    final character = event.character;
    if (character == null || !isTempoKey(character)) {
      return KeyEventResult.ignored;
    }
    _type(character);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (min, max) = kTempoRange;
    final range = l10n.loopTempoEntryRange(
      tempoFigure(min, exact: true),
      tempoFigure(max, exact: true),
    );
    final now = widget.current > 0
        ? l10n.loopTempoEntryNow(tempoFigure(widget.current, exact: true))
        : l10n.loopTempoUnset;
    return Focus(
      autofocus: true,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: KeyboardPanel(
        key: const Key('tempo_entry_sheet'),
        cancelKey: const Key('tempo_entry_cancel'),
        width: KeyboardPanel.padWidth,
        title: l10n.loopTempoEntryTitle,
        onCancel: () => Navigator.of(context).pop(),
        field: KeyboardField(
          text: _text,
          label: l10n.loopTempoEntryField,
          textKey: const Key('tempo_entry_field'),
          refused: _rejected,
          onClear: () => setState(() {
            _text = '';
            _rejected = false;
          }),
        ),
        // What the tempo is now and the range it takes; a refused entry
        // says why in its place.
        note: _rejected
            ? l10n.loopTempoEntryOutOfRange(
                tempoFigure(min, exact: true),
                tempoFigure(max, exact: true),
              )
            : '$now · $range',
        noteColor: _rejected
            ? context.setupPalette.red
            : context.setupPalette.faint,
        noteKey: _rejected ? const Key('tempo_entry_error') : null,
        keys: OnScreenKeyboard(
          layout: OnScreenKeyboardLayout.numeric,
          doneLabel: l10n.loopTempoEntrySet,
          onKey: _type,
          onBackspace: _backspace,
          onDone: _submit,
        ),
      ),
    );
  }
}
