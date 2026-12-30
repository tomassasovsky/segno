import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/looper/view/sound/board/board_touch.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// A round-ended button of the Sound page: a picture, words, or both.
class BoardButton extends StatelessWidget {
  /// Creates a [BoardButton].
  const new({
    required this.label,
    required this.onTap,
    this.glyph,
    this.glyphSize = 36,
    this.picture = false,
    this.on = false,
    this.eases = false,
    this.semanticLabel,
    super.key,
  });

  /// What it says, or what a picture alone is called.
  final String label;

  /// What a screen reader calls it, or null for [label].
  final String? semanticLabel;

  /// Its picture.
  final BoardGlyph? glyph;

  /// The picture's size.
  final double glyphSize;

  /// Whether only the picture shows.
  final bool picture;

  /// Whether it is lit.
  final bool on;

  /// Whether what it says changes: it eases to the width of the words, which
  /// are cut before they take the title's room.
  final bool eases;

  /// What it does.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final glyph = this.glyph;
    final ink = on
        ? context.soundBoardPalette.onInk
        : context.soundBoardPalette.label;
    final face = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 14,
      children: [
        if (glyph != null)
          BoardGlyphView(glyph: glyph, color: ink, size: glyphSize),
        if (!picture)
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: eases ? 300 : double.infinity,
            ),
            child: AppText(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: ink,
                fontSize: 26,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    );
    return BoardTap(
      semanticLabel: semanticLabel ?? label,
      selected: on ? true : null,
      borderRadius: 40,
      color: on
          ? context.soundBoardPalette.ink
          : context.soundBoardPalette.rimClear,
      pressedColor: on ? null : context.soundBoardPalette.pressed,
      onTap: onTap,
      child: Container(
        height: 80,
        constraints: const BoxConstraints(minWidth: 80),
        padding: EdgeInsets.symmetric(horizontal: picture ? 0 : 22),
        // An AnimatedSize that takes no time asks for a layout during its own.
        child: !eases || MediaQuery.disableAnimationsOf(context)
            ? face
            : AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: boardEase,
                alignment: Alignment.centerLeft,
                child: face,
              ),
      ),
    );
  }
}

/// The footswitch of a whole board: its name, or null for none, as the button
/// says it and in full, whether its menu is open, the button's place
/// and what it does.
typedef BoardWholeFootswitch = ({
  String? shown,
  String? name,
  bool open,
  Key key,
  VoidCallback onTap,
});

/// The top of the page: back, what is on show, its sound, and what is done to
/// all of it.
class BoardHeader extends StatelessWidget {
  /// Creates a [BoardHeader].
  const new({
    required this.title,
    required this.onBack,
    required this.onUndo,
    this.sound,
    this.footswitch,
    this.solo,
    this.effects,
    this.onLevels,
    super.key,
  });

  /// What is on show.
  final String title;

  /// Goes back.
  final VoidCallback onBack;

  /// Takes back the last edit, or null when there is none.
  final VoidCallback? onUndo;

  /// The sound of the board: its name, and the way to choose one and to step
  /// to the next. Null where there is none to choose.
  final BoardSoundPill? sound;

  /// The footswitch that turns all the effects. Null where the board has none
  /// to choose.
  final BoardWholeFootswitch? footswitch;

  /// Plays the track alone, and whether it does. Null where there is no single
  /// track to play.
  final ({bool on, String label, VoidCallback onTap})? solo;

  /// Switches all the effects, and whether they are off. Null with no
  /// effects.
  final ({bool off, VoidCallback onTap})? effects;

