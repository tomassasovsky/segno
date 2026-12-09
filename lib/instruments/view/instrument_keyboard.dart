import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

// The keys are drawn objects, like the stomp boxes' art: their gradients are
// the pen's, not theme roles.
const _whiteTop = Color(0xFFCFD4DC);
const _whiteMid = Color(0xFFF1F2F5);
const _whiteBottom = Color(0xFFC9D1DC);
const _whiteHeld = Color(0xFFB4C3D8);
const _blackEdge = Color(0xFF10141B);
const _blackMid = Color(0xFF272E3B);
const _blackOtherEdge = Color(0xFF0D1117);
const _blackHeld = Color(0xFF3E4C63);
const _keyLabel = Color(0xFF6F7B89);

/// A note the mapping editor's keyboard has chosen (pen `t00H3H`): white.
const chosenWhiteKey = Color(0xFF9DB7D9);

/// A chosen black key.
const chosenBlackKey = Color(0xFF5E7AA0);

/// The mapping editor's C labels.
const chosenKeyLabel = Color(0xFF495B75);

/// The lowest note the keyboard can show and the highest a view may end
/// on.
const int _lowest = 0;
const int _highest = 127;

/// The touch keyboard (two octaves and a C, C3 to C5 at first) or, for a
/// kit, sixteen pads, with its legend: what to do, the view's paging, and
/// the notes held. Paging changes only what is shown (D11).
class InstrumentKeyboard extends StatefulWidget {
  /// Creates an [InstrumentKeyboard].
  const new({required this.drums, super.key});

  /// Whether the instrument is a kit, played from pads.
  final bool drums;

  /// The pen's width.
  static const double width = 1208;

  /// The well's height.
  static const double height = 216;

  @override
  State<InstrumentKeyboard> createState() => _InstrumentKeyboardState();
}

class _InstrumentKeyboardState extends State<InstrumentKeyboard> {
  /// The view's first note: C3 for keys, C1 (the kick) for pads.
  late int _base = widget.drums ? 36 : 60;

  @override
  void didUpdateWidget(InstrumentKeyboard old) {
    super.didUpdateWidget(old);
    if (old.drums != widget.drums) _base = widget.drums ? 36 : 60;
  }

  int get _span => widget.drums ? 15 : 24;
  int get _step => widget.drums ? 16 : 12;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final held = context.select<InstrumentsCubit, Map<int, int>>(
      (cubit) => cubit.state.held,
    );
    final notes = held.values.toSet();
    return SizedBox(
      width: InstrumentKeyboard.width,
      height: InstrumentKeyboard.height + 24 + 48,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            child: Container(
              width: InstrumentKeyboard.width,
              height: InstrumentKeyboard.height,
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: surface.panelWell,
                borderRadius: BorderRadius.circular(8),
              ),
              child: widget.drums
                  ? _Pads(base: _base, held: notes)
                  : PianoKeys(
                      base: _base,
                      marked: notes,
                      onDown: context.read<InstrumentsCubit>().press,
                      onUp: context.read<InstrumentsCubit>().release,
                    ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: InstrumentKeyboard.height + 12,
            height: 48,
            child: Row(
              children: [
                PanelText(
                  widget.drums
                      ? l10n.instrumentsPlayPads
                      : l10n.instrumentsPlayKeyboard,
                  size: 20,
                  color: surface.panelQuiet,
                ),
                const Spacer(),
                _Pager(
                  label: '${noteName(_base)}–${noteName(_base + _span)}',
                  onLower: _base - _step >= _lowest
                      ? () => setState(() => _base -= _step)
                      : null,
                  onHigher: _base + _step + _span <= _highest
                      ? () => setState(() => _base += _step)
                      : null,
                ),
                const SizedBox(width: 32),
                SizedBox(
                  width: 120,
                  child: PanelText(
                    notes.isEmpty
                        ? '–'
                        : ((notes.toList()..sort()).map(noteName).join(' ')),
                    key: const Key('instruments_playing_note'),
                    size: 19,
                    mono: true,
                    color: surface.panelValue,
                    align: TextAlign.right,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The view's paging: lower, the range shown, higher.
class _Pager extends StatelessWidget {
  const new({
    required this.label,
    required this.onLower,
    required this.onHigher,
  });

  final String label;
  final VoidCallback? onLower;
  final VoidCallback? onHigher;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PanelButton(
          key: const Key('instruments_octave_down'),
          width: 48,
          height: 48,
          tone: PanelButtonTone.quiet,
          icon: LucideIcons.minus,
          semanticLabel: l10n.instrumentsLowerOctave,
          onTap: onLower,
        ),
        SizedBox(
          width: 120,
          child: PanelText(
            label,
            size: 18,
            mono: true,
            color: surface.panelQuiet,
            align: TextAlign.center,
          ),
        ),
        PanelButton(
          key: const Key('instruments_octave_up'),
          width: 48,
          height: 48,
          tone: PanelButtonTone.quiet,
          icon: LucideIcons.plus,
          semanticLabel: l10n.instrumentsHigherOctave,
          onTap: onHigher,
        ),
      ],
    );
  }
}

/// Whether [note] is a black key.
bool _black(int note) => const {1, 3, 6, 8, 10}.contains(note % 12);

/// Fifteen white keys from [base] (a C) and the black keys between them,
/// the [marked] ones lit: a pointer down on a key calls [onDown] with the
/// pointer and the note, and its lift [onUp] with the pointer.
class PianoKeys extends StatelessWidget {
  /// Creates [PianoKeys], drawn as the Instruments card's keyboard unless
  /// the sizes and colours say otherwise.
  const new({
    required this.base,
    required this.marked,
    required this.onDown,
    this.onUp,
    this.blackSize = const Size(53, 132),
    this.markedWhite = _whiteHeld,
    this.markedBlack = _blackHeld,
    this.labelColor = _keyLabel,
    this.keyPrefix = 'instruments_key_',
    super.key,
  });

  /// The lowest note shown, a C.
  final int base;

  /// The notes lit.
  final Set<int> marked;

  /// A pointer went down on a note.
  final void Function(int pointer, int note) onDown;

  /// A pointer lifted.
  final void Function(int pointer)? onUp;

  /// A black key's size.
  final Size blackSize;

  /// A lit white key's fill.
  final Color markedWhite;

  /// A lit black key's fill.
  final Color markedBlack;

  /// The C labels' colour.
  final Color labelColor;

  /// Each key's widget key, before its note.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final whites = [
      for (var n = base; n <= base + 24; n++)
        if (!_black(n)) n,
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final keyWidth = box.maxWidth / whites.length;
        return Stack(
          children: [
            for (var i = 0; i < whites.length; i++)
              Positioned(
                left: i * keyWidth,
                top: 0,
                bottom: 0,
                width: keyWidth,
                child: _PianoKey(
                  key: Key('$keyPrefix${whites[i]}'),
                  note: whites[i],
                  marked: marked.contains(whites[i]),
                  keys: this,
                ),
              ),
            for (var i = 0; i < whites.length - 1; i++)
              if (_black(whites[i] + 1))
                Positioned(
                  left: (i + 1) * keyWidth - blackSize.width / 2,
                  top: 0,
                  width: blackSize.width,
                  height: blackSize.height,
                  child: _PianoKey(
                    key: Key('$keyPrefix${whites[i] + 1}'),
                    note: whites[i] + 1,
                    marked: marked.contains(whites[i] + 1),
                    keys: this,
                  ),
                ),
          ],
        );
      },
    );
  }
}

/// One key of [keys]: lit while [marked].
class _PianoKey extends StatelessWidget {
  const new({
    required this.note,
    required this.marked,
    required this.keys,
    super.key,
  });

