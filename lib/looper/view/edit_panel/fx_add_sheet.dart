import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_labels.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/fx/fx_library_additions.dart';
import 'package:segno/looper/view/fx/fx_thumb.dart';
import 'package:segno/theme/theme.dart';

/// The add sheet (SEG-233, `FxAddRack`, `FxAddSingle`): the families at the
/// left, the chosen family's sounds at the right, and a footer that says
/// what is playing, with Cancel and Keep.
///
/// A tap on a sound plays it on the chain, in place of nothing, until Keep
/// adds it or Cancel takes it away. The sheet keeps one size whatever is
/// chosen: its frame is fixed to the screen and the footer line is always
/// there.
///
/// Named after a [rack] (`FxAddToRack`), it lists Single effects only, and
/// the pick plays and lands at the rack's end. Each saved sound has a ⋯
/// with Rename and Delete (`FxMySounds`); Delete asks first.
class FxAddSheet extends StatefulWidget {
  /// Creates an [FxAddSheet].
  const new({required this.destination, this.rack, super.key});

  /// The chain the sound is added to.
  final FxDestination destination;

  /// The rack the effect is added into, or null for the chain.
  final String? rack;

  @override
  State<FxAddSheet> createState() => _FxAddSheetState();
}

/// Which list the sheet shows: My sounds, Single effects, or a family.
sealed class _Shelf {
  const new();
}

final class _Saved extends _Shelf {
  const new();
}

final class _Singles extends _Shelf {
  const new();
}

final class _Family extends _Shelf {
  const new(this.family);
  final FxFamily family;
}

class _FxAddSheetState extends State<FxAddSheet> {
  _Shelf? _shelf;

  /// What the player tapped last.
  FxLibraryChoice? _chosen;

  bool _keeping = false;

  /// The saved sound whose ⋯ was tapped last, and whether its menu is open.
  String? _menuFor;
  bool _menuOpen = false;

  /// Where the open ⋯ is, for its menu.
  final LayerLink _menuLink = LayerLink();

  late final FxCubit _fx = context.read<FxCubit>();

  FxAddress get _address => widget.destination.address!;

  FxCatalogue get _catalogue =>
      context.read<FxCatalogueCubit>().state.catalogue ?? FxCatalogue.empty;

  @override
  void initState() {
    super.initState();
    _weigh(context.read<FxPresetsCubit>().state);
  }

  void _weigh(List<FxUserPreset> saved) => _fx.weighAdditions(
    _address,
    readFxChain(context, _address),
    fxLibraryAdditions(_catalogue, saved),
  );

  Future<void> _choose(FxLibraryChoice choice) async {
    setState(() => _chosen = choice);
    if (!fxCanTest(context.read<LooperBloc>().state, _address)) return;
    await tryFxChoice(
      context,
      destination: widget.destination,
      choice: choice,
      rack: widget.rack,
    );
  }

  Future<void> _cancel() async {
    await _fx.stopTrial();
    if (mounted) context.read<StageEditCubit>().stopAdding();
  }

  Future<void> _keep() async {
    final choice = _chosen;
    if (choice == null || _keeping) return;
    setState(() => _keeping = true);
    final edits = context.read<StageEditCubit>();
    if (widget.rack case final rack?) {
      final result = await _fx.appendToRack(_address, rack, choice);
      if (!result.committed) unawaited(_fx.stopTrial());
      if (mounted) notifyFxEditResult(context, result);
    } else {
      await keepFxChoice(
        context,
        destination: widget.destination,
        entries: readFxChain(context, _address),
        choice: choice,
      );
    }
    if (!mounted) return;
    setState(() => _keeping = false);
    edits.stopAdding();
  }

  void _openMenu(String id) => setState(() {
    _menuFor = id;
    _menuOpen = true;
  });

  void _closeMenu() => setState(() => _menuOpen = false);

