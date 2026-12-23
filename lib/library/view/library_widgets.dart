import 'package:material_ui/material_ui.dart';
import 'package:segno/library/view/library_glyphs.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// The Library boards' canvas. A smaller window shows the page scaled down.
const Size kLibraryCanvas = Size(1920, 1080);

/// How a [LibraryButton] is drawn.
enum LibraryButtonLook {
  /// White with dark words, 800 weight, 24 in from each end: `Load session`,
  /// `+ New session`, `Start new session`, `Restore to Library`.
  primary,

  /// Outlined in the band's edge on the band button's fill, 700 weight, 20
  /// in from each end: `Rename`, `Duplicate`, `Delete…`, `Cancel`.
  secondary,
}

/// A Library board's 64-high button with a word, radius 12, as wide as the
/// word. Null [onTap] draws it dimmed and inert.
class LibraryButton extends StatelessWidget {
  /// Creates a [LibraryButton].
  const new({
    required this.label,
    required this.onTap,
    this.look = LibraryButtonLook.secondary,
    this.fontSize = 22,
    this.padding,
    this.textColor,
    this.labelKey,
    this.icon,
    super.key,
  });

  /// The word.
  final String label;

  /// Presses it; null when it cannot be pressed now.
  final VoidCallback? onTap;

  /// How it is drawn.
  final LibraryButtonLook look;

  /// The word's size: 22 on the page, 23 in the New session sheet and the
  /// Backups page.
  final double fontSize;

  /// The space at each end, when the board draws other than the look's.
  final double? padding;

  /// The word's colour, when the board draws other than the look's.
  final Color? textColor;

  /// A key on the word, for a button whose word changes in place (Load
  /// session and Return to tracks).
  final Key? labelKey;

