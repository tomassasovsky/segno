import 'dart:async';

import 'package:companion/connect/cubit/connect_cubit.dart';
import 'package:companion/connect/view/code_camera.dart';
import 'package:companion/connect/view/connect_step.dart';
import 'package:companion/connect/view/connect_trouble_text.dart';
import 'package:companion/connect/view/device_name.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Reads the code of a console with the camera.
class const ScanStep({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final connect = context.read<ConnectCubit>();
    final (isBusy, trouble) = context
        .select<ConnectCubit, (bool, ConnectTrouble?)>(
          (connect) => (connect.state.isBusy, connect.state.trouble),
        );
    final wide = context.isWide;
    final words = trouble == null
        ? Semantics(
            // Nobody tapped anything.
            liveRegion: isBusy,
            child: Text(
              isBusy ? l10n.connectConnecting : l10n.connectScanHelp,
              textAlign: wide ? null : TextAlign.center,
              style: context.type.label.copyWith(color: context.colors.sub),
            ),
          )
        : ConnectTroubleText(trouble, isCentered: !wide);
    final instead = CompanionButton(
      label: l10n.connectTypeInstead,
      onPressed: isBusy ? null : () => unawaited(connect.typeInstead()),
    );
    return ConnectStep(
      title: l10n.connectScan,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: scale(14),
        children: [
          Expanded(
            child: CodeCamera(
              isFound: isBusy,
              onCode: (code) => unawaited(
                connect.scanned(code, deviceName: deviceNameOf(context)),
              ),
            ),
          ),
          if (wide)
            Row(
              spacing: scale(16),
              children: [
                Expanded(child: words),
                instead,
              ],
            )
          else ...[
            words,
            Center(child: instead),
          ],
        ],
      ),
    );
  }
}
