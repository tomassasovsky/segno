import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/interface_inputs_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Turns [input]'s 48 V switch [phantomSwitch] on or off. Off happens at
/// once; on asks first (the SetupPhantom sheet), naming every input the
/// switch powers, and writes only if [canChange] still holds and the switch
/// still powers the same inputs when the answer comes.
Future<void> setPhantomPower(
  BuildContext context, {
  required int input,
  required int phantomSwitch,
  required PhantomSwitch phantom,
  required bool on,
  required bool Function() canChange,
}) async {
  final cubit = context.read<InterfaceInputsCubit>();
  if (!on) {
    cubit.setPhantomPower(phantomSwitch, on: false);
    return;
  }
  final confirmed = await showSetupSheet<bool>(
    context,
    builder: (_) => PhantomSheet(phantom: phantom),
  );
  if (!(confirmed ?? false) || cubit.isClosed || !canChange()) return;
  // The switch the sheet named must still be the one that powers this
  // input.
  final now = cubit.state.inputs;
  final still = now.phantomFor(input);
  if (now.inputAt(input).phantomSwitch != phantomSwitch ||
      still == null ||
      still.firstInput != phantom.firstInput ||
      still.lastInput != phantom.lastInput) {
    return;
  }
  cubit.setPhantomPower(phantomSwitch, on: true);
}

/// "Turn on 48 V phantom power?": which inputs it reaches, what it is for,
/// and when to plug. Pops true for Turn on 48 V, false for Cancel, where
/// the encoder starts.
class PhantomSheet extends StatelessWidget {
  /// Creates a [PhantomSheet].
  const new({required this.phantom, super.key});

  /// The switch the question is about.
  final PhantomSwitch phantom;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupSheet(
      key: const Key('phantom_sheet'),
      title: l10n.routingPhantomTitle,
      actions: [
        SetupButton(
          key: const Key('phantom_cancel'),
          label: l10n.cancel,
          autofocus: true,
          onTap: () => Navigator.of(context).pop(false),
        ),
        SetupButton(
          key: const Key('phantom_confirm'),
          label: l10n.routingPhantomConfirm,
          primary: true,
          onTap: () => Navigator.of(context).pop(true),
        ),
      ],
      children: [
        Text(
          phantom.firstInput == phantom.lastInput
              ? l10n.setupPhantomBodyOne(phantom.firstInput + 1)
              : l10n.setupPhantomBodyRange(
                  phantom.firstInput + 1,
                  phantom.lastInput + 1,
                ),
          style: TextStyle(
            fontSize: 28,
            color: context.setupPalette.ink,
            height: 1.4,
          ),
        ),
        Text(
          l10n.setupPhantomNote,
          style: TextStyle(
            fontSize: 24,
            color: context.setupPalette.muted,
            height: 1.2,
          ),
        ),
      ],
    );
  }
}
