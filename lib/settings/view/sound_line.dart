import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/view/fx/fx_art_view.dart';
import 'package:segno/theme/theme.dart';

/// One line of text that says as much as fits: the first of [options] the
/// line has room for, longest first. The last option shrinks to [minSize]
/// when even it has none, then takes up to [maxLines] lines.
class SoundLine extends StatelessWidget {
  /// Creates a [SoundLine].
  const new(
    this.options, {
    required this.style,
    this.minSize,
    this.maxLines = 1,
    super.key,
  }) : assert(options.length > 0, 'A line says something');

  /// What the line may say, longest first.
  final List<String> options;

  /// Its style.
  final TextStyle style;

  /// The smallest the last option is drawn, or null to keep its size.
  final double? minSize;

  /// How many lines the last option may take at [minSize].
  final int maxLines;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final ambient = DefaultTextStyle.of(context).style;
      double width(String text, TextStyle style) {
        final painter = TextPainter(
          text: TextSpan(text: text, style: ambient.merge(style)),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final width = painter.width;
        painter.dispose();
        return width;
      }

      var text = options.last;
      var drawn = style;
      final fitting = options
          .where((option) => width(option, style) <= constraints.maxWidth)
          .firstOrNull;
      if (fitting != null) {
        text = fitting;
      } else if (minSize case final minSize?) {
        while (drawn.fontSize! > minSize &&
            width(text, drawn) > constraints.maxWidth) {
          drawn = drawn.copyWith(fontSize: drawn.fontSize! - 1);
        }
      }
      return AppText(
        text,
        maxLines: fitting == null ? maxLines : 1,
        overflow: TextOverflow.ellipsis,
        style: drawn,
      );
    },
  );
}

/// The ways to list [names] on one line, longest first: all of them, then
/// fewer with how many more there are (`Delay · Reverb · 2 more`), then only
/// how many.
List<String> soundNameOptions(AppLocalizations l10n, List<String> names) => [
  names.join(' · '),
  for (var shown = names.length - 1; shown > 0; shown--)
    [
      ...names.take(shown),
      l10n.setupSoundsMore(names.length - shown),
    ].join(' · '),
  if (names.length > 1) l10n.fxModuleCount(names.length),
];

/// A saved sound's pedals in a row, [gap] apart, each in a frame of [size]:
/// the first [max] of them.
class SoundPedals extends StatelessWidget {
  /// Creates a [SoundPedals].
  const new({
    required this.entries,
    required this.size,
    required this.gap,
    required this.max,
    super.key,
  });

  /// The sound's effects.
  final List<TrackEffect> entries;

  /// One pedal's frame.
  final Size size;

  /// Between two pedals.
  final double gap;

  /// The most pedals drawn; the names say how many more there are.
  final int max;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: gap,
    children: [
      for (final entry in entries.take(max))
        SizedBox.fromSize(
          size: size,
          child: _SoundPedal(entry: entry),
        ),
    ],
  );
}

/// One effect of a saved sound as its pedal, or an empty well where it has
/// none.
class _SoundPedal extends StatelessWidget {
  const new({required this.entry});

  final TrackEffect entry;

  @override
  Widget build(BuildContext context) {
    final well = DecoratedBox(
      decoration: BoxDecoration(
        color: context.stagePalette.raised,
        borderRadius: const BorderRadius.all(Radius.circular(8)),
      ),
    );
    final art = fxEntryArt(entry, live: false);
    return art == null ? well : FxArtView(art: art, fallback: well);
  }
}
