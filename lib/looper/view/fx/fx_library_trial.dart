import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/fx_labels.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/view/fx/fx_chain_power.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// Whether an effect can be tested at [address] before it is added: a live
/// input always, recorded audio once there is some. An output has no Test.
bool fxCanTest(LooperState rig, FxAddress address) {
  final track = rig.tracks
      .where((track) => track.channel == address.index)
      .firstOrNull;
  return switch (address.stage) {
    FxStage.input => true,
    FxStage.loop =>
      track?.lanes.elementAtOrNull(address.lane ?? 0)?.hasContent ?? false,
    FxStage.track => track?.hasContent ?? false,
    FxStage.allTracks => rig.tracks.any((track) => track.hasContent),
    FxStage.output => false,
  };
}

/// What [choice] is called in the library.
String fxChoiceName(AppLocalizations l10n, FxLibraryChoice choice) =>
    switch (choice) {
      FxRackChoice(:final preset) => preset.name,
      FxSingleChoice(:final type) => l10n.effectTypeLabel(type),
      FxSavedChoice(:final preset) => preset.name,
    };

/// Plays one library choice live without adding it, and stops it again
/// (SEG-217).
class FxTestButton extends StatelessWidget {
  /// Creates an [FxTestButton] for [choice].
  const new({
    required this.choice,
    required this.enabled,
    required this.onTest,
    this.width = 148,
    this.height = 96,
    super.key,
  });

  /// What it plays.
  final FxLibraryChoice choice;

  /// Whether there is room for it. Stopping needs none.
  final bool enabled;

  /// Asks for the choice to play, or for the trial to stop when null.
  final ValueChanged<FxLibraryChoice?> onTest;

  /// The button's width.
  final double width;

  /// The button's height.
  final double height;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final testing = context.select<FxCubit, bool>(
      (cubit) => cubit.state.trying == choice,
    );
    final name = fxChoiceName(l10n, choice);
    return LoopOutlinedButton(
      width: width,
      height: height,
      radius: 8,
      tone: testing ? LoopButtonTone.raised : LoopButtonTone.outlined,
      label: testing ? l10n.fxTestStop : l10n.fxTest,
      semanticLabel: testing
          ? l10n.fxTestStopNamed(name)
          : l10n.fxTestNamed(name),
      onTap: testing
          ? () => onTest(null)
          : enabled
          ? () => onTest(choice)
          : null,
    );
  }
}

/// What is being tested and how to keep it, then why it cannot be heard when
/// it cannot. [idle] stands in its place while nothing is.
class FxTestStatus extends StatelessWidget {
  /// Creates an [FxTestStatus] for tests at [address].
  const new({required this.address, required this.idle, super.key});

  /// Where the test plays.
  final FxAddress address;

  /// What the line says with no test, or null for nothing.
  final String? idle;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final trying = context.select<FxCubit, FxLibraryChoice?>(
      (cubit) => cubit.state.trying,
    );
    final silence = _silence(context);
    final text = trying == null
        ? idle
        : l10n.fxTesting(fxChoiceName(l10n, trying));
    if (text == null) return const SizedBox.shrink();
    return Semantics(
      liveRegion: trying != null,
      child: Row(
        children: [
          ConstrainedBox(
            // A saved sound's name can be any length.
            constraints: const BoxConstraints(maxWidth: 800),
            child: AppText(
              text,
              key: const Key('fx_library_subtitle'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: surface.textSecondary, fontSize: 22),
            ),
          ),
          if (trying != null && silence != null) ...[
            const SizedBox(width: 24),
            Flexible(
              child: AppText(
                silence,
                key: const Key('fx_test_silence'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: surface.warning, fontSize: 22),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Why a test at [address] makes no sound now, or null when it does.
  String? _silence(BuildContext context) {
    final l10n = context.l10n;
    if (!watchFxChainEnabled(context, address)) {
      return l10n.fxTestEffectsOff;
    }
    if (address.stage == FxStage.input) {
      final monitor = context.select<MonitorCubit, InputMonitor>(
        (cubit) => cubit.state.forInput(address.index),
      );
      if (monitor.muted) return l10n.fxMutedInMixer;
      return switch (monitor.mode) {
        MonitorMode.off => l10n.fxTestHearLiveOff,
        MonitorMode.auto => l10n.fxTestHearLiveAuto,
        MonitorMode.on => null,
      };
    }
    final (:playing, :heard) = context
        .select<LooperBloc, ({bool playing, bool heard})>((bloc) {
          final playing = bloc.state.tracks.where(
            (track) =>
                (address.stage == FxStage.allTracks ||
                    track.channel == address.index) &&
                track.hasContent &&
                track.state != TrackState.stopped,
          );
          return (
            playing: playing.isNotEmpty,
            heard: playing.any(
              (track) =>
                  !track.muted &&
                  !(address.stage == FxStage.loop &&
                      (track.lanes.elementAtOrNull(address.lane ?? 0)?.muted ??
                          false)),
            ),
          );
        });
    if (playing) return heard ? null : l10n.fxMutedInMixer;
    return address.stage == FxStage.allTracks
        ? l10n.fxTestTracksStopped
        : l10n.fxTestTrackStopped;
  }
}
