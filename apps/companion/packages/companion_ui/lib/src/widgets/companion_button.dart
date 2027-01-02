import 'package:companion_ui/src/icons/companion_icon.dart';
import 'package:companion_ui/src/icons/companion_icons.dart';
import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_tap.dart';
import 'package:material_ui/material_ui.dart';

/// What a button lies on.
enum CompanionButtonGround {
  /// Nothing, until it is pressed or on.
  none,

  /// A lighter grey, on a card or a dialog.
  raised,

  /// White: the one thing to do here.
  ink,
}

/// A button with words on it, or an icon, or both.
class CompanionButton extends StatelessWidget {
  /// Creates a [CompanionButton].
  const new({
    required this.onPressed,
    required this.label,
    this.icon,
    this.ground = CompanionButtonGround.none,
    this.on,
    this.large = false,
    super.key,
  });

  /// A button that is an [icon] alone. A screen reader says [label].
  const factory icon({
    required VoidCallback? onPressed,
    required String label,
    required CompanionIcons icon,
    CompanionButtonGround ground,
    bool? on,
    Key? key,
  }) = _IconButton;

  /// What a tap does. Null when it cannot be used now.
  final VoidCallback? onPressed;

  /// The words.
  final String label;

  /// Before the words.
  final CompanionIcons? icon;

  /// What it lies on.
  final CompanionButtonGround ground;

  /// Whether what it switches is on, which turns it white. Null for a button
  /// that switches nothing.
  final bool? on;

  /// Whether it is the large one in the middle of a page.
  final bool large;

  /// Whether only [icon] shows, and [label] is what a screen reader says.
  bool get _iconOnly => false;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final filled = (on ?? false) || ground == CompanionButtonGround.ink;
    final color = filled ? colors.onInk : colors.label;
    final height = scale(
      large
          ? 72
          : context.isWide
          ? 52
          : 48,
    );
    final picture = icon == null
        ? null
        : CompanionIcon(icon!, size: scale(20), color: color, stroke: 2.2);
    return CompanionTap(
      onTap: onPressed,
      label: _iconOnly ? label : null,
      toggled: on,
      radius: large
          ? scale(20)
          : _iconOnly && !context.isWide && ground == CompanionButtonGround.none
          ? scale(14)
          : context.spacing.pill,
      ground: filled
          ? colors.ink
          : ground == CompanionButtonGround.raised
          ? colors.raised
          : Colors.transparent,
      minSize: Size(_iconOnly ? scale(52) : 44, height),
      child: _iconOnly
          ? Center(widthFactor: 1, heightFactor: 1, child: picture)
          : Padding(
              padding: EdgeInsets.symmetric(
                horizontal: scale(large ? 28 : 18),
                vertical: 4,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: scale(9),
                children: [
                  ?picture,
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.type.button.copyWith(
                        color: color,
                        fontSize: large ? scale(20) : null,
                        fontWeight: large ? FontWeight.w700 : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

class const _IconButton({
  required super.onPressed,
  required super.label,
  required CompanionIcons super.icon,
  super.ground,
  super.on,
  super.key,
}) extends CompanionButton {
  @override
  bool get _iconOnly => true;
}

/// The button that starts and stops the music.
class CompanionPlayButton extends StatelessWidget {
  /// Creates a [CompanionPlayButton].
  const new({
    required this.playing,
    required this.label,
    required this.onPressed,
    this.hasWord = true,
    super.key,
  });

  /// Whether the music plays, so that a tap stops it.
  final bool playing;

  /// The word: what a tap does.
  final String label;

  /// What a tap does. Null when it cannot be used now.
  final VoidCallback? onPressed;

  /// Whether [label] is on it, and not only the picture.
  final bool hasWord;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final color = playing ? colors.ink : colors.onInk;
    return CompanionTap(
      onTap: onPressed,
      radius: context.spacing.pill,
      ground: playing ? colors.raised : colors.ink,
      label: hasWord ? null : label,
      minSize: Size(scale(hasWord ? 118 : 64), scale(context.isWide ? 52 : 48)),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: scale(18), vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: scale(9),
          children: [
            CompanionIcon(
              playing ? CompanionIcons.stop : CompanionIcons.play,
              size: scale(20),
              color: color,
              stroke: 2.2,
            ),
            if (hasWord)
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.type.play.copyWith(color: color),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A name on a pill that a tap changes, such as the sound of a track.
class CompanionPill extends StatelessWidget {
  /// Creates a [CompanionPill].
  const new({required this.label, required this.onPressed, super.key});

  /// The name.
  final String label;

  /// What a tap does. Null when it cannot be changed now.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final wide = context.isWide;
    return CompanionTap(
      onTap: onPressed,
      radius: context.spacing.pill,
      ground: context.colors.card,
      minSize: Size(44, scale(wide ? 48 : 44)),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: scale(wide ? 20 : 15)),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.type.button.copyWith(
              color: context.colors.label,
              fontSize: wide ? null : scale(15),
            ),
          ),
        ),
      ),
    );
  }
}
