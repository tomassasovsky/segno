import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/model/record_options_view_state.dart';
import 'package:segno/notices/notices.dart';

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

/// Says a looper mode switch the engine turned down, in a notice that names
/// the mode.
///
/// The Loop mode page shows what blocks a mode in its own panel, so the
/// notice is left for the switch the engine refuses after its gate passed
/// it, and for a clear the engine refuses. Any surface that switches the
/// mode puts this above itself and asks the cubit, so the surfaces cannot
/// drift.
class LooperModeRequests extends StatelessWidget {
  /// Follows the refusals for [child]'s surface.
  const new({required this.child, super.key});

  /// The surface that asks.
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      BlocListener<RecordOptionsCubit, RecordOptionsViewState>(
        listenWhen: (before, after) =>
            after.modeRefusal != null &&
            after.modeRefusal != before.modeRefusal,
        listener: (context, state) {
          final refusal = state.modeRefusal!;
          context.read<NoticesCubit>()
            // The Loop settings page says a refused setting with its length
            // advice; this refusal is about the mode and says so instead.
            ..clear(AppNoticeId.loopSettings)
            ..show(
              Notice(
                id: AppNoticeId.looperMode,
                tone: NoticeTone.warning,
                title: (l10n) =>
                    looperModeRefusal(l10n, refusal.mode, refusal.gate),
              ),
            );
        },
        child: child,
      );
}

/// Why a switch to [mode] was refused, naming the mode. An open or playing
/// [gate] is a refusal the engine gave no reason for.
String looperModeRefusal(
  AppLocalizations l10n,
  LooperMode mode,
  LooperModeGate gate,
) {
  final name = looperModeLabels(l10n)[mode]!.label;
  return switch (gate) {
    LooperModeGate.capturing => l10n.modeChangeBlockedCapturing(name),
    LooperModeGate.queued => l10n.modeChangeBlockedQueued(name),
    LooperModeGate.spans => l10n.modeChangeBlockedSpans(name),
    LooperModeGate.open ||
    LooperModeGate.playing => l10n.modeChangeRefused(name),
  };
}
