import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/readout_face/readout_face_parts.dart';

/// How many sections the Song view has room for.
const int kReadoutSongRows = 5;

/// The Song view (SEG-237, `Readout views`): Song mode's sections in track
/// order, the one that sounds filled with its bars left, the one that
/// waits dashed with NEXT, the ones before it faint.
class ReadoutSongView extends StatelessWidget {
  /// Creates a [ReadoutSongView].
  const new({required this.readout, super.key});

  /// What the main screen last pushed.
  final PerformanceReadout readout;

  @override
  Widget build(BuildContext context) {
    final sections = [
      for (final track in readout.tracks)
        if (track.state != 'empty' || track.channel == readout.songNext) track,
    ];
    // Five rows fit: from the one before the section that sounds.
    final now = sections.indexWhere((s) => s.channel == readout.songNow);
    final first = (now - 1).clamp(
      0,
      (sections.length - kReadoutSongRows).clamp(0, sections.length),
    );
    final shown = sections.skip(first).take(kReadoutSongRows);
    return Stack(
      fit: StackFit.expand,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(36, 54, 36, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              for (final section in shown)
                _Section(
                  section: section,
                  now: section.channel == readout.songNow,
                  next: section.channel == readout.songNext,
                  done:
                      readout.songNow >= 0 && section.channel < readout.songNow,
                  barsLeft: readout.songBarsLeft,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const new({
    required this.section,
    required this.now,
    required this.next,
    required this.done,
    required this.barsLeft,
  });

  final ReadoutTrack section;
  final bool now;
  final bool next;
  final bool done;
  final int barsLeft;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final length = readoutLength(
      l10n,
      bars: section.bars,
      beats: section.beats,
    );
    final color = now || next
        ? context.stagePalette.ink
        : done
        ? context.readoutPalette.faint
        : context.stagePalette.muted;
    final tag = now && barsLeft > 0
        ? l10n.readoutSectionBarsLeft(barsLeft)
        : next
        ? l10n.readoutSectionNext
        : null;
    final row = Padding(
      // A border-box: the solid edge insets the row itself, the dashed one
      // is painted, so its row takes the edge's 2 px in its padding.
      padding: EdgeInsets.symmetric(horizontal: next ? 26 : 24),
      child: Row(
        spacing: 20,
        children: [
          Expanded(
            child: AppText(
              readoutTrackName(l10n, section),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: readoutText(
                context,
                40,
                color: color,
                weight: FontWeight.w700,
              ),
            ),
          ),
          if (length != null)
            AppText(
              length,
              style: readoutText(
                context,
                26,
                color: context.stagePalette.muted,
              ),
            ),
          if (tag != null)
            AppText(
              tag,
              style: readoutText(
                context,
                26,
                color: context.readoutPalette.playing,
                weight: FontWeight.w700,
              ),
            ),
        ],
      ),
    );
    final key = Key('readout_song_section_${section.channel}');
    if (next) {
      return SizedBox(
        key: key,
        height: 84,
        child: ReadoutDashedBox(
          color: context.readoutPalette.playing,
          radius: 14,
          child: row,
        ),
      );
    }
    return Container(
      key: key,
      height: 84,
      decoration: BoxDecoration(
        color: now ? context.readoutPalette.sectionNow : null,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: now
              ? context.readoutPalette.playing
              : context.readoutPalette.tileEdge,
          width: now ? 3 : 2,
        ),
      ),
      child: row,
    );
  }
}