  /// Renames [preset] with the console keyboard. A name another saved sound
  /// has is said at the field, and the old name stays.
  Future<void> _rename(FxUserPreset preset) async {
    _closeMenu();
    final l10n = context.l10n;
    final presets = context.read<FxPresetsCubit>();
    await showConsoleRenameSheet(
      context,
      title: l10n.fxRenameSoundTitle,
      subtitle: preset.name,
      current: preset.name,
      fieldLabel: l10n.fxPresetNameField,
      onSave: (name) async {
        final taken = fxPresetNamed(presets.state, name);
        if (taken != null && taken.id != preset.id) {
          return l10n.fxSoundNameTaken;
        }
        await presets.rename(preset.id, name);
        return null;
      },
    );
  }

  /// Deletes [preset] once asked. Chains that use it keep their effects; a
  /// trial of it stops, as it is no longer there to keep.
  Future<void> _delete(FxUserPreset preset) async {
    _closeMenu();
    final presets = context.read<FxPresetsCubit>();
    final sure = await showFxDeleteSoundAsk(context, name: preset.name);
    if (!sure || !mounted) return;
    if (_chosen case FxSavedChoice(preset: FxUserPreset(:final id))
        when id == preset.id) {
      setState(() => _chosen = null);
      unawaited(_fx.stopTrial());
    }
    try {
      await presets.remove(preset.id);
    } on Object {
      if (mounted) showStorageFailed(context, AppNoticeId.fxPreset);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final catalogue = context.select<FxCatalogueCubit, FxCatalogue>(
      (c) => c.state.catalogue ?? FxCatalogue.empty,
    );
    final saved = context.watch<FxPresetsCubit>().state;
    final fits = context.select<FxCubit, Map<String, bool>>(
      (c) => c.state.fitsRoom,
    );
    final trying = context.select<FxCubit, FxLibraryChoice?>(
      (c) => c.state.trying,
    );
    final chain = watchFxChain(context, _address);
    final freeSlots = kTrackEffectMax - chain.length;
    final target = watchFxDestinationName(context, widget.destination);
    final rack = widget.rack;
    final rackName = rack == null
        ? null
        : fxChainGroups(chain)
              .where((g) => g.rack?.id == rack)
              .firstOrNull
              ?.rack
              ?.name;
    // A rack takes Single effects only.
    final shelf = rack != null
        ? const _Singles()
        : _shelf ??
              (catalogue.families.isEmpty
                  ? const _Singles()
                  : _Family(catalogue.families.first));
    final menuFor = saved.where((p) => p.id == _menuFor).firstOrNull;
    final chosen = _chosen;
    return BlocListener<FxPresetsCubit, List<FxUserPreset>>(
      listener: (_, saved) => _weigh(saved),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            key: const Key('fx_add_sheet'),
            padding: const EdgeInsets.fromLTRB(42, 34, 42, 30),
            decoration: BoxDecoration(
              color: context.stagePalette.panel,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: context.stagePalette.sheetEdge,
                width: 2,
              ),
              boxShadow: [
                BoxShadow(
                  color: context.stagePalette.panelShadow,
                  offset: const Offset(0, 30),
                  blurRadius: 80,
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  spacing: 18,
                  children: [
                    Flexible(
                      child: AppText(
                        l10n.fxAddTo(rackName ?? target),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.stagePalette.ink,
                          fontSize: 44,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    AppText(
                      l10n.fxAddHint,
                      style: TextStyle(
                        color: context.stagePalette.muted,
                        fontSize: 24,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 26),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 36,
                    children: [
                      SizedBox(
                        width: 380,
                        child: ListView(
                          children: [
                            if (rack == null)
                              _ShelfRow(
                                key: const Key('fx_add_saved'),
                                name: l10n.fxMySounds,
                                count: saved.length,
                                picture:
                                    'assets/images/selector/my-presets.png',
                                selected: shelf is _Saved,
                                onTap: () =>
                                    setState(() => _shelf = const _Saved()),
                              ),
                            _ShelfRow(
                              key: const Key('fx_add_singles'),
                              name: l10n.fxSingleEffects,
                              count: fxSingleTypes.length,
                              picture: 'assets/images/selector/singlefx.png',
                              selected: shelf is _Singles,
                              onTap: () =>
                                  setState(() => _shelf = const _Singles()),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                              child: Divider(
                                color: context.stagePalette.listEdge,
                                thickness: 2,
                                height: 2,
                              ),
                            ),
                            if (rack == null)
                              for (final family in catalogue.families)
                                _ShelfRow(
                                  key: ValueKey(('fx_add_family', family.slug)),
                                  name: family.name,
                                  count: family.presets.length,
                                  picture: family.selectorAsset,
                                  selected:
                                      shelf is _Family &&
                                      shelf.family == family,
                                  onTap: () =>
                                      setState(() => _shelf = _Family(family)),
                                ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: switch (shelf) {
                          _Saved() => _SoundGrid(
                            empty: l10n.fxNoSavedSounds,
                            sounds: [
                              for (final preset in saved)
                                _Sound(
                                  key: fxSavedKey(preset),
                                  choice: FxSavedChoice(preset),
                                  name: preset.name,
                                  modules: preset.entries,
                                  rackArt: preset.art,
                                  id: preset.id,
                                ),
                            ],
                            chosen: chosen,
                            trying: trying,
                            fits: fits,
                            freeSlots: freeSlots,
                            onTap: (c) => unawaited(_choose(c)),
                            onMore: _openMenu,
                            menuFor: _menuFor,
                            menuOpen: _menuOpen,
                            menuLink: _menuLink,
                          ),
                          _Singles() => _SingleColumns(
                            chosen: chosen,
                            fits: fits,
                            freeSlots: freeSlots,
                            onTap: (c) => unawaited(_choose(c)),
                          ),
                          _Family(:final family) => _SoundGrid(
                            sounds: [
                              for (final preset in family.presets)
                                _Sound(
                                  key: fxRackPresetKey(family, preset),
                                  choice: FxRackChoice(preset),
                                  name: preset.name,
                                  modules: fxRackEntries(preset),
                                  rackArt: family.slug,
                                ),
                            ],
                            chosen: chosen,
                            trying: trying,
                            fits: fits,
                            freeSlots: freeSlots,
                            onTap: (c) => unawaited(_choose(c)),
                          ),
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Divider(
                  color: context.stagePalette.listEdge,
                  thickness: 2,
                  height: 2,
                ),
                const SizedBox(height: 22),
                SizedBox(
                  height: 64,
                  child: Row(
                    spacing: 16,
                    children: [
                      Expanded(
                        child: _Footer(
                          name: chosen == null
                              ? null
                              : fxChoiceName(l10n, chosen),
                          target: target,
                          rack: rackName,
                          playing: chosen != null && trying == chosen,
                        ),
                      ),
                      _SheetButton(
                        key: const Key('fx_add_cancel'),
                        label: l10n.cancel,
                        onTap: () => unawaited(_cancel()),
                      ),
                      _SheetButton(
                        key: const Key('fx_add_keep'),
                        label: l10n.fxKeep,
                        primary: true,
                        onTap: chosen == null || _keeping
                            ? null
                            : () => unawaited(_keep()),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (_menuOpen)
            Positioned.fill(
              left: -400,
              top: -400,
              right: -400,
              bottom: -400,
              child: GestureDetector(
                key: const Key('fx_sound_menu_scrim'),
                behavior: HitTestBehavior.opaque,
                onTap: _closeMenu,
              ),
            ),
          // The menu fades and grows from its arrow under the ⋯ (160 ms) and
          // closes in 120 ms; with reduced motion it fades.
          Positioned(
            left: 0,
            top: 0,
            child: CompositedTransformFollower(
              link: _menuLink,
              showWhenUnlinked: false,
              targetAnchor: Alignment.bottomCenter,
              offset: const Offset(-_SoundMenu.arrowCenter, 36),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 160),
                reverseDuration: const Duration(milliseconds: 120),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeOut,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: MediaQuery.disableAnimationsOf(context)
                      ? child
                      : ScaleTransition(
                          scale: Tween<double>(
                            begin: 0.94,
                            end: 1,
                          ).animate(animation),
                          alignment: const Alignment(-0.36, -1),
                          child: child,
                        ),
                ),
                child: _menuOpen && menuFor != null
                    ? _SoundMenu(
                        key: ValueKey(('fx_sound_menu', menuFor.id)),
                        onRename: () => unawaited(_rename(menuFor)),
                        onDelete: () => unawaited(_delete(menuFor)),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A row of the families list: its illustration, a name and how many sounds
/// it holds; the chosen one white.
class _ShelfRow extends StatelessWidget {
  const new({
    required this.name,
    required this.count,
    required this.picture,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String name;
  final int count;

  /// The shelf's illustration in the catalogue package.
  final String picture;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => StageTap(
    row: true,
    semanticLabel: name,
    selected: selected,
    borderRadius: 12,
    onTap: onTap,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      height: 60,
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.fromLTRB(10, 0, 18, 0),
      decoration: BoxDecoration(
        color: selected ? context.stagePalette.ink : context.stagePalette.clear,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        spacing: 14,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.asset(
              picture,
              package: FxCatalogueLoader.package,
              width: 76,
              height: 42,
              fit: BoxFit.cover,
              excludeFromSemantics: true,
              errorBuilder: (_, _, _) => const SizedBox(width: 76, height: 42),
            ),
          ),
          Expanded(
            child: FitText(
              name,
              style: TextStyle(
                color: selected
                    ? context.stagePalette.band
                    : context.stagePalette.ink,
                fontSize: 28,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          AppText(
            '$count',
            style: TextStyle(
              color: selected
                  ? context.stagePalette.band
                  : context.stagePalette.dim,
              fontSize: 22,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    ),
  );
}

/// One sound in a list: its choice, name and the modules it is built of.
@immutable
class _Sound {
  const new({
    required this.key,
    required this.choice,
    required this.name,
    required this.modules,
    this.rackArt,
    this.id,
  });

  final String key;
  final FxLibraryChoice choice;
  final String name;
  final List<TrackEffect> modules;

  /// The artwork of the rack it is or was saved from, or null.
  final String? rackArt;

  /// Its picture: its rack's footswitch, or its first effect's pedal.
  FxArt? get art {
    final first = modules.firstOrNull;
    final slug = rackArt ?? first?.rack?.art;
    if (slug != null) return FxRackPicture(slug);
    return first == null ? null : fxEntryArt(first, live: false);
  }

  /// A saved sound's id, which its ⋯ names.
  final String? id;
}

/// Why a sound of [needed] modules cannot be added: the chain has no slot
/// left for them, or the engine no room ([fits] false); null when it can.
String? _offReason(
  AppLocalizations l10n, {
  required int needed,
  required int freeSlots,
  required bool fits,
}) {
  if (needed > freeSlots) return l10n.fxChainFull;
  if (!fits) return l10n.fxNotEnoughProcessing;
  return null;
}

/// Racks and saved sounds, two to a row.
class _SoundGrid extends StatelessWidget {
  const new({
    required this.sounds,
    required this.chosen,
    required this.trying,
    required this.fits,
    required this.freeSlots,
    required this.onTap,
    this.empty,
    this.onMore,
    this.menuFor,
    this.menuOpen = false,
    this.menuLink,
  });

  final List<_Sound> sounds;
  final FxLibraryChoice? chosen;
  final FxLibraryChoice? trying;
  final Map<String, bool> fits;
  final int freeSlots;
  final ValueChanged<FxLibraryChoice> onTap;
  final String? empty;

  /// A tap on a saved sound's ⋯, by its id; null for sounds with none.
  final ValueChanged<String>? onMore;

  /// The saved sound whose menu opened last, and whether it is open.
  final String? menuFor;
  final bool menuOpen;

  /// Where that sound's ⋯ is, for its menu.
  final LayerLink? menuLink;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (sounds.isEmpty && empty != null) {
      return Padding(
        padding: const EdgeInsets.only(top: 18),
        child: AppText(
          empty!,
          style: TextStyle(color: context.stagePalette.muted, fontSize: 24),
        ),
      );
    }
    final more = onMore;
    // A rack's picture is wide; one width keeps the names in a line.
    final artWidth = sounds.any((s) => s.art is FxRackPicture) ? 100.0 : 48.0;
    return GridView.builder(
      // Saved sounds have a ⋯ and the board's 84 high rows.
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisExtent: more == null ? 82 : 84,
        mainAxisSpacing: more == null ? 12 : 10,
        crossAxisSpacing: more == null ? 18 : 16,
      ),
      itemCount: sounds.length,
      itemBuilder: (context, i) {
        final sound = sounds[i];
        final off = _offReason(
          l10n,
          needed: sound.modules.length,
          freeSlots: freeSlots,
          fits: fits[sound.key] ?? false,
        );
        return _SoundRow(
          key: ValueKey(('fx_add_sound', sound.key)),
          art: sound.art,
          artWidth: artWidth,
          name: sound.name,
          sub:
              off ??
              [
                for (final fx in sound.modules)
                  if (fx.enabled) fxBlockName(l10n, fx),
              ].join(' · '),
          off: off != null,
          chosen: sound.choice == chosen,
          playing: sound.choice == trying,
          onTap: () => onTap(sound.choice),
          onMore: more == null || sound.id == null
              ? null
              : () => more(sound.id!),
          moreOpen: menuOpen && sound.id == menuFor,
          menuLink: sound.id == menuFor ? menuLink : null,
        );
      },
    );
  }
}

/// A sound: its picture, its name over its modules, sky when chosen, with
/// bars while it plays.
class _SoundRow extends StatelessWidget {
  const new({
    required this.art,
    required this.artWidth,
    required this.name,
    required this.sub,
    required this.off,
    required this.chosen,
    required this.playing,
    required this.onTap,
    this.onMore,
    this.moreOpen = false,
    this.menuLink,
    super.key,
  });

  final FxArt? art;
  final double artWidth;
  final String name;
  final String sub;
  final bool off;
  final bool chosen;
  final bool playing;
  final VoidCallback onTap;

  /// Opens the sound's menu; null for a sound with no ⋯.
  final VoidCallback? onMore;

  /// Whether its menu is open.
  final bool moreOpen;

  /// Set on the row whose ⋯ the menu hangs from.
  final LayerLink? menuLink;

  @override
  Widget build(BuildContext context) => StageTap(
    row: true,
    semanticLabel: '$name, $sub',
    selected: chosen,
    borderRadius: 12,
    onTap: off ? null : onTap,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      padding: EdgeInsets.fromLTRB(16, 0, onMore == null ? 22 : 14, 0),
      decoration: BoxDecoration(
        color: chosen
            ? context.stagePalette.skyGround
            : context.stagePalette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: chosen
              ? context.stagePalette.sky
              : context.stagePalette.listEdge,
          width: 2,
        ),
      ),
      child: Row(
        children: [
          FxThumb(art: art, width: artWidth, height: 62, off: off),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppText(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: off
                        ? context.stagePalette.faintText
                        : context.stagePalette.ink,
                    fontSize: onMore == null ? 28 : 26,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                AppText(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: off
                        ? context.stagePalette.faintText
                        : context.stagePalette.dim,
                    fontSize: onMore == null ? 20 : 19,
                  ),
                ),
              ],
            ),
          ),
          if (playing) const _PlayingBars(),
          if (onMore case final more?) ...[
            const SizedBox(width: 14),
            _SoundMore(
              name: name,
              lit: chosen || moreOpen,
              onTap: more,
              link: menuLink,
            ),
          ],
        ],
      ),
    ),
  );
}

/// The four sky bars a playing sound shows.
class _PlayingBars extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.end,
    spacing: 4,
    children: [
      for (final h in const [14.0, 24.0, 18.0, 22.0])
        Container(
          width: 5,
          height: h,
          decoration: BoxDecoration(
            color: context.stagePalette.sky,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
    ],
  );
}

/// The engine's seven single effects, under their kinds, in three columns.
class _SingleColumns extends StatelessWidget {
  const new({
    required this.chosen,
    required this.fits,
    required this.freeSlots,
    required this.onTap,
  });

  final FxLibraryChoice? chosen;
  final Map<String, bool> fits;
  final int freeSlots;
  final ValueChanged<FxLibraryChoice> onTap;

  /// Each column's kinds and their effects, as the board sets them out.
  static const List<List<(_Kind, List<TrackEffectType>)>> columns = [
    [
      (_Kind.drive, [TrackEffectType.drive]),
      (_Kind.modulation, [TrackEffectType.tremolo]),
    ],
    [
      (_Kind.delay, [TrackEffectType.delay, TrackEffectType.echo]),
      (_Kind.reverb, [TrackEffectType.reverb]),
    ],
    [
      (_Kind.pitch, [TrackEffectType.octaver]),
      (_Kind.filter, [TrackEffectType.filter]),
    ],
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SingleChildScrollView(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 18,
        children: [
          for (final column in columns)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, (kind, types)) in column.indexed) ...[
                    Padding(
                      padding: EdgeInsets.only(top: i == 0 ? 0 : 26, bottom: 8),
                      child: AppText(
                        kind.label(l10n).toUpperCase(),
                        style: TextStyle(
                          color: context.stagePalette.faintText,
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.6,
                        ),
                      ),
                    ),
                    for (final (j, type) in types.indexed)
                      if (fxSingleTypes.contains(type))
                        Padding(
                          padding: EdgeInsets.only(top: j == 0 ? 0 : 8),
                          child: _SingleChip(
                            key: ValueKey(('fx_add_single', type.name)),
                            art: fxEntryArt(
                              BuiltInEffect(type: type),
                              live: false,
                            ),
                            name: l10n.effectTypeLabel(type),
                            off: _offReason(
                              l10n,
                              needed: 1,
                              freeSlots: freeSlots,
                              fits: fits[fxSingleKey(type)] ?? false,
                            ),
                            chosen: chosen == FxSingleChoice(type),
                            onTap: () => onTap(FxSingleChoice(type)),
                          ),
                        ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

enum _Kind {
  drive,
  modulation,
  delay,
  reverb,
  pitch,
  filter;

  String label(AppLocalizations l10n) => switch (this) {
    drive => l10n.fxCategoryDrive,
    modulation => l10n.fxCategoryModulation,
    delay => l10n.fxCategoryDelay,
    reverb => l10n.fxCategoryReverb,
    pitch => l10n.fxCategoryPitch,
    filter => l10n.fxCategoryFilter,
  };
}

/// One single effect: its pedal, its name, and why it cannot be added when
/// it cannot.
class _SingleChip extends StatelessWidget {
  const new({
    required this.art,
    required this.name,
    required this.off,
    required this.chosen,
    required this.onTap,
    super.key,
  });

  final FxArt? art;
  final String name;
  final String? off;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Opacity(
    // The board dims a sound that cannot be added to 45%.
    opacity: off == null ? 1 : 0.45,
    child: StageTap(
      semanticLabel: off == null ? name : '$name, $off',
      selected: chosen,
      borderRadius: 10,
      onTap: off == null ? onTap : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        height: 68,
        padding: const EdgeInsets.fromLTRB(14, 0, 18, 0),
        decoration: BoxDecoration(
          color: chosen
              ? context.stagePalette.skyGround
              : context.stagePalette.clear,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: chosen
                ? context.stagePalette.sky
                : context.stagePalette.listEdge,
            width: 2,
          ),
        ),
        child: Row(
          spacing: 14,
          children: [
            FxThumb(art: art, width: 40, height: 52),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppText(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.stagePalette.ink,
                      fontSize: 23,
                      fontWeight: FontWeight.w700,
                      height: 1.1,
                    ),
                  ),
                  if (off case final off?)
                    AppText(
                      off,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.stagePalette.muted,
                        fontSize: 17,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The footer line: what is playing and where, or that nothing is yet.
/// Always one line high, so the sheet keeps its size.
class _Footer extends StatelessWidget {
  const new({
    required this.name,
    required this.target,
    required this.playing,
    this.rack,
  });

  final String? name;
  final String target;
  final bool playing;

  /// The rack the effect plays at the end of, or null for the chain.
  final String? rack;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = this.name;
    final sentence = name == null
        ? l10n.fxPickASound
        : playing
        ? rack != null
              ? l10n.fxPlayingAtEndOf(name, rack!)
              : l10n.fxPlayingOn(name, target)
        : name;
    final at = name == null ? -1 : sentence.indexOf(name);
    return Row(
      spacing: 16,
      children: [
        AnimatedOpacity(
          duration: const Duration(milliseconds: 160),
          opacity: playing ? 1 : 0,
          child: SizedBox.square(
            dimension: 14,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: context.stagePalette.sky,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
        Expanded(
          child: AppText.rich(
            key: const Key('fx_add_status'),
            TextSpan(
              style: TextStyle(color: context.stagePalette.muted, fontSize: 28),
              children: at < 0
                  ? [TextSpan(text: sentence)]
                  : [
                      TextSpan(text: sentence.substring(0, at)),
                      TextSpan(
                        text: name,
                        style: TextStyle(
                          color: context.stagePalette.ink,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      TextSpan(text: sentence.substring(at + name!.length)),
                    ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// Cancel and Keep: 64 high, Keep white.
class _SheetButton extends StatelessWidget {
  const new({
    required this.label,
    required this.onTap,
    this.primary = false,
    super.key,
  });

  final String label;
  final VoidCallback? onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) => StageTap(
    semanticLabel: label,
    borderRadius: 12,
    onTap: onTap,
    child: AnimatedOpacity(
      duration: const Duration(milliseconds: 160),
      opacity: onTap == null ? 0.4 : 1,
      child: Container(
        height: 64,
        constraints: const BoxConstraints(minWidth: 144),
        padding: const EdgeInsets.symmetric(horizontal: 28),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: primary
              ? context.stagePalette.ink
              : context.stagePalette.clear,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: primary
                ? context.stagePalette.ink
                : context.stagePalette.sheetEdge,
            width: 2,
          ),
        ),
        child: AppText(
          label,
          style: TextStyle(
            color: primary
                ? context.stagePalette.band
                : context.stagePalette.ink,
            fontSize: 28,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    ),
  );
}

/// A saved sound's ⋯: 56 square, sky while the sound is chosen or its menu
/// is open.
class _SoundMore extends StatelessWidget {
  const new({
    required this.name,
    required this.lit,
    required this.onTap,
    required this.link,
  });

  final String name;
  final bool lit;
  final VoidCallback onTap;

  /// Set when the menu hangs from this ⋯.
  final LayerLink? link;

  @override
  Widget build(BuildContext context) {
    final box = StageTap(
      key: ValueKey(('fx_sound_more', name)),
      semanticLabel: context.l10n.fxSoundOptions(name),
      borderRadius: 12,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        width: 56,
        height: 56,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: lit
              ? context.stagePalette.skyBlock
              : context.stagePalette.soundMore,
          borderRadius: BorderRadius.circular(12),
        ),
        child: AppText(
          '⋯',
          style: TextStyle(
            color: lit ? context.stagePalette.sky : context.stagePalette.muted,
            fontSize: 28,
            fontWeight: FontWeight.w800,
            height: 1,
          ),
        ),
      ),
    );
    final link = this.link;
    return link == null
        ? box
        : CompositedTransformTarget(link: link, child: box);
  }
}

/// A saved sound's menu (`FxMySounds`): Rename and Delete, under its ⋯.
class _SoundMenu extends StatelessWidget {
  const new({required this.onRename, required this.onDelete, super.key});

  final VoidCallback onRename;
  final VoidCallback onDelete;

  /// The menu's width.
  static const double width = 360;

  /// Where the arrow's middle sits from the menu's left.
  static const double arrowCenter = 116;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          key: const Key('fx_sound_menu'),
          width: width,
          padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 10),
          decoration: BoxDecoration(
            color: context.stagePalette.popover,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: context.stagePalette.popoverEdge,
              width: 2,
            ),
            boxShadow: [
              BoxShadow(
                color: context.stagePalette.softShadow,
                offset: const Offset(0, 12),
                blurRadius: 36,
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              EditOptionRow(
                key: const Key('fx_sound_rename'),
                label: l10n.fxSoundRename,
                onTap: onRename,
              ),
              EditOptionRow(
                key: const Key('fx_sound_delete'),
                label: l10n.fxSoundDelete,
                last: true,
                destructive: true,
                onTap: onDelete,
              ),
            ],
          ),
        ),
        // The arrow up to the ⋯.
        Positioned(
          left: arrowCenter - 15,
          top: -15,
          child: Transform.rotate(
            angle: 0.7853981633974483,
            child: Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: context.stagePalette.popover,
                border: Border(
                  left: BorderSide(
                    color: context.stagePalette.popoverEdge,
                    width: 2,
                  ),
                  top: BorderSide(
                    color: context.stagePalette.popoverEdge,
                    width: 2,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Asks before the saved sound [name] is deleted (`FxMySoundsDelete`).
/// Answers whether to delete it.
Future<bool> showFxDeleteSoundAsk(
  BuildContext context, {
  required String name,
}) async {
  final reduced = MediaQuery.disableAnimationsOf(context);
  final sure = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: context.l10n.cancel,
    barrierColor: context.stagePalette.askScrim,
    transitionDuration: const Duration(milliseconds: 160),
    pageBuilder: (_, _, _) => _DeleteSoundAsk(name: name),
    transitionBuilder: (context, animation, _, child) {
      final eased = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOut,
        reverseCurve: Curves.easeOut.flipped,
      );
      return FadeTransition(
        opacity: eased,
        child: reduced
            ? child
            : ScaleTransition(
                scale: Tween<double>(begin: 0.94, end: 1).animate(eased),
                child: child,
              ),
      );
    },
  );
  return sure ?? false;
}

/// The delete question: its title, what deleting does, Cancel and Delete.
class _DeleteSoundAsk extends StatelessWidget {
  const new({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Center(
      child: Material(
        type: MaterialType.transparency,
        child: Container(
          key: const Key('fx_delete_sound'),
          width: 800,
          padding: const EdgeInsets.fromLTRB(44, 40, 44, 34),
          decoration: BoxDecoration(
            color: context.stagePalette.ask,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: context.stagePalette.popoverEdge,
              width: 2,
            ),
            boxShadow: [
              BoxShadow(
                color: context.stagePalette.softShadow,
                offset: const Offset(0, 14),
                blurRadius: 40,
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 22,
            children: [
              AppText(
                l10n.fxDeleteSoundTitle(name),
                style: TextStyle(
                  color: context.stagePalette.ink,
                  fontSize: 38,
                  fontWeight: FontWeight.w800,
                ),
              ),
              AppText(
                l10n.fxDeleteSoundBody,
                style: TextStyle(
                  color: context.stagePalette.muted,
                  fontSize: 26,
                  height: 1.4,
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  spacing: 16,
                  children: [
                    _AskButton(
                      key: const Key('fx_delete_sound_cancel'),
                      label: l10n.cancel,
                      onTap: () => Navigator.of(context).pop(false),
                    ),
                    _AskButton(
                      key: const Key('fx_delete_sound_confirm'),
                      label: l10n.fxSoundDelete,
                      destructive: true,
                      onTap: () => Navigator.of(context).pop(true),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A button of the delete question, as `FxMySoundsDelete` draws it: 64
/// high, the way out outlined and the deleting one in the app's destructive
/// tone (the surface's rec fill, a white label).
class _AskButton extends StatelessWidget {
  const new({
    required this.label,
    required this.onTap,
    this.destructive = false,
    super.key,
  });

  final String label;

  /// Whether it is the button that deletes, rather than the way out.
  final bool destructive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return StageTap(
      semanticLabel: label,
      borderRadius: 14,
      onTap: onTap,
      child: Container(
        height: 64,
        padding: const EdgeInsets.symmetric(horizontal: 30),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: destructive ? surface.rec : context.stagePalette.clear,
          borderRadius: BorderRadius.circular(14),
          border: destructive
              ? null
              : Border.all(color: context.stagePalette.sheetEdge, width: 2),
        ),
        child: AppText(
          label,
          style: TextStyle(
            color: destructive ? surface.onAccent : context.stagePalette.soft,
            fontSize: 24,
            fontWeight: destructive ? FontWeight.w800 : FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
