import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/readout_face/readout_face_parts.dart';
import 'package:segno/visualizer/widgets/waveform_view.dart';

/// The Selected track view (SEG-237, `Readout views` A): the selected
/// track's number, crown, name, state and length over its wave, with no
/// tempo strip. The tempo lives on the main screen.
class ReadoutSelectedTrackView extends StatelessWidget {
  /// Creates a [ReadoutSelectedTrackView].
  const new({required this.readout, required this.frame, super.key});

  /// What the main screen last pushed.
  final PerformanceReadout readout;

  /// The selected track's wave and playhead.
  final ValueListenable<WaveformFrame> frame;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final selected = readout.selected;
    final wave = ValueListenableBuilder<WaveformFrame>(
      valueListenable: frame,
      builder: (context, data, _) => WaveformView(
        key: const Key('console_readout_waveform'),
        samples: data.samples,
        progress: data.progress,
        // A recording take draws its target's ruler (#1936).
        bars: selected?.captureCount?.ofBars ?? selected?.bars ?? 0,
        state: readoutMeterStateOf(selected),
        look: selected == null
            ? WaveformLook.readout(context)
            : WaveformLook.readout(context).withColor(
                readoutStateLookOf(
                  context.readoutPalette,
                  l10n,
                  selected,
                ).color,
              ),
        semanticLabel: selected == null
            ? l10n.a11yReadoutNoTrack
            : l10n.a11ySelectedTrackWaveform(data.selectedTrack),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(36, 24, 36, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          SizedBox(height: 64, child: _Header(selected: selected)),
          Expanded(
            child: Center(
              child: SizedBox(height: 440, width: 952, child: wave),
            ),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const new({required this.selected});

  final ReadoutTrack? selected;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final track = selected;
    if (track == null) {
      return Align(
        alignment: Alignment.centerLeft,
        child: AppText(
          l10n.a11yReadoutNoTrack,
          key: const Key('console_readout_noTrack'),
          style: readoutText(context, 50, color: context.readoutPalette.faint),
        ),
      );
    }
    final look = readoutStateLookOf(context.readoutPalette, l10n, track);
    final length = readoutTrackLength(l10n, track);
    return Row(
      spacing: 18,
      children: [
        AppText(
          '${track.channel + 1}',
          key: const Key('console_readout_number'),
          style: readoutText(
            context,
            50,
            color: context.readoutPalette.faint,
            weight: FontWeight.w700,
          ),
        ),
        if (track.primary)
          const ReadoutCrown(key: Key('console_readout_crown')),
        Expanded(
          child: AppText(
            readoutTrackName(l10n, track),
            key: const Key('console_readout_name'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: readoutText(
              context,
              50,
              weight: FontWeight.w700,
              letterSpacing: -0.5,
            ),
          ),
        ),
        AppText(
          look.word,
          key: const Key('console_readout_state'),
          style: readoutText(
            context,
            34,
            color: look.color,
            weight: FontWeight.w700,
          ),
        ),
        if (length != null)
          AppText(
            length,
            key: const Key('console_readout_bars'),
            style: readoutText(context, 34, color: context.stagePalette.muted),
          ),
      ],
    );
  }
}
