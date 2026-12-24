import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/theme/theme.dart';

/// What a loop plays at in a foot mode (Speed's `2×`, Transpose's `+2 st`):
/// the value large with its unit small beside it, a few words under it, and
/// the loop's meter in the rest of the column.
class FootReading extends StatelessWidget {
  /// Creates a [FootReading].
  const new({
    required this.channel,
    required this.value,
    required this.note,
    this.unit,
    this.quiet = false,
    super.key,
  });

  /// The loop's channel.
  final int channel;

  /// The value.
  final String value;

  /// Its unit, or null for a value that needs none.
  final String? unit;

  /// The words under it. Empty keeps their line, so the meters of a row
  /// stay level.
  final String note;

  /// Whether the value is not heard now: drawn grey.
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final unit = this.unit;
    final colour = quiet ? context.stagePalette.dim : context.stagePalette.ink;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 10),
        // The unit takes the figure's nudge, so both stand on one line.
        AppTextOptics(
          opticalOffset: kAppTextOpticalOffset,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            spacing: 8,
            children: [
              FootFigure(text: value, size: 88, colour: colour),
              if (unit != null)
                AppText(
                  unit,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w500,
                    color: context.stagePalette.dim,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        FootSoft(note, size: 26, maxLines: 1),
        const SizedBox(height: 22),
        Expanded(child: FootMeter(channel: channel)),
      ],
    );
  }
}
