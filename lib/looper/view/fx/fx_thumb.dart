import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/view/fx/fx_art_view.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// An effect's or a rack's small picture beside its name (SEG-240): its pedal,
/// grey and dark while it is [off].
///
/// What has no picture (a plugin, an effect the catalogue does not draw)
/// gets a plain dark pedal with three faders on it, the same size.
class FxThumb extends StatelessWidget {
  /// Creates an [FxThumb].
  const new({
    required this.art,
    required this.width,
    required this.height,
    this.off = false,
    super.key,
  });

  /// What to draw, or null when there is no picture.
  final FxArt? art;

  /// The room it takes.
  final double width;

  /// See [width].
  final double height;

  /// Whether what it stands for is off.
  final bool off;

  /// Grey at 45% brightness, as the board dims an effect that is off.
  static const ColorFilter _dimmed = ColorFilter.matrix([
    0.45 * 0.2126, 0.45 * 0.7152, 0.45 * 0.0722, 0, 0, //
    0.45 * 0.2126, 0.45 * 0.7152, 0.45 * 0.0722, 0, 0, //
    0.45 * 0.2126, 0.45 * 0.7152, 0.45 * 0.0722, 0, 0, //
    0, 0, 0, 1, 0, //
  ]);

  @override
  Widget build(BuildContext context) {
    final plain = _PlainPedal(height: height);
    final art = this.art;
    final picture = art == null ? plain : FxArtView(art: art, fallback: plain);
    return SizedBox(
      width: width,
      height: height,
      child: off
          ? ColorFiltered(colorFilter: _dimmed, child: picture)
          : picture,
    );
  }
}

class _PlainPedal extends StatelessWidget {
  const new({required this.height});

  final double height;

  @override
  Widget build(BuildContext context) => Center(
    child: Container(
      width: height * 0.6,
      height: height * 0.9,
      decoration: BoxDecoration(
        color: context.stagePalette.meterTrack,
        borderRadius: BorderRadius.circular(height * 0.07),
        border: Border.all(color: context.stagePalette.numberEdge, width: 2),
      ),
      child: Center(
        child: StageGlyphView(
          glyph: StageGlyph.sound,
          color: context.stagePalette.muted,
          size: height * 0.32,
        ),
      ),
    ),
  );
}
