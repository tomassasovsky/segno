import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/readout_face/readout_face_parts.dart';

/// A meter past this much of its length draws amber: close to clipping.
const int kReadoutHotLevel = 84;

/// The Levels view (SEG-237, `Readout views`): each input and output's
/// level and held peak, a clip marked on its meter for 5 s, and under them
/// what clipped last and what to do about it.
class ReadoutLevelsView extends StatelessWidget {
  /// Creates a [ReadoutLevelsView].
  const new({required this.readout, super.key});

  /// What the main screen last pushed.
  final PerformanceReadout readout;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final levels = readout.levels ?? const ReadoutLevels();
    String inputName(int i) => l10n.inputName({i: levels.inputs[i].name}, i);
    String outputName(int i) => l10n.outputName(
      {i: levels.outputs[i].name},
      i,
      channels: levels.outputChannels,
    );
    final clipped = switch (levels.clipped?.split(':')) {
      ['in', final index] when int.parse(index) < levels.inputs.length =>
        l10n.readoutLevelsInputClipped(
          inputName(int.parse(index)),
          levels.clippedAgo,
        ),
      ['out', final index] when int.parse(index) < levels.outputs.length =>
        l10n.readoutLevelsOutputClipped(
          outputName(int.parse(index)),
          levels.clippedAgo,
        ),
      _ => null,
    };
    final heading = readoutText(
      context,
      22,
      weight: FontWeight.w800,
      color: context.readoutPalette.faint,
      letterSpacing: 1.6,
      height: 1.2,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(36, 42, 36, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          AppText(l10n.readoutLevelsInputs, style: heading),
          for (final (i, meter) in levels.inputs.indexed)
            _MeterRow(meter: meter, name: inputName(i)),
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: AppText(l10n.readoutLevelsOutputs, style: heading),
          ),
          for (final (i, meter) in levels.outputs.indexed)
            _MeterRow(meter: meter, name: outputName(i)),
          const Spacer(),
          if (clipped != null)
            AppText(
              clipped,
              key: const Key('readout_levels_clipped'),
              style: readoutText(
                context,
                24,
                color: context.stagePalette.muted,
                height: 1.2,
              ),
            ),
        ],
      ),
    );
  }
}

/// One meter: its name, its bar with the peak mark, and CLIP while a clip
/// is marked.
class _MeterRow extends StatelessWidget {
  const new({required this.meter, required this.name});

  final ReadoutMeter meter;
  final String name;

  @override
  Widget build(BuildContext context) {
    final colour = meter.clip
        ? context.readoutPalette.recording
        : meter.fill > kReadoutHotLevel
        ? context.readoutPalette.overdub
        : context.readoutPalette.playing;
    return Row(
      spacing: 18,
      children: [
        SizedBox(
          width: 200,
          child: AppText(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: readoutText(
              context,
              30,
              weight: FontWeight.w700,
              height: 1.2,
            ),
          ),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              height: 34,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  return Stack(
                    children: [
                      Positioned.fill(
                        child: ColoredBox(
                          color: context.readoutPalette.meterWell,
                        ),
                      ),
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        width: width * meter.fill / 100,
                        child: ColoredBox(color: colour),
                      ),
                      if (meter.peak > 0)
                        Positioned(
                          left: (width * meter.peak / 100).clamp(0, width - 4),
                          top: 0,
                          bottom: 0,
                          width: 4,
                          child: ColoredBox(color: context.stagePalette.ink),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        SizedBox(
          width: 70,
          child: AppText(
            meter.clip ? context.l10n.readoutLevelsClip : '',
            style: readoutText(
              context,
              24,
              weight: FontWeight.w700,
              color: context.readoutPalette.recording,
              height: 1.2,
            ),
          ),
        ),
      ],
    );
  }
}
