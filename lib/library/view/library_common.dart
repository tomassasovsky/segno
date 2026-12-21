import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// The pen's 64-high search box, as wide as its parent allows (what New
/// folder leaves on the Sessions tab, 310 on the Audio tab): an outlined box
/// with the query or the placeholder, which opens a keyboard sheet instead of
/// taking keys.
class LibrarySearchBox extends StatelessWidget {
  /// Creates the search box.
  const new({
    required this.text,
    required this.placeholder,
    required this.semanticLabel,
    required this.onTap,
    super.key,
  });

  /// What the box shows: the query, or the placeholder.
  final String text;

  /// Whether [text] is the placeholder. It is drawn like a query, as the
  /// pen draws it, and announced as the field's name only.
  final bool placeholder;

  /// The field's accessible name.
  final String semanticLabel;

  /// Opens the keyboard.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Semantics(
      textField: true,
      label: semanticLabel,
      value: placeholder ? null : text,
      child: LoopFocusable(
        radius: 7,
        onActivate: onTap,
        child: Material(
          color: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(7),
            side: BorderSide(color: surface.borderStrong),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            canRequestFocus: false,
            onTap: onTap,
            child: SizedBox(
              height: 64,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 19),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: AppText(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: surface.textPrimary,
                      fontSize: 22,
                      height: 1,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A Library preview card's one line when there is nothing to preview,
/// centred in the card. The Sessions and Audio cards both use it.
class LibraryCentredNotice extends StatelessWidget {
  /// Creates the notice saying [text].
  const new(this.text, {this.textKey, super.key});

  /// What the card says.
  final String text;

  /// The key of the line itself, for finding it.
  final Key? textKey;

  @override
  Widget build(BuildContext context) => Center(
    child: AppText(
      text,
      key: textKey,
      textAlign: TextAlign.center,
      style: TextStyle(
        color: context.surface.textSecondary,
        fontSize: 23,
        height: 1.4,
      ),
    ),
  );
}

/// A recorded clip's waveform: one bar per peak, mirrored about the centre,
/// filled in [color] (pen `Recorded audio waveform`).
class LibraryPeaksPainter extends CustomPainter {
  /// Creates the painter for [peaks] (0..1) in [color].
  const new({required this.peaks, required this.color});

  /// Absolute peaks across the clip, left to right.
  final List<double> peaks;

  /// The fill.
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (peaks.isEmpty || size.isEmpty) return;
    final paint = Paint()..color = color;
    final step = size.width / peaks.length;
    final mid = size.height / 2;
    for (var i = 0; i < peaks.length; i++) {
      final half = peaks[i].clamp(0.0, 1.0) * mid;
      if (half <= 0) continue;
      canvas.drawRect(
        Rect.fromLTRB(i * step, mid - half, (i + 1) * step, mid + half),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(LibraryPeaksPainter oldDelegate) =>
      !identical(oldDelegate.peaks, peaks) || oldDelegate.color != color;
}