  final int note;
  final bool marked;
  final PianoKeys keys;

  @override
  Widget build(BuildContext context) {
    final black = _black(note);
    return Semantics(
      button: true,
      selected: marked,
      label: noteName(note),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) => keys.onDown(event.pointer, note),
        onPointerUp: (event) => keys.onUp?.call(event.pointer),
        onPointerCancel: (event) => keys.onUp?.call(event.pointer),
        child: Container(
          margin: black ? null : const EdgeInsets.symmetric(horizontal: 0.5),
          decoration: BoxDecoration(
            borderRadius: const BorderRadius.vertical(
              bottom: Radius.circular(3),
            ),
            gradient: marked
                ? null
                : black
                ? const LinearGradient(
                    colors: [_blackEdge, _blackMid, _blackOtherEdge],
                  )
                : const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [_whiteTop, _whiteMid, _whiteBottom],
                    stops: [0, 0.5, 1],
                  ),
            color: marked
                ? (black ? keys.markedBlack : keys.markedWhite)
                : null,
          ),
          alignment: Alignment.bottomCenter,
          padding: const EdgeInsets.only(bottom: 16),
          child: !black && note % 12 == 0
              ? AppText(
                  noteName(note),
                  style: TextStyle(
                    color: keys.labelColor,
                    fontFamily: SurfaceTheme.monoFont,
                    fontSize: 16,
                    letterSpacing: 0,
                    height: 1,
                  ),
                )
              : null,
        ),
      ),
    );
  }
}

/// Sixteen pads from [base], two rows of eight, the lowest at the bottom
/// left.
class _Pads extends StatelessWidget {
  const new({required this.base, required this.held});

  final int base;
  final Set<int> held;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final cubit = context.read<InstrumentsCubit>();
    return Column(
      children: [
        for (final row in const [1, 0])
          Expanded(
            child: Row(
              children: [
                for (var col = 0; col < 8; col++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Semantics(
                        button: true,
                        label: noteName(base + row * 8 + col),
                        child: Listener(
                          key: Key('instruments_pad_${base + row * 8 + col}'),
                          behavior: HitTestBehavior.opaque,
                          onPointerDown: (event) =>
                              cubit.press(event.pointer, base + row * 8 + col),
                          onPointerUp: (event) => cubit.release(event.pointer),
                          onPointerCancel: (event) =>
                              cubit.release(event.pointer),
                          child: Container(
                            alignment: Alignment.bottomLeft,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: held.contains(base + row * 8 + col)
                                  ? surface.panelSelectedFill
                                  : surface.frameControlFill,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: held.contains(base + row * 8 + col)
                                    ? surface.panelSelectedLine
                                    : surface.menuArtLine,
                              ),
                            ),
                            child: PanelText(
                              noteName(base + row * 8 + col),
                              size: 16,
                              mono: true,
                              color: surface.panelQuiet,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
