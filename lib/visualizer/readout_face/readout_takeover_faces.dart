import 'package:looper_repository/looper_repository.dart' show TrackWait;
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/readout_face/readout_face_parts.dart';

/// The countdown that takes the readout over (SEG-237, `Readouts` B): the
/// beats a count-in has left, or the beats until a waiting Song section
/// starts, with the section that sounds and the one that waits over it and
/// the pedal that cancels it under it, or the beats until the selected track
/// starts or stops (SEG-201).
class ReadoutCountdown extends StatelessWidget {
  /// Creates a [ReadoutCountdown].
  const new({required this.readout, super.key});

  /// What the main screen last pushed.
  final PerformanceReadout readout;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final countIn = readout.countInBeatsLeft > 0;
    // The selected track's own start or stop: a section change that is due
    // says more.
    final section = readout.songNext >= 0 && readout.songBeatsLeft > 0;
    final waiting = countIn || section ? null : readout.selected;
    final starts = waiting?.wait == TrackWait.start.name;
    final beats = countIn
        ? readout.countInBeatsLeft
        : section
        ? readout.songBeatsLeft
        : readout.waitBeatsLeft;
    final figure = waiting == null || starts
        ? context.readoutPalette.playing
        : context.stagePalette.ink;
    final head = readoutText(
      context,
      44,
      color: context.stagePalette.muted,
      weight: FontWeight.w700,
    );
    ReadoutTrack? trackAt(int channel) {
      for (final track in readout.tracks) {
        if (track.channel == channel) return track;
      }
      return null;
    }

    final from = trackAt(readout.songNow);
    final to = trackAt(readout.songNext);
    return Column(
      key: const Key('readout_countdown'),
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 8,
      children: [
        if (countIn)
          AppText(l10n.readoutCountIn, style: head)
        else if (waiting != null)
          AppText.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: readoutTrackName(l10n, waiting),
                  style: head.copyWith(color: figure),
                ),
                TextSpan(
                  text: starts
                      ? ' ${l10n.readoutCountdownIn}'
                      : ' ${l10n.readoutCountdownStopsIn}',
                ),
              ],
            ),
            style: head,
          )
        else
          AppText.rich(
            TextSpan(
              children: [
                if (from != null)
                  TextSpan(text: '${readoutTrackName(l10n, from)} → '),
                if (to != null)
                  TextSpan(
                    text: readoutTrackName(l10n, to),
                    style: head.copyWith(color: context.readoutPalette.playing),
                  ),
                TextSpan(text: ' ${l10n.readoutCountdownIn}'),
              ],
            ),
            style: head,
          ),
        AppText(
          '$beats',
          key: const Key('readout_countdown_beats'),
          textHeightBehavior: kReadoutFigureHeight,
          style: readoutText(
            context,
            300,
            color: figure,
            weight: FontWeight.w800,
            height: 0.9,
          ),
        ),
        AppText(
          countIn
              ? l10n.readoutCountInBeats(beats)
              : waiting != null
              ? l10n.readoutCountdownBeats(beats)
              : l10n.readoutCountdownCancel(
                  beats,
                  // Named by its channel, as the Pedals view and the pedal
                  // map name a track switch.
                  l10n.controlTrackSwitchName(readout.songNext + 1),
                ),
          style: readoutText(context, 32, color: context.stagePalette.muted),
        ),
      ],
    );
  }
}

/// The tuner that takes the readout over in Tuner mode (SEG-237,
/// `Readouts` C): the note large with its octave, a line with the marker
/// where the note is, and how far off it is.
class ReadoutTunerFace extends StatelessWidget {
  /// Creates a [ReadoutTunerFace].
  const new({required this.tuner, super.key});

  /// The tuner's reading, or null while it hears no note.
  final ReadoutTuner? tuner;

  /// Cents within which the reading is in tune, as the foot tuner says.
  static const int inTune = 3;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tuner = this.tuner;
    final tuned = tuner != null && tuner.cents.abs() <= inTune;
    final color = tuned
        ? context.readoutPalette.playing
        : context.readoutPalette.overdub;
    final reading = switch (tuner) {
      null => null,
      _ when tuned => l10n.footTunerInTune,
      ReadoutTuner(:final cents) when cents < 0 => l10n.readoutTunerFlat(
        '−${-cents}',
      ),
      ReadoutTuner(:final cents) => l10n.readoutTunerSharp('+$cents'),
    };
    return Column(
      key: const Key('readout_tuner'),
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 24,
      children: [
        AppText.rich(
          TextSpan(
            children: [
              TextSpan(text: tuner?.note ?? '—'),
              if (tuner != null)
                TextSpan(
                  text: '${tuner.octave}',
                  style: readoutText(
                    context,
                    80,
                    color: context.stagePalette.muted,
                    weight: FontWeight.w800,
                    height: 0.9,
                  ),
                ),
            ],
          ),
          style: readoutText(
            context,
            220,
            weight: FontWeight.w800,
            height: 0.9,
          ),
          textHeightBehavior: kReadoutFigureHeight,
        ),
        CustomPaint(
          size: const Size(820, 80),
          painter: _TunerLinePainter(
            cents: tuner?.cents,
            color: color,
            readoutPalette: context.readoutPalette,
          ),
        ),
        SizedBox(
          height: 41,
          child: reading == null
              ? null
              : AppText(
                  reading,
                  style: readoutText(
                    context,
                    34,
                    color: color,
                    weight: FontWeight.w800,
                    height: 1.2,
                  ),
                ),
        ),
      ],
    );
  }
}

/// The tuner's line, as the board draws it in 820 x 80: the line, the
/// green centre, the quarter marks, and the marker at the reading.
class _TunerLinePainter extends CustomPainter {
  const new({
    required this.cents,
    required this.color,
    required this.readoutPalette,
  });

  final ReadoutPalette readoutPalette;

  final int? cents;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    Paint stroke(Color color, double width) => Paint()
      ..color = color
      ..strokeWidth = width;
    canvas
      ..drawLine(
        const Offset(10, 40),
        const Offset(810, 40),
        stroke(readoutPalette.rule, 4),
      )
      ..drawLine(
        const Offset(410, 8),
        const Offset(410, 72),
        stroke(readoutPalette.playing, 6),
      )
      ..drawLine(
        const Offset(210, 24),
        const Offset(210, 56),
        stroke(readoutPalette.tick, 4),
      )
      ..drawLine(
        const Offset(610, 24),
        const Offset(610, 56),
        stroke(readoutPalette.tick, 4),
      );
    final cents = this.cents;
    if (cents == null) return;
    final x = 410 + cents.clamp(-50, 50) / 50 * 400;
    canvas.drawRRect(
      RRect.fromLTRBR(x - 8, 14, x + 8, 66, const Radius.circular(4)),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_TunerLinePainter oldDelegate) =>
      oldDelegate.cents != cents ||
      oldDelegate.color != color ||
      oldDelegate.readoutPalette != readoutPalette;
}
