import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_spec.dart';
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/looper/view/sound/board/board_header.dart';
import 'package:segno/looper/view/sound/board/board_pedals.dart';
import 'package:segno/looper/view/sound/board/board_touch.dart';
import 'package:segno/looper/view/sound/sound_kit.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// A pedal of the shelf: what it adds and the entry it is.
typedef ShelfPedal = ({String name, FxLibraryChoice choice, TrackEffect entry});

/// The pedal called [name] in [PedalKind.pedals], or null for one this build
/// does not have.
ShelfPedal? shelfPedal(String name, {FxPreset? preset}) {
  final entry = fxLoneModule(name, placement: FxPlacement.post, preset: preset);
  if (entry != null) {
    return (
      name: name,
      choice: FxModuleChoice(name, preset: preset),
      entry: entry,
    );
  }
  for (final MapEntry(key: type, value: look) in kFxBuiltInLooks.entries) {
    if (look == name) {
      return (
        name: name,
        choice: FxSingleChoice(type),
        entry: BuiltInEffect(type: type),
      );
    }
  }
  return null;
}

/// What each kind of pedal is called.
String pedalKindName(AppLocalizations l10n, PedalKind kind) => switch (kind) {
  PedalKind.drive => l10n.boardDrive,
  PedalKind.reverb => l10n.boardReverb,
  PedalKind.delay => l10n.boardDelay,
  PedalKind.movement => l10n.boardMovement,
  PedalKind.pitch => l10n.boardPitch,
  PedalKind.tone => l10n.boardTone,
  PedalKind.control => l10n.boardControl,
};

/// Every pedal there is, and every ready-made sound, over the whole page.
class BoardShelf extends StatefulWidget {
  /// Creates a [BoardShelf].
  const new({
    required this.swapping,
    required this.sounds,
    required this.current,
    required this.guess,
    required this.fits,
    required this.chainFull,
    required this.canSave,
    required this.onPedal,
    required this.onSpare,
    required this.onSound,
    required this.onSave,
    required this.onClose,
    super.key,
  });

  /// The name of the pedal another is picked for, or null when one is added.
  final String? swapping;

  /// Whether it opens on the ready-made sounds.
  final bool sounds;

  /// The sound on the board.
  final ({SoundName name, List<TrackEffect> chain}) current;

  /// The slug of the family to open on when the board has no ready-made
  /// sound.
  final String guess;

  /// Whether each pedal fits the processing left, by name.
  final Map<String, bool> fits;

  /// Whether the chain has as many pedals as one can hold.
  final bool chainFull;

  /// Whether there is a sound to save.
  final bool canSave;

  /// Told which pedal was picked.
  final ValueChanged<ShelfPedal> onPedal;

  /// Told which pedal of the sound on the board was picked.
  final void Function(FxPreset preset, ShelfPedal pedal) onSpare;

  /// Told which sound was picked.
  final ValueChanged<FxLibraryChoice> onSound;

  /// Saves the sound on the board.
  final VoidCallback onSave;

  /// Closes the shelf.
  final VoidCallback onClose;

  @override
  State<BoardShelf> createState() => _BoardShelfState();
}

