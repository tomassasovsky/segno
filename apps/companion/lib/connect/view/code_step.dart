import 'dart:async';

import 'package:companion/connect/cubit/connect_cubit.dart';
import 'package:companion/connect/view/connect_field.dart';
import 'package:companion/connect/view/connect_trouble_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

const int _codeLength = 6;

/// Asks for the code that the console shows.
class const CodeStep({required final ConsoleToPair pairing, super.key})
    extends StatefulWidget {
  @override
  State<CodeStep> createState() => _CodeStepState();
}

class _CodeStepState extends State<CodeStep> {
  // The code stays here: the app's observer may see a cubit's state.
  final TextEditingController _code = TextEditingController();
  final FocusNode _focus = FocusNode();

  @override
  void dispose() {
    _code.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _send() {
    final code = _code.text;
    if (code.length < _codeLength) return _focus.requestFocus();
    unawaited(
      context.read<ConnectCubit>().pair(
        code: code,
        deviceName: _deviceName(context),
      ),
    );
  }

  /// The next digit replaces the wrong code.
  void _typeAgain() {
    _focus.requestFocus();
    _code.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _code.text.length,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final (isBusy, trouble) = context
        .select<ConnectCubit, (bool, ConnectTrouble?)>(
          (connect) => (connect.state.isBusy, connect.state.trouble),
        );
    return BlocListener<ConnectCubit, ConnectState>(
      listenWhen: (before, now) =>
          before.trouble != now.trouble && now.trouble != null,
      listener: (_, _) => _typeAgain(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: scale(14),
        children: [
          Text(
            l10n.connectCodeText(widget.pairing.name),
            style: context.type.label.copyWith(color: context.colors.sub),
          ),
          SizedBox(
            width: scale(260),
            child: ConnectField(
              controller: _code,
              focusNode: _focus,
              label: l10n.connectCode,
              autofocus: true,
              keyboardType: TextInputType.number,
              autofillHints: const [AutofillHints.oneTimeCode],
              inputFormatters: const [CodeFormatter()],
              style: context.type.page.copyWith(
                letterSpacing: scale(8),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
              onChanged: (code) {
                if (code.length == _codeLength) _send();
              },
              onSubmitted: (_) => _send(),
            ),
          ),
          if (trouble != null) ConnectTroubleText(trouble),
          Wrap(
            spacing: context.spacing.gap,
            runSpacing: context.spacing.gap,
            children: [
              CompanionButton(
                label: isBusy ? l10n.connectConnecting : l10n.connectDo,
                ground: CompanionButtonGround.ink,
                onPressed: isBusy ? null : _send,
              ),
              CompanionButton(
                label: l10n.connectBack,
                ground: CompanionButtonGround.raised,
                onPressed: context.read<ConnectCubit>().back,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Keeps the digits of what is typed or pasted, such as "123 456", and no more
/// of them than a code has.
class const CodeFormatter() extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final digits = newValue.text.replaceAll(RegExp(r'\D'), '');
    if (digits == newValue.text && digits.length <= _codeLength) {
      return newValue;
    }
    final code = digits.length > _codeLength
        ? digits.substring(0, _codeLength)
        : digits;
    return TextEditingValue(
      text: code,
      selection: TextSelection.collapsed(offset: code.length),
    );
  }
}

/// What the console calls this device in its list. The system does not give an
/// app the name its owner gave it.
String _deviceName(BuildContext context) {
  // Where a tablet begins for Android too.
  final isTablet = MediaQuery.sizeOf(context).shortestSide >= 600;
  return defaultTargetPlatform == TargetPlatform.iOS
      ? (isTablet ? 'iPad' : 'iPhone')
      : (isTablet
            ? context.l10n.connectTabletName
            : context.l10n.connectPhoneName);
}
