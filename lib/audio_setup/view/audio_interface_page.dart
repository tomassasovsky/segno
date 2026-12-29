import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/audio_setup/view/audio_interfaces.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/page_transitions.dart';

/// Pushes the Audio interface page (the AudioChoose board) over [context]'s
/// Inputs and outputs page and returns the interface the player chose, or
/// null when they went back. The choice is drafted by the caller, not
/// applied.
Future<AudioInterface?> chooseAudioInterface(BuildContext context) {
  final cubit = context.read<AudioSetupCubit>();
  return Navigator.of(context).push(
    desktopPageRoute<AudioInterface>(
      (_) =>
          BlocProvider.value(value: cubit, child: const AudioInterfacePage()),
      settings: const RouteSettings(name: 'segno/settings/audio/interface'),
    ),
  );
}

/// The interfaces plugged in now and the one pinned before, the one in use
/// tagged, and Use for the one picked. Follows the host's list while open.
class AudioInterfacePage extends StatefulWidget {
  /// Creates an [AudioInterfacePage].
  const new({super.key});

  @override
  State<AudioInterfacePage> createState() => _AudioInterfacePageState();
}

class _AudioInterfacePageState extends State<AudioInterfacePage> {
  /// The row the player picked; null keeps the page's drafted interface.
  AudioInterface? _picked;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<AudioSetupCubit>().state;
    final shown = state.shown;
    final devices = audioInterfacesOf(
      l10n,
      state,
      playbackId: shown.playbackDeviceId,
      captureId: shown.captureDeviceId,
    );
    // In use is what the console runs on: the saved pin, not the draft.
    final inUse = pinnedAudioInterface(
      devices,
      playbackId: state.playbackDeviceId,
      captureId: state.captureDeviceId,
    );
    final drafted = pinnedAudioInterface(
      devices,
      playbackId: shown.playbackDeviceId,
      captureId: shown.captureDeviceId,
    );
    final picked = devices.contains(_picked) ? _picked : drafted;
    final canUse = picked != null && !picked.absent && picked != drafted;

    return SetupFrame(
      title: l10n.audioChooseTitle,
      // Scrolls only on a screen shorter than the console's.
      body: SingleChildScrollView(
        child: SetupBlock(
          key: const Key('audio_choose_block'),
          title: l10n.audioChooseKnown,
          gap: 12,
          children: [
            for (final (index, device) in devices.indexed)
              SetupPickRow(
                key: Key('audio_device_option_$index'),
                label: device.name,
                sub: audioChannelCounts(l10n, device),
                selected: device == picked,
                // Not plugged in: known, but nothing to switch to.
                onTap: device.absent
                    ? null
                    : () => setState(() => _picked = device),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (device == inUse) ...[
                      SetupTag(l10n.audioChooseInUse),
                      const SizedBox(width: 14),
                    ],
                    SetupStatus(
                      label: device.absent
                          ? l10n.audioChooseNotPlugged
                          : l10n.deviceConnected,
                      ok: !device.absent,
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.audioChooseFoot,
                      style: SetupText.help(context).copyWith(fontSize: 21),
                    ),
                  ),
                  const SizedBox(width: 24),
                  SetupMorphButton(
                    key: const Key('audio_choose_use'),
                    anchor: SetupMorphAnchor.end,
                    primary: true,
                    label: l10n.audioChooseUse((picked ?? drafted)?.name ?? ''),
                    onTap: canUse
                        ? () => Navigator.of(context).pop(picked)
                        : null,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