class _BoardShelfState extends State<BoardShelf> {
  late bool _sounds = widget.sounds;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final swapping = widget.swapping;
    return ColoredBox(
      color: context.soundBoardPalette.shelf,
      child: Column(
        children: [
          SizedBox(
            height: 112,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 36),
              child: Row(
                children: [
                  BoardButton(
                    key: const Key('board_shelf_close'),
                    label: l10n.soundClose,
                    glyph: BoardGlyph.close,
                    glyphSize: 44,
                    picture: true,
                    onTap: widget.onClose,
                  ),
                  Expanded(
                    child: Center(
                      child: swapping != null
                          ? AppText(
                              l10n.boardSwapName(swapping),
                              style: TextStyle(
                                color: context.soundBoardPalette.ink,
                                fontSize: 34,
                                fontWeight: FontWeight.w700,
                              ),
                            )
                          : _Tabs(
                              sounds: _sounds,
                              onPick: (sounds) =>
                                  setState(() => _sounds = sounds),
                            ),
                    ),
                  ),
                  const SizedBox(width: 80),
                ],
              ),
            ),
          ),
          Expanded(
            child: _sounds
                ? _Sounds(
                    current: widget.current.name,
                    guess: widget.guess,
                    canSave: widget.canSave,
                    onSound: widget.onSound,
                    onSave: widget.onSave,
                  )
                : _Pedals(
                    current: widget.current,
                    swapping: swapping != null,
                    fits: widget.fits,
                    chainFull: widget.chainFull,
                    onPedal: widget.onPedal,
                    onSpare: widget.onSpare,
                  ),
          ),
        ],
      ),
    );
  }
}

class _Tabs extends StatelessWidget {
  const new({required this.sounds, required this.onPick});

