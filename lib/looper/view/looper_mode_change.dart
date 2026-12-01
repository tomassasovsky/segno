import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/model/record_options_view_state.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';

/// The five looper modes, each with the one-liner that makes it choosable.
///
/// One table, called by both the Settings section and the console's Mode face.
/// Two copies would be two chances for the two surfaces to describe the same
/// mode differently — and a picker of five bare names ("Multi", "Band") asks
/// the reader to already know the answer, so the one-liner is not decoration.
Map<LooperMode, ({String label, String sub})> looperModeLabels(
  AppLocalizations l10n,
) => {
  LooperMode.multi: (
    label: l10n.looperModeMultiLabel,
    sub: l10n.looperModeMultiSub,
  ),
  LooperMode.sync: (
    label: l10n.looperModeSyncLabel,
    sub: l10n.looperModeSyncSub,
  ),
  LooperMode.song: (
    label: l10n.looperModeSongLabel,
    sub: l10n.looperModeSongSub,
  ),
  LooperMode.band: (
    label: l10n.looperModeBandLabel,
    sub: l10n.looperModeBandSub,
  ),
  LooperMode.free: (
    label: l10n.looperModeFreeLabel,
    sub: l10n.looperModeFreeSub,
  ),
};

/// Follows the looper mode requests [RecordOptionsCubit.requestLooperMode]
/// answers, under the accepted mode-change contract.
///
/// **The one place a request's answer is acted on.** Playing loops ask
/// **Stop loops and switch** in the pen's dialog (Keep it changes nothing)
/// and, confirmed, ask the cubit again; a refusal is named in a notice. Any
/// surface that switches the mode puts this above itself and asks the
/// cubit, so the surfaces cannot drift.
class LooperModeRequests extends StatelessWidget {
  /// Follows the requests for [child]'s surface.
  const new({required this.child, super.key});

  /// The surface that asks.
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      BlocListener<RecordOptionsCubit, RecordOptionsViewState>(
        listenWhen: (before, after) =>
            after.modeRequest != null &&
            after.modeRequest != before.modeRequest,
        listener: (context, state) => _follow(context, state.modeRequest!),
        child: child,
      );

  static Future<void> _follow(
    BuildContext context,
    LooperModeRequest request,
  ) async {
    switch (request.outcome) {
      case LooperModeOutcome.confirm:
        final record = context.read<RecordOptionsCubit>();
        final confirmed = await showLooperModeStopDialog(
          context,
          next: request.mode,
        );
        if (confirmed && context.mounted) {
          record.requestLooperMode(request.mode, confirmed: true);
        }
      case LooperModeOutcome.refused:
        _showRefusal(context, request.gate);
      case LooperModeOutcome.switched:
        break;
    }
  }
}

/// The pen's "Switch to …?" dialog (Loop mode transitions): 960 x 267 at
/// the pen's scale, Keep it and the filled "Stop loops and switch".
/// Resolves true when the switch was confirmed.
Future<bool> showLooperModeStopDialog(
  BuildContext context, {
  required LooperMode next,
}) async {
  final l10n = context.l10n;
  final surface = context.surface;
  final confirmed = await showDialog<bool>(
    context: context,
    barrierColor: surface.scrim,
    builder: (dialogContext) => Center(
      child: Material(
        color: Colors.transparent,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Container(
            key: const Key('loop_mode_confirm'),
            width: 960,
            height: 267,
            padding: const EdgeInsets.all(41),
            decoration: BoxDecoration(
              color: surface.cardHigh,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: surface.borderStrong),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppText(
                  l10n.modeChangeStopTitle(looperModeLabels(l10n)[next]!.label),
                  style: TextStyle(
                    color: surface.textPrimary,
                    fontSize: 32,
                    height: 1,
                  ),
                ),
                const SizedBox(height: 29),
                AppText(
                  l10n.modeChangeStopBody,
                  style: TextStyle(
                    color: surface.textSecondary,
                    fontSize: 24,
                    height: 1,
                  ),
                ),
                const Spacer(),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    LoopOutlinedButton(
                      key: const Key('loop_mode_confirm_cancel'),
                      width: 125,
                      label: l10n.consoleKeepIt,
                      onTap: () => Navigator.of(dialogContext).pop(false),
                    ),
                    const SizedBox(width: 15),
                    LoopOutlinedButton(
                      key: const Key('loop_mode_confirm_switch'),
                      width: 305,
                      tone: LoopButtonTone.accent,
                      label: l10n.modeChangeStopConfirm,
                      onTap: () => Navigator.of(dialogContext).pop(true),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  return confirmed ?? false;
}

/// The short reason a mode is unavailable right now. `null` when the change
/// is open or only needs the stop confirmation. One wording for both
/// readers: the refusal snackbar here, and the mode cards, which draw it in
/// place of the mode's description while the gate is closed.
String? looperModeRefusal(AppLocalizations l10n, LooperModeGate gate) =>
    switch (gate) {
      LooperModeGate.capturing => l10n.modeChangeBlockedCapturing,
      LooperModeGate.queued => l10n.modeChangeBlockedQueued,
      LooperModeGate.spans => l10n.modeChangeBlockedSpans,
      LooperModeGate.open || LooperModeGate.playing => null,
    };

void _showRefusal(BuildContext context, LooperModeGate gate) =>
    context.read<NoticesCubit>().show(
      Notice(
        id: AppNoticeId.looperMode,
        tone: NoticeTone.warning,
        title: (l10n) => looperModeRefusal(l10n, gate) ?? '',
      ),
    );
