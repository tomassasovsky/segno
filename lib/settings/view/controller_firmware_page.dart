import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/pedal/power_supply_text.dart';
import 'package:segno/settings/view/about_settings_page.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/system/controller_facts.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/theme/theme.dart';

/// Pedal board firmware (the SetupPedalFirmware board): what the console's
/// pedal board runs, and what its USB-C supply negotiated.
///
/// There is nothing to press: the board is brought onto the firmware an
/// image ships by the boot-time flasher, so it updates with Segno.
class ControllerFirmwarePage extends StatefulWidget {
  /// Creates a [ControllerFirmwarePage].
  const new({super.key});

  @override
  State<ControllerFirmwarePage> createState() => _ControllerFirmwarePageState();
}

class _ControllerFirmwarePageState extends State<ControllerFirmwarePage> {
  // Opened from Updates: the flash record is read here, not left to About.
  @override
  void initState() {
    super.initState();
    unawaited(context.read<ConsoleFactsCubit>().load());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final pedal = context.watch<PedalCubit>().state;
    final lastFlashed = context
        .watch<ConsoleFactsCubit>()
        .state
        .facts
        .lastFlashed;
    final facts = ControllerFacts.read(pedal: pedal, lastFlashed: lastFlashed);
    final supply = pedal.powerSupply;
    return SetupFrame(
      title: l10n.setupPedalBoardFirmware,
      body: Align(
        alignment: Alignment.topCenter,
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SetupBlock(
                  key: const Key('controller_installed'),
                  title: l10n.aboutPedalBoardRow,
                  help: l10n.controllerUpdatesWithSegno,
                  gap: 0,
                  children: [
                    SetupFactRow(
                      key: const Key('controller_connection'),
                      label: l10n.aboutConnectionRow,
                      value: controllerConnection(l10n, pedal.status),
                    ),
                    SetupFactRow(
                      key: const Key('controller_firmware'),
                      label: l10n.aboutFirmwareRow,
                      value: facts.firmware ?? l10n.aboutNotReported,
                      sub: facts.source == ControllerFactsSource.lastFlashed
                          ? l10n.aboutLastFlashedCaption
                          : null,
                    ),
                    SetupFactRow(
                      key: const Key('controller_protocol'),
                      label: l10n.aboutWireProtocolRow,
                      value:
                          facts.protocol?.toString() ?? l10n.aboutNotReported,
                      last: true,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: SetupBlock(
                  key: const Key('controller_power'),
                  title: l10n.controllerPowerRow,
                  help: supply == null
                      ? null
                      : powerSupplyCaption(l10n, supply),
                  helpColor: context.setupPalette.amber,
                  gap: 0,
                  children: [
                    SetupFactRow(
                      label: l10n.controllerPowerUsbRow,
                      value: supply == null
                          ? l10n.aboutNotReported
                          : powerSupplyValue(l10n, supply),
                      last: true,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
