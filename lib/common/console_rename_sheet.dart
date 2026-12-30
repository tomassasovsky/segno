import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/on_screen_keyboard/keyboard_panel.dart';
import 'package:segno/common/on_screen_keyboard/on_screen_keyboard.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// Asks for a new name, starting from [current]; resolves to the trimmed name,
/// or null if it was cancelled.
///
/// The keyboard is built into this sheet, as it is into
/// `showNetworkPasswordSheet`: the console has no input method, so a
/// [TextField] on it cannot be typed into.
///
/// Every console rename comes through here — the stage's
/// `showRenameTrackDialog` included, which the pen draws with this keyboard
/// in `STAGE / track-rename` and which keeps its Material dialog only on
/// desktop, where a physical keyboard makes a full-width sheet dead weight.
///
/// Built for track names, generalised the moment a second thing needed naming.
/// The parameters are exactly what the two callers actually differ on —
/// [title], the [subtitle] that says WHICH thing this is, the announced
/// [fieldLabel], and [allowEmpty].
Future<String?> showConsoleRenameSheet(
  BuildContext context, {
  required String title,
  required String current,
  required String fieldLabel,
  String? subtitle,
  String? hint,
  String? actionLabel,
  bool capsLock = false,
  bool allowEmpty = false,
  Future<String?> Function(String name)? onSave,
}) => showKeyboardPanel<String>(
  context,
  builder: (_) => _ConsoleRenameSheet(
    title: title,
    subtitle: subtitle,
    hint: hint,
    actionLabel: actionLabel,
    capsLock: capsLock,
    current: current,
    fieldLabel: fieldLabel,
    allowEmpty: allowEmpty,
    onSave: onSave,
  ),
);

class _ConsoleRenameSheet extends StatefulWidget {
  const new({
    required this.title,
    required this.subtitle,
    required this.hint,
    required this.actionLabel,
    required this.capsLock,
    required this.current,
    required this.fieldLabel,
    required this.allowEmpty,
    required this.onSave,
  });

  final String title;
  final String? subtitle;
  final String? hint;
  final String? actionLabel;
  final bool capsLock;
  final String current;
  final String fieldLabel;
  final bool allowEmpty;
  final Future<String?> Function(String name)? onSave;

  @override
  State<_ConsoleRenameSheet> createState() => _ConsoleRenameSheetState();
}

class _ConsoleRenameSheetState extends State<_ConsoleRenameSheet> {
  /// The sheet holds its own text — there is no [TextField] to hold it.
  late String _name = widget.current;
  bool _saving = false;
  String? _saveError;

  void _type(String key) {
    if (_saving) return;
    setState(() => _name += key);
  }

  void _clear() {
    if (_saving) return;
    setState(() => _name = '');
  }

  /// Closes this sheet and nothing else: not the page under it once the sheet
  /// is on its way out, nor something opened over it.
  void _close([String? name]) {
    final route = ModalRoute.of(context)! as ModalRoute<String>;
    if (route.isCurrent) {
      Navigator.of(context).pop(name);
    } else if (route.isActive) {
      Navigator.of(context).removeRoute(route, name);
    }
  }

  void _backspace() {
    if (_saving || _name.isEmpty) return;
    setState(() => _name = _name.substring(0, _name.length - 1));
  }

  /// Saves, or refuses when an empty name is not an answer.
  ///
  /// `AUDIO / settings-rename` has no Clear button — only a backspace and Save
  /// — so for a hardware input, emptying the field IS how it is un-named, and
  /// that caller passes [_ConsoleRenameSheet.allowEmpty]. A track is never
  /// nameless: its fallback IS a name, `TracksCubit.rename` drops an empty one
  /// anyway, and a sheet that shut on one would look like it had renamed the
  /// track to nothing.
  Future<void> _submit() async {
    if (_saving) return;
    final trimmed = _name.trim();
    if (trimmed.isEmpty && !widget.allowEmpty) return;
    if (widget.onSave case final save?) {
      setState(() {
        _saving = true;
        _saveError = null;
      });
      final saveFailed = context.l10n.routingNameSaveFailed;
      String? error;
      try {
        error = await save(trimmed);
      } on Object {
        error = saveFailed;
      }
      if (!mounted) return;
      if (error != null) {
        setState(() {
          _saving = false;
          _saveError = error;
        });
        return;
      }
    }
    if (mounted) _close(trimmed);
  }

  /// Physical keys too — for desktop builds, and for a console with a USB
  /// keyboard attached.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      _backspace();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      unawaited(_submit());
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    final character = event.character;
    if (character == null || character.isEmpty) return KeyEventResult.ignored;
    if (character.codeUnitAt(0) < 0x20) return KeyEventResult.ignored;
    _type(character);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final error = _saveError;
    return Focus(
      autofocus: true,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: KeyboardPanel(
        key: const Key('console_rename_sheet'),
        cancelKey: const Key('console_rename_cancel'),
        title: widget.title,
        subtitle: widget.subtitle,
        onCancel: _close,
        field: KeyboardField(
          text: _name,
          label: widget.fieldLabel,
          textKey: const Key('console_rename_field'),
          onClear: _clear,
        ),
        note: error ?? widget.hint,
        noteColor: error == null
            ? context.setupPalette.faint
            : context.setupPalette.red,
        noteKey: error == null ? null : const Key('console_rename_error'),
        // The keys wait while the name is saved; Cancel does not.
        keys: IgnorePointer(
          ignoring: _saving,
          child: AnimatedOpacity(
            opacity: _saving ? 0.4 : 1,
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            child: OnScreenKeyboard(
              layout: OnScreenKeyboardLayout.text,
              capsLock: widget.capsLock,
              doneLabel: widget.actionLabel ?? l10n.save,
              onKey: _type,
              onBackspace: _backspace,
              onDone: () => unawaited(_submit()),
            ),
          ),
        ),
      ),
    );
  }
}