  /// Opens every level, or null where they are open or do not belong.
  final VoidCallback? onLevels;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final footswitch = this.footswitch;
    final solo = this.solo;
    final effects = this.effects;
    final onUndo = this.onUndo;
    final onLevels = this.onLevels;
    return SizedBox(
      height: 112,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Row(
          spacing: 8,
          children: [
            BoardButton(
              key: const Key('sound_back'),
              label: l10n.boardBack,
              glyph: BoardGlyph.back,
              glyphSize: 44,
              picture: true,
              onTap: onBack,
            ),
            Expanded(
              child: Row(
                spacing: 14,
                children: [
                  Flexible(
                    child: AppText(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.soundBoardPalette.ink,
                        fontSize: 44,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.5,
                      ),
                    ),
                  ),
                  if (sound case final sound?)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 620),
                      child: sound,
                    ),
                ],
              ),
            ),
            // Its place is kept, so nothing moves when the first edit lands.
            AnimatedOpacity(
              opacity: onUndo == null ? 0 : 1,
              duration: const Duration(milliseconds: 200),
              curve: boardEase,
              child: IgnorePointer(
                ignoring: onUndo == null,
                child: BoardButton(
                  key: const Key('board_undo'),
                  label: l10n.boardUndo,
                  glyph: BoardGlyph.undo,
                  glyphSize: 42,
                  picture: true,
                  onTap: onUndo,
                ),
              ),
            ),
            if (footswitch != null)
              KeyedSubtree(
                key: footswitch.key,
                child: BoardButton(
                  key: const Key('board_whole_footswitch'),
                  label: footswitch.shown ?? l10n.boardFootswitch,
                  semanticLabel: [
                    l10n.boardFootswitch,
                    ?footswitch.name,
                  ].join(', '),
                  glyph: BoardGlyph.footswitch,
                  on: footswitch.open,
                  eases: true,
                  onTap: footswitch.onTap,
                ),
              ),
            if (solo != null)
              BoardButton(
                key: const Key('board_solo'),
                label: l10n.mixerSolo,
                semanticLabel: solo.label,
                glyph: BoardGlyph.phones,
                on: solo.on,
                onTap: solo.onTap,
              ),
            if (effects != null)
              BoardButton(
                key: const Key('board_effects'),
                label: effects.off
                    ? l10n.boardEffectsAreOff
                    : l10n.boardEffectsOff,
                glyph: BoardGlyph.power,
                on: effects.off,
                onTap: effects.onTap,
              ),
            if (onLevels != null)
              BoardButton(
                key: const Key('board_levels'),
                label: l10n.boardLevels,
                glyph: BoardGlyph.faders,
                onTap: onLevels,
              ),
          ],
        ),
      ),
    );
  }
}

/// The name of a board's sound, with a step to the one before and after when
/// it is one of a family.
class BoardSoundPill extends StatelessWidget {
  /// Creates a [BoardSoundPill].
  const new({
    required this.name,
    required this.onChoose,
    this.onStep,
    super.key,
  });

  /// The words.
  final String name;

  /// Opens the sounds.
  final VoidCallback onChoose;

  /// Goes one sound back or on, or null when it is not one of a family.
  final ValueChanged<int>? onStep;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final onStep = this.onStep;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.soundBoardPalette.raised,
        borderRadius: BorderRadius.circular(40),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onStep != null)
            _StepButton(
              key: const Key('board_sound_before'),
              label: l10n.boardPreviousSound,
              glyph: BoardGlyph.back,
              onTap: () => onStep(-1),
            ),
          Flexible(
            child: BoardTap(
              key: const Key('board_sound'),
              semanticLabel: name,
              borderRadius: 40,
              pressedColor: context.soundBoardPalette.pressed,
              back: Duration.zero,
              onTap: onChoose,
              child: Container(
                height: 80,
                constraints: BoxConstraints(minWidth: onStep == null ? 0 : 210),
                padding: EdgeInsets.symmetric(
                  horizontal: onStep == null ? 30 : 6,
                ),
                child: Center(
                  widthFactor: 1,
                  child: AppText(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.soundBoardPalette.label,
                      fontSize: 28,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (onStep != null)
            _StepButton(
              key: const Key('board_sound_after'),
              label: l10n.boardNextSound,
              glyph: BoardGlyph.forward,
              onTap: () => onStep(1),
            ),
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const new({
    required this.label,
    required this.glyph,
    required this.onTap,
    super.key,
  });

  final String label;
  final BoardGlyph glyph;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => BoardTap(
    semanticLabel: label,
    borderRadius: 40,
    pressedColor: context.soundBoardPalette.pressed,
    back: Duration.zero,
    onTap: onTap,
    child: SizedBox(
      width: 76,
      height: 80,
      child: Center(
        child: BoardGlyphView(
          glyph: glyph,
          color: context.soundBoardPalette.label,
          size: 34,
        ),
      ),
    ),
  );
}
