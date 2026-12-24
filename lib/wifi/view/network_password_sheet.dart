import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/on_screen_keyboard/keyboard_panel.dart';
import 'package:segno/common/on_screen_keyboard/on_screen_keyboard.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// WPA2's own floor. Checked here, where it can be corrected, rather than
/// handed to the supplicant and returned seconds later as a generic
/// association failure that names nothing.
const int kWpa2PassphraseMinLength = 8;

/// WPA2's ceiling for a passphrase.
const int kWpa2PassphraseMaxLength = 63;

/// Asks for [ssid]'s password (pen 29/02); resolves to it, or null if
/// cancelled. [error] is the line under the field when the sheet reopens
/// after a refusal (pen 29/04, "Incorrect password. Try again.").
///
/// The console has **one keyboard**, and it is built into this sheet. The
/// app-wide on-screen keyboard host is driven by *field focus*, so a sheet
/// holding a real [TextField] would summon a second keyboard panel under it.
/// The password lives only in this sheet's state: Cancel, Connect and leaving
/// all drop it.
Future<String?> showNetworkPasswordSheet(
  BuildContext context, {
  required String ssid,
  String? error,
}) => showKeyboardPanel<String>(
  context,
  builder: (_) => _PasswordSheet(ssid: ssid, error: error),
);

class _PasswordSheet extends StatefulWidget {
  const new({required this.ssid, this.error});

  final String ssid;
  final String? error;

  @override
  State<_PasswordSheet> createState() => _PasswordSheetState();
}

class _PasswordSheetState extends State<_PasswordSheet> {
  String _password = '';
  bool _visible = false;
  bool _tooShort = false;
  late String? _error = widget.error;

  void _type(String key) {
    if (_password.length + key.length > kWpa2PassphraseMaxLength) return;
    setState(() {
      _password += key;
      _tooShort = false;
      _error = null;
    });
  }

  void _backspace() {
    if (_password.isEmpty) return;
    setState(() {
      _password = _password.substring(0, _password.length - 1);
      _tooShort = false;
    });
  }

  void _submit() {
    if (_password.length < kWpa2PassphraseMinLength) {
      setState(() => _tooShort = true);
      return;
    }
    Navigator.of(context).pop(_password);
  }

  /// Physical keys too — for desktop builds, and for a console with a USB
  /// keyboard attached. The on-screen keys are the console's only guaranteed
  /// input, not its only possible one.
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
      _submit();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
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
    final message = _tooShort
        ? l10n.wifiPassphraseTooShort(kWpa2PassphraseMinLength)
        : _error;
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: KeyboardPanel(
        key: const Key('network_password_sheet'),
        cancelKey: const Key('network_password_cancel'),
        title: l10n.keyboardJoinTitle(widget.ssid),
        onCancel: () => Navigator.of(context).pop(),
        field: Semantics(
          value: l10n.networkPasswordLength(_password.length),
          child: KeyboardField(
            key: const Key('network_password_field'),
            text: _password,
            label: l10n.networkPasswordLabel,
            textKey: const Key('network_password_value'),
            masked: !_visible,
            refused: message != null,
            onReveal: () => setState(() => _visible = !_visible),
          ),
        ),
        note: message ?? l10n.keyboardPasswordHint(kWpa2PassphraseMinLength),
        noteColor: message == null
            ? context.setupPalette.faint
            : context.setupPalette.red,
        noteKey: message == null ? null : const Key('network_password_message'),
        keys: OnScreenKeyboard(
          layout: OnScreenKeyboardLayout.text,
          showNumberRow: true,
          doneLabel: l10n.networkConnect,
          onKey: _type,
          onBackspace: _backspace,
          onDone: _submit,
        ),
      ),
    );
  }
}
