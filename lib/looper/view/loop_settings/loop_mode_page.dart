import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/looper/view/looper_mode_change.dart';
import 'package:segno/theme/theme.dart';

/// The Loop mode page: the five mode cards with their diagrams (the pen's
/// `mode-choices`, 420 high, under the tabs). A card that the
/// engine refuses right now shows its reason in place of its description;
/// choosing a mode over playing loops asks "Stop loops and switch" in the
/// pen's own dialog (accepted design, Loop mode transitions).
class LoopModePage extends StatefulWidget {
  /// Creates a [LoopModePage].
  const new({super.key});

  @override
  State<LoopModePage> createState() => _LoopModePageState();

  /// What the gate reads off a projection: whether the audio device is open
  /// (with it closed every change applies as posted), the count-in, the
  /// mode and the primary track, and every track's state, queued trigger,
  /// in-flight layer and length. A change in any of them can open or close a
  /// card.
  static int _gateSignature(LooperState state) => Object.hashAll([
    state.transport.deviceRunning,
    state.transport.countingIn,
    state.transport.looperMode,
    state.transport.primaryTrack,
    for (final track in state.tracks) ...[
      track.state,
      track.pendingTrigger,
      track.layerInFlight,
      track.lengthFrames,
    ],
  ]);
}

class _LoopModePageState extends State<LoopModePage> {
  @override
  void initState() {
    super.initState();
    context.read<RecordOptionsCubit>().measureLooperModes();
  }

  @override
  Widget build(BuildContext context) {
    final current = context.select<LooperBloc, LooperMode>(
      (bloc) => bloc.state.transport.looperMode,
    );
    final gates = context
        .select<RecordOptionsCubit, Map<LooperMode, LooperModeGate>>(
          (cubit) => cubit.state.looperModeGates,
        );
    final l10n = context.l10n;
    final primary = context.select<LooperBloc, int>(
      (bloc) => bloc.state.transport.primaryTrack,
    );
    // The cards share the content width (#1590), under the tabs where every
    // Loop settings tab starts (#1672).
    return Positioned(
      left: 0,
      right: 0,
      top: kLoopTabContentTop,
      // The reasons change when a take starts or ends, a queued action lands,
      // a length moves or the mode or the primary track changes, so the
      // gates are measured again on the state the gate reads.
      child: BlocListener<LooperBloc, LooperState>(
        listenWhen: (before, after) =>
            LoopModePage._gateSignature(before) !=
            LoopModePage._gateSignature(after),
        listener: (context, _) =>
            context.read<RecordOptionsCubit>().measureLooperModes(),
        child: LooperModeRequests(
          child: Row(
            children: [
              for (final (i, mode) in LooperMode.values.indexed) ...[
                if (i > 0) const SizedBox(width: 24),
                Expanded(
                  child: _ModeCard(
                    key: Key('loop_mode_${mode.name}'),
                    mode: mode,
                    selected: mode == current,
                    reason: _reason(
                      l10n,
                      mode,
                      mode == current
                          ? LooperModeGate.open
                          : gates[mode] ?? LooperModeGate.open,
                      primary,
                    ),
                    onTap: () {
                      if (mode != current) {
                        context.read<RecordOptionsCubit>().requestLooperMode(
                          mode,
                        );
                      }
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// The card's line under its diagram: its description, or why it cannot
  /// be chosen right now.
  static String _reason(
    AppLocalizations l10n,
    LooperMode mode,
    LooperModeGate gate,
    int primary,
  ) => switch (gate) {
    LooperModeGate.open || LooperModeGate.playing => switch (mode) {
      LooperMode.multi => l10n.loopModeMultiDesc,
      LooperMode.sync => l10n.loopModeSyncDesc,
      LooperMode.song => l10n.loopModeSongDesc,
      LooperMode.band => l10n.loopModeBandDesc,
      LooperMode.free => l10n.loopModeFreeDesc,
    },
    LooperModeGate.capturing ||
    LooperModeGate.queued => looperModeRefusal(l10n, gate)!,
    LooperModeGate.spans => switch (mode) {
      LooperMode.multi => l10n.loopModeReasonEqualLengths,
      _ => l10n.loopModeReasonFollowPrimary(primary < 0 ? 1 : primary + 1),
    },
  };
}

/// One mode card: 330 x 420, the name and a check when selected, the
/// three-track diagram, and the description or reason.
class _ModeCard extends StatelessWidget {
  const new({
    required this.mode,
    required this.selected,
    required this.reason,
    required this.onTap,
    super.key,
  });

  final LooperMode mode;
  final bool selected;
  final String reason;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final name = looperModeLabels(l10n)[mode]!.label;
    return Semantics(
      button: true,
      selected: selected,
      label: name,
      value: reason,
      child: LoopFocusable(
        onActivate: onTap,
        child: Material(
          color: selected ? surface.accentSurface : surface.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(
              color: selected ? surface.accent : surface.borderSubtle,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            canRequestFocus: false,
            onTap: onTap,
            child: SizedBox(
              height: 420,
              child: Stack(
                children: [
                  Positioned(
                    left: 29,
                    top: 29,
                    child: AppText(
                      name,
                      style: TextStyle(
                        color: surface.textPrimary,
                        fontSize: 36,
                        height: 1,
                      ),
                    ),
                  ),
                  if (selected)
                    Positioned(
                      right: 29,
                      top: 37,
                      child: Icon(
                        LucideIcons.check,
                        size: 28,
                        color: surface.textPrimary,
                      ),
                    ),
                  // Centred: the card is the row's share, wider than the
                  // pen's 330.
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 100,
                    child: Center(
                      child: _ModeDiagram(mode: mode, selected: selected),
                    ),
                  ),
                  Positioned(
                    left: 29,
                    top: 268,
                    right: 29,
                    child: AppText(
                      reason,
                      key: Key('loop_mode_${mode.name}_reason'),
                      style: TextStyle(
                        color: surface.textSecondary,
                        fontSize: 24,
                        height: 34 / 24,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The pen's three-track diagram for a mode: each track is a 272 x 32 row of
/// loop blocks, drawn from the pen's own block positions.
class _ModeDiagram extends StatelessWidget {
  const new({required this.mode, required this.selected});

  final LooperMode mode;
  final bool selected;

  /// Each track's blocks as (left, width) in the 272-wide row.
  static const Map<LooperMode, List<List<(double, double)>>> _blocks = {
    LooperMode.multi: [
      [(0, 272)],
      [(0, 272)],
      [(0, 272)],
    ],
    LooperMode.sync: [
      [(0, 60), (71, 60), (141, 60), (212, 60)],
      [(0, 131), (141, 131)],
      [(0, 272)],
    ],
    LooperMode.song: [
      [(0, 82)],
      [(95, 82)],
      [(190, 82)],
    ],
    LooperMode.band: [
      [(0, 272)],
      [(0, 131)],
      [(141, 131)],
    ],
    LooperMode.free: [
      [(0, 101), (114, 101)],
      [(41, 166)],
      [(8, 66), (90, 66), (171, 66)],
    ],
  };

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final fill = selected ? surface.accentAlt : surface.controlStrong;
    final edge = selected ? surface.textPrimary : surface.borderStrong;
    return SizedBox(
      width: 272,
      height: 140,
      child: Stack(
        children: [
          for (final (row, blocks) in _blocks[mode]!.indexed)
            for (final (left, width) in blocks)
              Positioned(
                left: left,
                top: 6 + 48.0 * row,
                child: Container(
                  width: width,
                  height: 32,
                  decoration: BoxDecoration(
                    color: fill,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: edge),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}
