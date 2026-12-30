import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/theme/theme.dart';

/// How a [BoardKeys] is drawn: the Instruments page's Keyboard block
/// (fifteen white keys, a 2 px gap), a full page's keys along the bottom
/// (Choose a sound and the editor: seventeen white keys, a 4 px gap) or the
/// notes editor's keys (fifteen white keys, a 4 px gap).
enum BoardKeysLook {
  /// The Keyboard block's keys (the board's `keyboard()` of Instruments).
  block(
    whites: 15,
    gap: 2,
    radius: 6,
    blackRadius: 4,
    blackDepth: 92 / 150,
    labelSize: 16,
    labelBottom: 14,
  ),

  /// A page's keys (the instrument boards' `keyboard()`).
  page(
    whites: 17,
    gap: 4,
    radius: 10,
    blackRadius: 8,
    blackDepth: 0.6,
    labelSize: 18,
    labelBottom: 18,
  ),

  /// The notes editor's keys (`InstrKeyEdit`).
  sheet(
    whites: 15,
    gap: 4,
    radius: 8,
    blackRadius: 6,
    blackDepth: 0.6,
    labelSize: 18,
    labelBottom: 16,
  );

  new({
    required this.whites,
    required this.gap,
    required this.radius,
    required this.blackRadius,
    required this.blackDepth,
    required this.labelSize,
    required this.labelBottom,
  });

  /// How many white keys show.
  final int whites;

  /// The gap between white keys.
  final double gap;

  /// A white key's corner radius.
  final double radius;

  /// A black key's corner radius.
  final double blackRadius;

  /// A black key's height as a share of the white key's.
  final double blackDepth;

  /// A black key's fill.
  Color black(StagePalette stagePalette) =>
      this == block ? stagePalette.tile : stagePalette.pageKeyBlack;

  /// The C labels' size.
  final double labelSize;

  /// The C labels' baseline above the keys' bottom.
  final double labelBottom;

  /// The C labels' colour.
  Color label(StagePalette stagePalette) =>
      this == sheet ? stagePalette.keyLabelDark : stagePalette.keyLabel;
}

/// Whether [note] is a black key.
bool _black(int note) => const {1, 3, 6, 8, 10}.contains(note % 12);

/// The redesign's keys (SEG-238): white keys from [base] (a C), the black
/// keys between them, the [held] notes lit sky. A pointer down on a key
/// calls [onDown] with the pointer and the note, its lift [onUp].
class BoardKeys extends StatelessWidget {
  /// Creates [BoardKeys].
  const new({
    required this.base,
    required this.held,
    required this.onDown,
    this.onUp,
    this.look = BoardKeysLook.block,
    super.key,
  });

  /// The lowest note shown, a C.
  final int base;

  /// The notes lit.
  final Set<int> held;

  /// A pointer went down on a note.
  final void Function(int pointer, int note) onDown;

  /// A pointer lifted.
  final void Function(int pointer)? onUp;

  /// How the keys are drawn.
  final BoardKeysLook look;

  @override
  Widget build(BuildContext context) {
    final whites = <int>[];
    for (var n = base; whites.length < look.whites; n++) {
      if (!_black(n)) whites.add(n);
    }
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth / look.whites;
        final h = box.maxHeight;
        return Stack(
          children: [
            for (final (i, note) in whites.indexed)
              Positioned(
                left: i * w + look.gap / 2,
                top: 0,
                width: w - look.gap,
                height: h,
                child: _Key(
                  key: Key('instruments_key_$note'),
                  note: note,
                  lit: held.contains(note),
                  look: look,
                  keys: this,
                ),
              ),
            for (final (i, note) in whites.indexed)
              if (i < whites.length - 1 && _black(note + 1))
                Positioned(
                  left: (i + 1) * w - w * 0.3,
                  top: 0,
                  width: w * 0.6,
                  height: h * look.blackDepth,
                  child: _Key(
                    key: Key('instruments_key_${note + 1}'),
                    note: note + 1,
                    lit: held.contains(note + 1),
                    look: look,
                    keys: this,
                  ),
                ),
          ],
        );
      },
    );
  }
}

class _Key extends StatelessWidget {
  const new({
    required this.note,
    required this.lit,
    required this.look,
    required this.keys,
    super.key,
  });

  final int note;
  final bool lit;
  final BoardKeysLook look;
  final BoardKeys keys;

  @override
  Widget build(BuildContext context) {
    final black = _black(note);
    return Semantics(
      button: true,
      selected: lit,
      label: noteName(note),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) => keys.onDown(event.pointer, note),
        onPointerUp: (event) => keys.onUp?.call(event.pointer),
        onPointerCancel: (event) => keys.onUp?.call(event.pointer),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: lit
                ? context.stagePalette.accent
                : black
                ? look.black(context.stagePalette)
                : context.stagePalette.keyWhite,
            // A lit black key keeps a dark edge, so it stands apart from the
            // lit white keys under it.
            border: lit && black
                ? Border.all(
                    color: look.black(context.stagePalette),
                    width: look.gap,
                  )
                : null,
            borderRadius: BorderRadius.circular(
              black ? look.blackRadius : look.radius,
            ),
          ),
          child: !black && note % 12 == 0
              ? Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: EdgeInsets.only(
                      bottom: look.labelBottom - look.labelSize * 0.2,
                    ),
                    child: BoardText(
                      noteName(note),
                      size: look.labelSize,
                      weight: FontWeight.w700,
                      color: look.label(context.stagePalette),
                      height: 1,
                    ),
                  ),
                )
              : null,
        ),
      ),
    );
  }
}

/// A kit's sixteen pads from [base], two rows of eight, the lowest at the
/// bottom left, in the keys' colours: the boards draw no pads, so they
/// take the white keys' fill and light sky like a held key.
class BoardPads extends StatelessWidget {
  /// Creates [BoardPads].
  const new({
    required this.base,
    required this.held,
    required this.onDown,
    required this.onUp,
    super.key,
  });

  /// The lowest pad's note.
  final int base;

  /// The notes lit.
  final Set<int> held;

  /// A pointer went down on a pad.
  final void Function(int pointer, int note) onDown;

  /// A pointer lifted.
  final void Function(int pointer) onUp;

  @override
  Widget build(BuildContext context) => Column(
    spacing: 4,
    children: [
      for (final row in const [1, 0])
        Expanded(
          child: Row(
            spacing: 4,
            children: [
              for (var col = 0; col < 8; col++)
                Expanded(
                  child: _Pad(
                    note: base + row * 8 + col,
                    lit: held.contains(base + row * 8 + col),
                    pads: this,
                  ),
                ),
            ],
          ),
        ),
    ],
  );
}

class _Pad extends StatelessWidget {
  const new({required this.note, required this.lit, required this.pads});

  final int note;
  final bool lit;
  final BoardPads pads;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: lit,
    label: noteName(note),
    child: Listener(
      key: Key('instruments_pad_$note'),
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) => pads.onDown(event.pointer, note),
      onPointerUp: (event) => pads.onUp(event.pointer),
      onPointerCancel: (event) => pads.onUp(event.pointer),
      child: Container(
        alignment: Alignment.bottomLeft,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: lit
              ? context.stagePalette.accent
              : context.stagePalette.keyWhite,
          borderRadius: BorderRadius.circular(6),
        ),
        child: BoardText(
          noteName(note),
          size: 16,
          weight: FontWeight.w700,
          color: context.stagePalette.keyLabel,
        ),
      ),
    ),
  );
}
