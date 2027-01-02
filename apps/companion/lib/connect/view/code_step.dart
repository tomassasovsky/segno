import 'dart:async';

import 'package:companion/connect/cubit/connect_cubit.dart';
import 'package:companion/connect/view/connect_step.dart';
import 'package:companion/connect/view/connect_trouble_text.dart';
import 'package:companion/connect/view/device_name.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

const int _codeLength = 6;

/// Asks for the six digits that the console shows.
class const CodeStep({super.key}) extends StatefulWidget {
  @override
  State<CodeStep> createState() => _CodeStepState();
}

class _CodeStepState extends State<CodeStep> {
  // The code stays here: the app's observer may see a cubit's state.
  String _code = '';

  void _type(String digit) {
    final connect = context.read<ConnectCubit>();
    if (connect.state.isBusy) return;
    // The next digit replaces a wrong code.
    final before = _code.length == _codeLength ? '' : _code;
    setState(() => _code = '$before$digit');
    if (_code.length < _codeLength) return;
    unawaited(connect.pair(code: _code, deviceName: deviceNameOf(context)));
  }

  void _delete() {
    if (_code.isEmpty || context.read<ConnectCubit>().state.isBusy) return;
    setState(() => _code = _code.substring(0, _code.length - 1));
  }

  /// A device can have a keyboard of its own.
  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      _delete();
      return KeyEventResult.handled;
    }
    final typed = event.character;
    if (typed == null || !_digit.hasMatch(typed)) return KeyEventResult.ignored;
    _type(typed);
    return KeyEventResult.handled;
  }

  static final RegExp _digit = RegExp(r'^\d$');

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (isBusy, trouble) = context
        .select<ConnectCubit, (bool, ConnectTrouble?)>(
          (connect) => (connect.state.isBusy, connect.state.trouble),
        );
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: ConnectStep(
        title: l10n.connectCodeTitle,
        child: ConnectColumn(
          children: [
            if (trouble == null)
              Semantics(
                // The last digit sends the code.
                liveRegion: isBusy,
                child: Text(
                  isBusy ? l10n.connectConnecting : l10n.connectCodeText,
                  textAlign: TextAlign.center,
                  style: context.type.label.copyWith(color: context.colors.sub),
                ),
              )
            else
              ConnectTroubleText(trouble, isCentered: true),
            _Digits(code: _code),
            _Keypad(onDigit: _type, onDelete: _delete),
          ],
        ),
      ),
    );
  }
}

/// A box for each digit of the [code]. The next one goes where the ring is.
class const _Digits({required final String code}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    return Semantics(
      label: context.l10n.connectCode,
      // One digit after another, not one number.
      value: code.split('').join(' '),
      child: ExcludeSemantics(
        child: Row(
          spacing: scale(8),
          children: [
            for (var at = 0; at < _codeLength; at++) ...[
              // The console shows them as two groups of three.
              if (at == _codeLength ~/ 2) const SizedBox.shrink(),
              Expanded(
                child: Container(
                  height: scale(68),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: colors.card,
                    borderRadius: BorderRadius.circular(
                      context.spacing.tileCorner,
                    ),
                    border: at == code.length
                        ? Border.all(color: colors.ink, width: 2)
                        : null,
                  ),
                  child: at < code.length
                      ? FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            code[at],
                            style: context.type.page.copyWith(
                              fontSize: scale(32),
                            ),
                          ),
                        )
                      : null,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class const _Keypad({
  required final ValueChanged<String> onDigit,
  required final VoidCallback onDelete,
}) extends StatelessWidget {
  static const List<List<String?>> _rows = [
    ['1', '2', '3'],
    ['4', '5', '6'],
    ['7', '8', '9'],
    [null, '0', _delete],
  ];
  static const String _delete = '';

  @override
  Widget build(BuildContext context) {
    final gap = context.scale(8);
    return Column(
      spacing: gap,
      children: [
        for (final row in _rows)
          Row(
            spacing: gap,
            children: [
              for (final key in row)
                Expanded(
                  child: switch (key) {
                    null => const SizedBox.shrink(),
                    _delete => _Key(
                      onTap: onDelete,
                      label: context.l10n.connectDigitDelete,
                      child: CompanionIcon(
                        CompanionIcons.backspace,
                        size: context.scale(26),
                        color: context.colors.ink,
                        stroke: 2,
                      ),
                    ),
                    final digit => _Key(
                      onTap: () => onDigit(digit),
                      child: Text(
                        digit,
                        style: context.type.dialog.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  },
                ),
            ],
          ),
      ],
    );
  }
}

class const _Key({
  required final VoidCallback onTap,
  required final Widget child,
  final String? label,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => CompanionTap(
    onTap: onTap,
    label: label,
    radius: context.spacing.tileCorner,
    ground: context.colors.card,
    minSize: Size(44, context.scale(64)),
    child: Center(heightFactor: 1, child: child),
  );
}
