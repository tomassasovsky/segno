import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/readout_face/readout_face_parts.dart';

/// The colour [tone] is drawn in: the stage's mode chip colour, and ink for
/// the Tracks mode, which has none.
Color readoutModeColour(
  StagePalette stage,
  ReadoutPalette readout,
  ReadoutModeTone tone,
) => switch (tone) {
  ReadoutModeTone.tracks => stage.ink,
  ReadoutModeTone.fx => readout.modeFx,
  ReadoutModeTone.custom => readout.modeCustom,
  ReadoutModeTone.mixer => readout.modeMixer,
  ReadoutModeTone.tool => readout.modeTool,
};

/// The Pedals view (SEG-237, `Readout views`): the foot mode's name, what
/// its pedals do, and each pedal laid out like the console from Undo
/// rightwards, Clear and Bank over Undo and Mode. Rec/Play and Stop keep
/// their jobs, so they are left out.
class ReadoutPedalsView extends StatelessWidget {
  /// Creates a [ReadoutPedalsView].
  const new({required this.readout, super.key});

  /// What the main screen last pushed.
  final PerformanceReadout readout;

  @override
  Widget build(BuildContext context) {
    final pedals = readout.pedals;
    if (pedals == null) return const SizedBox.shrink();
    ReadoutPedal? pedal(String button) {
      for (final pedal in pedals.pedals) {
        if (pedal.button == button) return pedal;
      }
      return null;
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 36, 24, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 18,
        children: [
          AppText(
            pedals.title,
            key: const Key('readout_pedals_title'),
            style: readoutText(
              context,
              56,
              weight: FontWeight.w700,
              color: readoutModeColour(
                context.stagePalette,
                context.readoutPalette,
                pedals.tone,
              ),
              height: 1.2,
            ),
          ),
          AppText(
            pedals.help,
            style: readoutText(
              context,
              28,
              color: context.stagePalette.muted,
              height: 1.2,
            ),
          ),
          const Spacer(),
          for (final row in const [
            ['clear', 'bank', null, null, null, null],
            ['undo', 'mode', 'track1', 'track2', 'track3', 'track4'],
          ])
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  for (final button in row)
                    Expanded(
                      child: switch (button == null ? null : pedal(button)) {
                        final ReadoutPedal pedal => _PedalCard(
                          pedal: pedal,
                          modeColour: readoutModeColour(
                            context.stagePalette,
                            context.readoutPalette,
                            pedals.tone,
                          ),
                        ),
                        null => const SizedBox.shrink(),
                      },
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// One pedal on the Pedals view: its name over its job, the way out in the
/// mode's colour, a pedal with no job faded.
class _PedalCard extends StatelessWidget {
  const new({required this.pedal, required this.modeColour});

  final ReadoutPedal pedal;

  /// The foot mode's colour, for the way out.
  final Color modeColour;

  @override
  Widget build(BuildContext context) {
    final colour = pedal.exit ? modeColour : null;
    return Opacity(
      opacity: pedal.job.isEmpty ? 0.35 : 1,
      child: Container(
        key: Key('readout_pedal_${pedal.button}'),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: colour ?? context.stagePalette.edge,
            width: 2,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            AppText(
              pedal.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: readoutText(
                context,
                22,
                color: context.stagePalette.muted,
                height: 1.2,
              ),
            ),
            _WholeWords(
              text: pedal.job.isEmpty ? '—' : pedal.job,
              style: readoutText(
                context,
                32,
                weight: FontWeight.w700,
                color: colour ?? context.stagePalette.ink,
                height: 1.1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// [text] on at most two lines, wrapped only between words: when it does
/// not fit, the whole text is set smaller until it does, so a word never
/// breaks and the end of a track's name is not dropped.
class _WholeWords extends StatelessWidget {
  const new({required this.text, required this.style});

  final String text;
  final TextStyle style;

  /// The smallest size it is set in; past it the text ends in an ellipsis.
  static const double _smallest = 16;

  bool _fits(TextStyle style, TextScaler scaler) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 2,
    )..layout();
    // Read before the text is wrapped: a word that has to break counts only
    // its pieces after.
    final longestWord = painter.minIntrinsicWidth;
    painter.layout(maxWidth: _room);
    final fits = !painter.didExceedMaxLines && longestWord <= _room;
    painter.dispose();
    return fits;
  }

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    var fitted = style;
    while (fitted.fontSize! > _smallest && !_fits(fitted, scaler)) {
      fitted = fitted.copyWith(fontSize: fitted.fontSize! - 1);
    }
    return AppText(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: fitted,
    );
  }

  /// The room inside a pedal on the board: six pedals 12 apart across the
  /// view's 976, less each one's padding and edge.
  static const double _room = (976 - 5 * 12) / 6 - 2 * 16 - 2 * 2;
}

/// What a foot mode change shows for 2 s (SEG-237, `Readouts` D): the
/// mode's name in its colour and, laid out like the console, only the
/// pedals that do something other than in Tracks mode. Rec/Play and Stop
/// hold their places.
class ReadoutFootModeFace extends StatelessWidget {
  /// Creates a [ReadoutFootModeFace].
  const new({required this.pedals, super.key});

  /// The mode's pedals.
  final ReadoutPedals? pedals;

  @override
  Widget build(BuildContext context) {
    final pedals = this.pedals;
    if (pedals == null) return const SizedBox.shrink();
    ReadoutPedal? changed(String? button) {
      for (final pedal in pedals.pedals) {
        if (pedal.button == button) return pedal.differs ? pedal : null;
      }
      return null;
    }

    return Padding(
      key: const Key('readout_foot_mode'),
      padding: const EdgeInsets.all(36),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 22,
        children: [
          AppText(
            pedals.title,
            style: readoutText(
              context,
              56,
              weight: FontWeight.w800,
              color: readoutModeColour(
                context.stagePalette,
                context.readoutPalette,
                pedals.tone,
              ),
              letterSpacing: 1,
              height: 1.2,
            ),
          ),
          _ChangedRow(
            buttons: const [null, null, 'clear', 'bank'],
            height: 74,
            modeColour: readoutModeColour(
              context.stagePalette,
              context.readoutPalette,
              pedals.tone,
            ),
            pedalOf: changed,
          ),
          // The front eight are one grid of two rows 12 apart.
          Column(
            spacing: 12,
            children: [
              for (final row in const [
                [null, null, 'undo', 'mode'],
                ['track1', 'track2', 'track3', 'track4'],
              ])
                _ChangedRow(
                  buttons: row,
                  height: 110,
                  modeColour: readoutModeColour(
                    context.stagePalette,
                    context.readoutPalette,
                    pedals.tone,
                  ),
                  pedalOf: changed,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A row of four pedal places on the foot mode take-over; a place whose
/// pedal is null stays empty.
class _ChangedRow extends StatelessWidget {
  const new({
    required this.buttons,
    required this.height,
    required this.modeColour,
    required this.pedalOf,
  });

  final List<String?> buttons;
  final double height;

  /// The foot mode's colour, for the way out.
  final Color modeColour;
  final ReadoutPedal? Function(String? button) pedalOf;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        for (final button in buttons)
          Expanded(
            child: switch (pedalOf(button)) {
              final ReadoutPedal pedal => _ChangedPedal(
                pedal: pedal,
                rear: height < 110,
                modeColour: modeColour,
              ),
              null => const SizedBox.shrink(),
            },
          ),
      ],
    ),
  );
}

/// One pedal on the foot mode take-over: its name over its job.
class _ChangedPedal extends StatelessWidget {
  const new({
    required this.pedal,
    required this.rear,
    required this.modeColour,
  });

  final ReadoutPedal pedal;

  /// The foot mode's colour, for the way out.
  final Color modeColour;

  /// Whether it is one of the rear pair, drawn lower.
  final bool rear;

  @override
  Widget build(BuildContext context) {
    final colour = pedal.exit ? modeColour : null;
    return Container(
      key: Key('readout_changed_${pedal.button}'),
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: rear ? 8 : 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colour ?? context.stagePalette.edge,
          width: 2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          AppText(
            pedal.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: readoutText(
              context,
              18,
              color: context.readoutPalette.muted,
              height: 1.2,
            ),
          ),
          // One line, as drawn: a long job shrinks to fit the pedal
          // rather than lose its end.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: AppText(
              pedal.job.isEmpty ? '—' : pedal.job,
              maxLines: 1,
              style: readoutText(
                context,
                rear ? 26 : 30,
                weight: FontWeight.w700,
                color: colour ?? context.stagePalette.ink,
                height: 1.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
