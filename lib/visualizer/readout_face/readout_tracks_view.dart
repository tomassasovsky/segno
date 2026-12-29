import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/readout_face/readout_face_parts.dart';

/// How many tracks a pedal bank, and so the Tracks view, holds.
const int kReadoutTracksPerBank = 4;

/// The Tracks view (SEG-237, `Readout views`): the bank's four tracks in a
/// two by two grid, each with its state and where its loop is. The selected
/// one is outlined.
class ReadoutTracksView extends StatelessWidget {
  /// Creates a [ReadoutTracksView].
  const new({required this.readout, super.key});

  /// What the main screen last pushed.
  final PerformanceReadout readout;

  @override
  Widget build(BuildContext context) {
    final bank = readout.activeBank;
    final tracks = [
      for (final track in readout.tracks)
        if (track.channel ~/ kReadoutTracksPerBank == bank) track,
    ];
    final selected = readout.selected?.channel;
    ReadoutTrack? at(int i) => i < tracks.length ? tracks[i] : null;
    return Stack(
      fit: StackFit.expand,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 44, 24, 24),
          child: Column(
            spacing: 16,
            children: [
              for (final row in const [0, 2])
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 16,
                    children: [
                      for (final i in [row, row + 1])
                        Expanded(
                          child: switch (at(i)) {
                            final ReadoutTrack track => _TrackTile(
                              track: track,
                              selected: track.channel == selected,
                            ),
                            null => const SizedBox.shrink(),
                          },
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TrackTile extends StatelessWidget {
  const new({required this.track, required this.selected});

  final ReadoutTrack track;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final look = readoutStateLookOf(
      context.readoutPalette,
      l10n,
      track,
      short: true,
    );
    final hasLoop = track.state != 'empty';
    final length =
        readoutLength(l10n, bars: track.bars, beats: track.beats) ?? '';
    // The edge insets the content, as the board's border-box does.
    return Container(
      key: Key('readout_track_tile_${track.channel}'),
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
      decoration: BoxDecoration(
        color: context.readoutPalette.tile,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: selected
              ? context.stagePalette.ink
              : context.readoutPalette.tileEdge,
          width: selected ? 3 : 2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            spacing: 14,
            children: [
              AppText(
                '${track.channel + 1}',
                style: readoutText(
                  context,
                  30,
                  color: context.readoutPalette.faint,
                  weight: FontWeight.w700,
                ),
              ),
              Expanded(
                child: AppText(
                  readoutTrackName(l10n, track),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: readoutText(
                    context,
                    52,
                    weight: FontWeight.w700,
                    letterSpacing: -0.52,
                  ),
                ),
              ),
            ],
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: AppText(
                  look.word,
                  style: readoutText(
                    context,
                    36,
                    color: look.color,
                    weight: FontWeight.w700,
                    height: 1.2,
                  ),
                ),
              ),
              AppText(
                length,
                style: readoutText(
                  context,
                  26,
                  color: context.stagePalette.muted,
                ),
              ),
            ],
          ),
          if (hasLoop)
            _LoopBar(progress: track.progress, color: look.color)
          else
            const SizedBox(height: 14),
        ],
      ),
    );
  }
}

/// Where a track's loop is: a 14 px bar filled to its position.
class _LoopBar extends StatelessWidget {
  const new({required this.progress, required this.color});

  final double progress;
  final Color color;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(5),
    child: SizedBox(
      height: 14,
      child: ColoredBox(
        color: context.readoutPalette.well,
        child: Align(
          alignment: Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: progress.clamp(0.0, 1.0),
            heightFactor: 1,
            child: ColoredBox(color: color),
          ),
        ),
      ),
    ),
  );
}