  /// A glyph before the word (Listen).
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final primary = look == LibraryButtonLook.primary;
    final enabled = onTap != null;
    final reduced = MediaQuery.disableAnimationsOf(context);
    // One button whose word changes (brief rule 7): the width and colours
    // ease over 160 ms, anchored at the left; the old word fades out over
    // the first half and the new one in over the second, never both at once.
    // With reduced motion the words only fade and the width snaps.
    const duration = Duration(milliseconds: 160);
    final color =
        textColor ??
        (primary ? context.stagePalette.band : context.stagePalette.ink);
    final word = AnimatedSwitcher(
      duration: duration,
      switchInCurve: const Interval(0.5, 1, curve: Curves.easeOut),
      switchOutCurve: const Interval(0.5, 1, curve: Curves.easeOut),
      // The new word alone sizes the button, so the width eases toward it
      // from the start; the fading old word does not hold it open.
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.centerLeft,
        clipBehavior: Clip.none,
        children: [
          for (final word in previous)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: Center(widthFactor: 1, child: word),
            ),
          ?current,
        ],
      ),
      child: Row(
        key: ValueKey(label),
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon case final icon?) ...[
            Icon(icon, size: 26, color: color),
            const SizedBox(width: 12),
          ],
          AppText(
            label,
            key: labelKey,
            maxLines: 1,
            style: TextStyle(
              color: color,
              fontSize: fontSize,
              fontWeight: primary ? FontWeight.w800 : FontWeight.w700,
              height: 1,
            ),
          ),
        ],
      ),
    );
    final body = SizedBox(
      height: 64,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: padding ?? (primary ? 24 : 20),
        ),
        child: Center(widthFactor: 1, child: word),
      ),
    );
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: AnimatedOpacity(
        duration: duration,
        curve: Curves.easeOut,
        opacity: enabled ? 1 : context.surface.disabledOpacity,
        child: LoopFocusable(
          radius: 12,
          enabled: enabled,
          onActivate: () => onTap?.call(),
          child: Material(
            color: primary
                ? context.stagePalette.ink
                : context.stagePalette.button,
            animationDuration: duration,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: primary
                  ? BorderSide.none
                  : BorderSide(color: context.stagePalette.edge, width: 2),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              canRequestFocus: false,
              onTap: onTap,
              child: reduced
                  ? body
                  : AnimatedSize(
                      duration: duration,
                      curve: Curves.easeOut,
                      alignment: Alignment.centerLeft,
                      child: body,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The header's 64 x 64 glyph button with no fill: the Library's close
/// cross, the Backups page's back chevron.
class LibraryHeaderButton extends StatelessWidget {
  /// Creates the close cross.
  const new close({required this.semanticLabel, required this.onTap, super.key})
    : back = false;

  /// Creates the back chevron.
  const new back({required this.semanticLabel, required this.onTap, super.key})
    : back = true;

  /// Whether it is the back chevron rather than the cross.
  final bool back;

  /// What it does, for a screen reader.
  final String semanticLabel;

  /// Presses it.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: semanticLabel,
    excludeSemantics: true,
    child: LoopFocusable(
      radius: 12,
      onActivate: onTap,
      child: Material(
        type: MaterialType.transparency,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          canRequestFocus: false,
          onTap: onTap,
          child: SizedBox.square(
            dimension: 64,
            child: Center(
              child: back
                  ? LibraryGlyphView(
                      glyph: LibraryGlyph.back,
                      color: context.stagePalette.ink,
                      size: 32,
                      stroke: 2.6,
                    )
                  : StageGlyphView(
                      glyph: StageGlyph.close,
                      color: context.stagePalette.ink,
                      size: 32,
                      stroke: 2.6,
                    ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The Library boards' 112-high header: [leading] (the close cross or the
/// back chevron), the title in 36/800, then [trailing], over the band's
/// 2 px rule.
class LibraryHeader extends StatelessWidget {
  /// Creates a [LibraryHeader].
  const new({
    required this.leading,
    required this.title,
    this.trailing = const [],
    super.key,
  });

  /// The 64 x 64 button at the start, drawn 12 into the inset.
  final Widget leading;

  /// The title, and what may follow it before the trailing group.
  final Widget title;

  /// The controls at the end, 12 apart.
  final List<Widget> trailing;

  /// The header's height.
  static const double height = 112;

  @override
  Widget build(BuildContext context) => Container(
    height: height,
    padding: const EdgeInsets.symmetric(horizontal: 24),
    decoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(color: context.stagePalette.bandRule, width: 2),
      ),
    ),
    child: Row(
      children: [
        Transform.translate(offset: const Offset(-12, 0), child: leading),
        // The board's 12 gap, less the 12 the button is drawn into the inset.
        Expanded(child: title),
        for (final control in trailing) ...[const SizedBox(width: 12), control],
      ],
    ),
  );
}

/// The header's title in 36/800.
class LibraryTitle extends StatelessWidget {
  /// Creates the title [text], dimmed when [muted].
  const new(this.text, {this.muted = false, super.key});

  /// The words.
  final String text;

  /// Whether it is drawn in the muted colour: a section that is not shown.
  final bool muted;

  @override
  Widget build(BuildContext context) => AppText(
    text,
    maxLines: 1,
    style: TextStyle(
      color: muted
          ? context.libraryPalette.otherTitle
          : context.stagePalette.ink,
      fontSize: 36,
      fontWeight: FontWeight.w800,
      height: 1,
    ),
  );
}

/// A line in [style] whose [strong] run is bold and bright, as the boards
/// draw `<b>96</b> BPM` and `<b>Evening loop</b> stays…`. When [strong] is
/// not in [text], the whole line is plain.
class LibraryStrongText extends StatelessWidget {
  /// Creates a [LibraryStrongText].
  const new({
    required this.text,
    required this.strong,
    required this.style,
    this.strongWeight = FontWeight.w700,
    super.key,
  });

  /// The whole line.
  final String text;

  /// The run drawn bold and in ink.
  final String strong;

  /// The line's style.
  final TextStyle style;

  /// The bold run's weight.
  final FontWeight strongWeight;

  @override
  Widget build(BuildContext context) {
    final at = strong.isEmpty ? -1 : text.indexOf(strong);
    if (at < 0) {
      return AppText(text, maxLines: 1, style: style);
    }
    return AppText.rich(
      TextSpan(
        style: style,
        children: [
          TextSpan(text: text.substring(0, at)),
          TextSpan(
            text: strong,
            style: TextStyle(
              color: context.stagePalette.ink,
              fontWeight: strongWeight,
            ),
          ),
          TextSpan(text: text.substring(at + strong.length)),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}
