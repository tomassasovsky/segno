import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:segno/common/still_picture.dart';
import 'package:segno/looper/view/sound/board/board_layout.dart';
import 'package:segno/looper/view/sound/board/board_motion.dart';
import 'package:segno/theme/sound_board_palette.dart';

const double _corner = 26;

/// The decks of a board that are there or on their way, without their rails.
class BoardDecks extends StatelessWidget {
  /// Creates [BoardDecks] where [motion] has them.
  const new({required this.motion, super.key});

  /// What slides them in and out.
  final BoardMotion motion;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      for (final deck in BoardDeck.values) _Deck(deck: deck, motion: motion),
    ],
  );
}

class _Deck extends StatelessWidget {
  const new({required this.deck, required this.motion});

  /// How far its shadow reaches.
  static const double _around = 70;

  final BoardDeck deck;
  final BoardMotion motion;

  @override
  Widget build(BuildContext context) {
    final palette = context.soundBoardPalette;
    return AnimatedBuilder(
      animation: motion,
      builder: (context, child) {
        final shown = motion.deckShown(deck);
        return shown == 0
            ? const SizedBox.shrink()
            : Positioned.fromRect(
                rect: motion.deckAt(deck).inflate(_around),
                child: Opacity(opacity: shown, child: child),
              );
      },
      child: StillPicture(
        look: (palette, deck),
        child: Padding(
          padding: const EdgeInsets.all(_around),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(_corner),
              border: Border.all(color: palette.outline, width: 1.5),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: palette.deck,
              ),
              boxShadow: [
                BoxShadow(
                  color: palette.deepShadow,
                  blurRadius: 40,
                  offset: const Offset(0, 18),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Draws the rails of the decks and the holes their cables go through.
class BoardRailPainter extends CustomPainter {
  /// Creates a [BoardRailPainter] that redraws with [motion].
  new({required this.motion, required this.soundBoardPalette})
    : super(repaint: motion);

  /// What moves them.
  final BoardMotion motion;

  /// The colours.
  final SoundBoardPalette soundBoardPalette;

  @override
  void paint(Canvas canvas, Size size) {
    Color faded(Color color, double by) =>
        color.withValues(alpha: color.a * by);
    for (final deck in BoardDeck.values) {
      final shown = motion.deckShown(deck);
      if (shown == 0) continue;
      final at = motion.deckAt(deck);
      final slid = at.top - deck.rect.top;
      for (var row = 0; motion.has('$deck on$row'); row++) {
        double value(String name) => motion.value('$deck $name$row');
        final on = shown * value('on') / 100;
        for (final down in const [0.16, 0.74]) {
          final rail = Rect.fromLTWH(
            at.left + 22,
            value('top') + slid + 2 + value('high') * down,
            at.width - 44,
            // Rails in a low row are thinner.
            (value('high') * 0.12).clamp(8.0, 26.0),
          );
          canvas.drawRRect(
            RRect.fromRectAndRadius(rail, const Radius.circular(6)),
            Paint()
              ..shader = ui.Gradient.linear(rail.topLeft, rail.bottomLeft, [
                for (final color in soundBoardPalette.rail) faded(color, on),
              ]),
          );
        }
        for (final (name, x) in [
          ('up', at.left + 20),
          ('down', at.right - 20),
        ]) {
          final open = shown * value(name) / 100;
          if (open == 0) continue;
          final centre = Offset(x, value('hole') + slid);
          canvas
            ..drawCircle(
              centre,
              12,
              Paint()..color = faded(soundBoardPalette.hole, open),
            )
            ..drawCircle(
              centre,
              12,
              Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 4
                ..color = faded(soundBoardPalette.holeRing, open),
            );
        }
      }
    }
  }

  @override
  bool shouldRepaint(BoardRailPainter oldDelegate) =>
      oldDelegate.motion != motion ||
      oldDelegate.soundBoardPalette != soundBoardPalette;
}
