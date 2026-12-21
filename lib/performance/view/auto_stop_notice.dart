import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/appliance/cubit/idle_dim_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';

/// Tells the player, when they come back, why a take stopped on its own
/// (#1767, SEG-232 `Performance recording: auto-stop`): nothing was played
/// for the idle period, it reached its longest length, the disk filled, the
/// drive was unplugged. The passing warning waits for the player's next
/// touch, key, encoder, pedal or MIDI message ([IdleDimCubit.activities])
/// and is said in the band then; it is the one message such a take gets. A
/// new take forgets it.
class PerformanceAutoStopNotice extends StatefulWidget {
  /// Creates a [PerformanceAutoStopNotice] around [child].
  const new({required this.child, super.key});

  /// The app.
  final Widget child;

  @override
  State<PerformanceAutoStopNotice> createState() =>
      _PerformanceAutoStopNoticeState();
}

class _PerformanceAutoStopNoticeState extends State<PerformanceAutoStopNotice> {
  StreamSubscription<void>? _back;

  @override
  void dispose() {
    unawaited(_back?.cancel());
    super.dispose();
  }

  void _sayWhenBack(PerformanceStopReason reason) {
    unawaited(_back?.cancel());
    final notices = context.read<NoticesCubit>();
    _back = context.read<IdleDimCubit>().activities.listen((_) {
      unawaited(_back?.cancel());
      _back = null;
      notices.show(
        Notice(
          id: AppNoticeId.performance,
          tone: NoticeTone.warning,
          title: (l10n) => perfStoppedTitle(l10n, reason),
          // The other reasons say themselves what became of the take.
          body:
              reason == PerformanceStopReason.idle ||
                  reason == PerformanceStopReason.lengthLimit
              ? (l10n) => l10n.perfStoppedKept
              : null,
          explains: true,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) =>
      BlocListener<PerformanceRecorderCubit, PerformanceRecorderState>(
        listenWhen: (previous, current) =>
            previous.runtimeType != current.runtimeType,
        listener: (context, state) {
          switch (state) {
            case PerformanceRecorderCompleted(
              result: PerformanceRecordStoppedEarly(:final reason),
              discarded: false,
            ):
              _sayWhenBack(reason);
            case PerformanceRecorderArmed():
              unawaited(_back?.cancel());
              _back = null;
            default:
              break;
          }
        },
        child: widget.child,
      );
}

/// Why a take stopped on its own, as the band says it.
String perfStoppedTitle(AppLocalizations l10n, PerformanceStopReason reason) =>
    switch (reason) {
      PerformanceStopReason.idle => l10n.perfStoppedIdle(
        PerformanceRepository.idleStopAfter.inMinutes,
      ),
      PerformanceStopReason.lengthLimit => l10n.perfStoppedLengthLimit,
      PerformanceStopReason.diskFull => l10n.perfStoppedDiskFull,
      PerformanceStopReason.deviceChanged => l10n.perfStoppedDeviceChange,
      PerformanceStopReason.volumeLost => l10n.perfStoppedVolumeLost,
      PerformanceStopReason.reserveReached => l10n.perfStoppedReserve,
      PerformanceStopReason.slowStorage => l10n.perfStoppedSlowStorage,
    };
