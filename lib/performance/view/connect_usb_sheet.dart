import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/performance/cubit/recording_destination_cubit.dart';
import 'package:storage_repository/storage_repository.dart';

/// Opens `Connect a USB drive` over [RecordingDestinationCubit]: it closes on
/// its own once a drive that can take the recording is chosen, and a cancel
/// leaves the take on Internal.
Future<void> showConnectUsbSheet(BuildContext context) async {
  final cubit = context.read<RecordingDestinationCubit>()..awaitDrive();
  if (cubit.state.destination is RemovableDestination) return;
  final chosen = await showSystemSheet<bool>(
    context,
    builder: (sheetContext) =>
        BlocListener<RecordingDestinationCubit, RecordingDestinationState>(
          bloc: cubit,
          // Once: the choice's own remaining-time read emits again, and a
          // second pop would close the page under the sheet.
          listenWhen: (previous, current) =>
              previous.destination is! RemovableDestination &&
              current.destination is RemovableDestination,
          listener: (_, _) => Navigator.of(sheetContext).pop(true),
          child: ConnectUsbSheet(onTryAgain: cubit.awaitDrive),
        ),
  );
  if (chosen != true) cubit.stopAwaitingDrive();
}

/// `Connect a USB drive`: shown when USB is chosen with no drive. Its host
/// closes it when a drive arrives; [onTryAgain] looks for one that is
/// already there and leaves the sheet open.
class ConnectUsbSheet extends StatelessWidget {
  /// Creates a [ConnectUsbSheet].
  const new({required this.onTryAgain, super.key});

  /// Looks for a drive again.
  final VoidCallback onTryAgain;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return QuestionSheet(
      key: const Key('connect_usb_sheet'),
      title: l10n.connectUsbTitle,
      body: l10n.connectUsbBody,
      cancelKey: const Key('connect_usb_cancel'),
      answers: [
        SystemButton(
          key: const Key('connect_usb_try_again'),
          label: l10n.connectUsbTryAgain,
          primary: true,
          onPressed: onTryAgain,
        ),
      ],
    );
  }
}