  final bool sounds;
  final ValueChanged<bool> onPick;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(6),
    decoration: BoxDecoration(
      color: context.soundBoardPalette.disc,
      borderRadius: BorderRadius.circular(44),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (on, label) in [
          (false, context.l10n.boardPedals),
          (true, context.l10n.boardReadySounds),
        ])
          StageTap(
            key: Key('board_shelf_${on ? 'sounds' : 'pedals'}'),
            selected: sounds == on,
            borderRadius: 36,
            onTap: () => onPick(on),
            child: AnimatedContainer(
              duration: boardBack,
              curve: boardEase,
              height: 72,
              padding: const EdgeInsets.symmetric(horizontal: 38),
              decoration: BoxDecoration(
                color: sounds == on
                    ? context.soundBoardPalette.ink
                    : context.soundBoardPalette.inkClear,
                borderRadius: BorderRadius.circular(36),
              ),
              child: Center(
                widthFactor: 1,
                child: BoardTint(
                  color: sounds == on
                      ? context.soundBoardPalette.onInk
                      : context.soundBoardPalette.muted,
                  builder: (context, color) => AppText(
                    label,
                    style: TextStyle(
                      color: color,
                      fontSize: 28,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

class _Pedals extends StatelessWidget {
  const new({
    required this.current,
    required this.swapping,
    required this.fits,
    required this.chainFull,
    required this.onPedal,
    required this.onSpare,
  });

  final ({SoundName name, List<TrackEffect> chain}) current;
  final bool swapping;
  final Map<String, bool> fits;
  final bool chainFull;
  final ValueChanged<ShelfPedal> onPedal;
  final void Function(FxPreset preset, ShelfPedal pedal) onSpare;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final preset = current.name.preset;
    final spares = preset == null || swapping
        ? const <ShelfPedal>[]
        : [
            for (final name in fxSpareModules(preset, current.chain))
              ?shelfPedal(name, preset: preset),
          ];
    final full = fits.isNotEmpty && fits.values.every((fit) => !fit);
    return Stack(
      children: [
        Positioned.fill(
          child: ScrollEdgeFade(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(right: 20),
              children: [
                if (spares.isNotEmpty)
                  _Group(
                    title: l10n.boardAlsoIn(current.name.name ?? preset!.name),
                    pedals: spares,
                    fits: fits,
                    own: true,
                    onTap: (pedal) => onSpare(preset!, pedal),
                  ),
                for (final kind in PedalKind.values)
                  _Group(
                    title: pedalKindName(l10n, kind),
                    pedals: [for (final name in kind.pedals) ?shelfPedal(name)],
                    fits: fits,
                    onTap: onPedal,
                  ),
              ],
            ),
          ),
        ),
        if (full)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: AppText(
              chainFull ? l10n.fxChainFull : l10n.boardFull,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: context.soundBoardPalette.warning,
                fontSize: 26,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    );
  }
}

/// One kind of pedal: its name over two rows of pedals.
class _Group extends StatelessWidget {
  const new({
    required this.title,
    required this.pedals,
    required this.fits,
    required this.onTap,
    this.own = false,
  });

  final String title;
  final List<ShelfPedal> pedals;
  final Map<String, bool> fits;
  final bool own;
  final ValueChanged<ShelfPedal> onTap;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.only(left: 44, right: 34),
    decoration: BoxDecoration(
      border: own
          ? Border(
              right: BorderSide(
                color: context.soundBoardPalette.button,
                width: 2,
              ),
            )
          : null,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 64,
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: AppText(
              title,
              maxLines: 1,
              style: TextStyle(
                color: context.soundBoardPalette.muted,
                fontSize: 30,
                height: 1.3,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 26,
          children: [
            for (var i = 0; i < pedals.length; i += 2)
              Column(
                spacing: 18,
                children: [
                  for (final pedal in pedals.skip(i).take(2))
                    _ShelfButton(
                      key: ValueKey(('board_pedal', pedal.name)),
                      pedal: pedal,
                      // A pedal of the sound that is not on the board is off.
                      off: own,
                      fits: fits[pedal.name] ?? true,
                      onTap: () => onTap(pedal),
                    ),
                ],
              ),
          ],
        ),
      ],
    ),
  );
}

class _ShelfButton extends StatelessWidget {
  const new({
    required this.pedal,
    required this.off,
    required this.fits,
    required this.onTap,
    super.key,
  });

  final ShelfPedal pedal;
  final bool off;
  final bool fits;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final drawn = BoardPedal(
      fx: pedal.entry,
      home: const FxDestination.allTracks(),
      chainOn: !off,
    );
    return BoardTap(
      semanticLabel: fxBlockName(context.l10n, pedal.entry),
      borderRadius: 24,
      shrink: 0.95,
      onTap: fits ? onTap : null,
      child: AnimatedOpacity(
        opacity: fits ? 1 : 0.3,
        duration: const Duration(milliseconds: 200),
        curve: boardEase,
        child: SizedBox(
          width: drawn.kind == FxStompFaceKind.module ? 180 : 248,
          height: 420,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 404),
              child: AspectRatio(
                aspectRatio: drawn.kind.size.aspectRatio,
                child: FittedBox(
                  child: SizedBox.fromSize(
                    size: drawn.kind.size,
                    child: BoardDimmed(
                      off: off,
                      child: BoardPedalArt(pedal: drawn),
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

class _Sounds extends StatefulWidget {
  const new({
    required this.current,
    required this.guess,
    required this.canSave,
    required this.onSound,
    required this.onSave,
  });

  final SoundName current;
  final String guess;
  final bool canSave;
  final ValueChanged<FxLibraryChoice> onSound;
  final VoidCallback onSave;

  @override
  State<_Sounds> createState() => _SoundsState();
}

class _SoundsState extends State<_Sounds> {
  /// The family on show; null is the player's own.
  late String? _family = widget.current.saved != null
      ? null
      : widget.current.preset?.family ?? widget.guess;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final families = context.select<FxCatalogueCubit, List<FxFamily>>(
      (c) => c.state.catalogue?.families ?? const [],
    );
    final mine = context.watch<FxPresetsCubit>().state;
    final family = _family == null
        ? null
        : families
                  .where((each) => each.name == _family || each.slug == _family)
                  .firstOrNull ??
              families.firstOrNull;
    final sounds = family == null
        ? [
            for (final saved in mine)
              (
                name: saved.name,
                choice: FxSavedChoice(saved) as FxLibraryChoice,
                on: widget.current.saved?.id == saved.id,
                pedals: saved.entries,
              ),
          ]
        : [
            for (final preset in family.presets)
              (
                name: preset.name,
                choice: FxRackChoice(preset) as FxLibraryChoice,
                on: widget.current.preset?.id == preset.id,
                pedals: const <TrackEffect>[],
              ),
          ];
    final save = family == null && widget.canSave;
    return Column(
      children: [
        ScrollEdgeFade(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(48, 12, 48, 22),
            child: Row(
              spacing: 8,
              children: [
                for (final each in families)
                  _FamilyChip(
                    key: ValueKey(('board_family', each.name)),
                    label: each.name.replaceFirst(RegExp(r' Rack$'), ''),
                    on: family?.name == each.name,
                    onTap: () => setState(() => _family = each.name),
                  ),
                _FamilyChip(
                  key: const Key('board_family_mine'),
                  label: l10n.boardMine,
                  on: family == null,
                  onTap: () => setState(() => _family = null),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: ScrollEdgeFade(
            axis: Axis.vertical,
            child: GridView.builder(
              key: ValueKey(family?.name),
              padding: const EdgeInsets.fromLTRB(48, 0, 48, 60),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisExtent: 286,
                mainAxisSpacing: 26,
                crossAxisSpacing: 26,
              ),
              itemCount: sounds.length + (save ? 1 : 0),
              itemBuilder: (context, i) {
                if (i == sounds.length) {
                  return _SaveCard(onTap: widget.onSave);
                }
                final (:name, :choice, :on, :pedals) = sounds[i];
                return _SoundCard(
                  key: ValueKey(('board_sound', name)),
                  name: name,
                  on: on,
                  pedals: switch (choice) {
                    FxRackChoice(:final preset) => fxRackEntries(
                      preset,
                      onlyEnabled: true,
                    ),
                    _ => pedals,
                  },
                  onTap: () => widget.onSound(choice),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _FamilyChip extends StatelessWidget {
  const new({
    required this.label,
    required this.on,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => StageTap(
    selected: on,
    borderRadius: 38,
    onTap: onTap,
    child: Container(
      height: 76,
      padding: const EdgeInsets.symmetric(horizontal: 32),
      decoration: BoxDecoration(
        color: on
            ? context.soundBoardPalette.shelfTab
            : context.soundBoardPalette.shelfTabClear,
        borderRadius: BorderRadius.circular(38),
      ),
      child: Center(
        widthFactor: 1,
        child: AppText(
          label,
          maxLines: 1,
          style: TextStyle(
            color: on
                ? context.soundBoardPalette.ink
                : context.soundBoardPalette.muted,
            fontSize: 28,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
  );
}

class _SoundCard extends StatelessWidget {
  const new({
    required this.name,
    required this.on,
    required this.pedals,
    required this.onTap,
    super.key,
  });

  final String name;
  final bool on;
  final List<TrackEffect> pedals;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => BoardTap(
    selected: on,
    semanticLabel: name,
    borderRadius: 26,
    shrink: 0.97,
    color: context.soundBoardPalette.card,
    pressedColor: context.soundBoardPalette.cardPressed,
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 26),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        border: on
            ? Border.all(color: context.soundBoardPalette.ink, width: 4)
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          AppText(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.soundBoardPalette.ink,
              fontSize: 32,
              height: 1.2,
              fontWeight: FontWeight.w700,
            ),
          ),
          SizedBox(
            height: 164,
            child: Row(
              spacing: 8,
              children: [
                for (final fx in pedals)
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 66),
                      child: BoardThumb(fx: fx, width: 66, height: 150),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _SaveCard extends StatelessWidget {
  const new({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => BoardTap(
    key: const Key('board_save'),
    borderRadius: 26,
    shrink: 0.97,
    pressedColor: context.soundBoardPalette.cardPressed,
    onTap: onTap,
    child: DashedOutline(
      color: context.soundBoardPalette.dashes,
      radius: 26,
      width: 3,
      child: SizedBox.expand(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 16,
          children: [
            BoardGlyphView(
              glyph: BoardGlyph.save,
              color: context.soundBoardPalette.label,
              size: 48,
            ),
            AppText(
              context.l10n.boardSaveSound,
              style: TextStyle(
                color: context.soundBoardPalette.ink,
                fontSize: 32,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
