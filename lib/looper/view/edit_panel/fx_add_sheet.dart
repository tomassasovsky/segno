import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_labels.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/fx/fx_library_additions.dart';
import 'package:segno/theme/theme.dart';

/// The add sheet (SEG-233, `FxAddRack`, `FxAddSingle`): the families at the
/// left, the chosen family's sounds at the right, and a footer that says
/// what is playing, with Cancel and Keep.
///
/// A tap on a sound plays it on the chain, in place of nothing, until Keep
/// adds it or Cancel takes it away. The sheet keeps one size whatever is
/// chosen: its frame is fixed to the screen and the footer line is always
/// there.
class FxAddSheet extends StatefulWidget {
  /// Creates an [FxAddSheet].
  const new({required this.destination, super.key});

  /// The chain the sound is added to.
  final FxDestination destination;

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
    final result = await _fx.tryChoice(
      _address,
      choice,
      placement: widget.destination.defaultPlacement,
    );
    if (mounted) notifyFxEditResult(context, result);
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
    await keepFxChoice(
      context,
      destination: widget.destination,
      entries: readFxChain(context, _address),
      choice: choice,
    );
    if (!mounted) return;
    setState(() => _keeping = false);
    edits.stopAdding();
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
    final shelf =
        _shelf ??
        (catalogue.families.isEmpty
            ? const _Singles()
            : _Family(catalogue.families.first));
    final chosen = _chosen;
    return BlocListener<FxPresetsCubit, List<FxUserPreset>>(
      listener: (_, saved) => _weigh(saved),
      child: Container(
        key: const Key('fx_add_sheet'),
        padding: const EdgeInsets.fromLTRB(42, 34, 42, 30),
        decoration: BoxDecoration(
          color: StagePalette.panel,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: StagePalette.sheetEdge, width: 2),
          boxShadow: const [
            BoxShadow(
              color: StagePalette.panelShadow,
              offset: Offset(0, 30),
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
                    l10n.fxAddTo(target),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: StagePalette.ink,
                      fontSize: 44,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                AppText(
                  l10n.fxAddHint,
                  style: const TextStyle(
                    color: StagePalette.muted,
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
                        _ShelfRow(
                          key: const Key('fx_add_saved'),
                          name: l10n.fxMySounds,
                          count: saved.length,
                          selected: shelf is _Saved,
                          onTap: () => setState(() => _shelf = const _Saved()),
                        ),
                        _ShelfRow(
                          key: const Key('fx_add_singles'),
                          name: l10n.fxSingleEffects,
                          count: fxSingleTypes.length,
                          selected: shelf is _Singles,
                          onTap: () =>
                              setState(() => _shelf = const _Singles()),
                        ),
                        const Padding(
                          padding: EdgeInsets.fromLTRB(14, 6, 14, 10),
                          child: Divider(
                            color: StagePalette.listEdge,
                            thickness: 2,
                            height: 2,
                          ),
                        ),
                        for (final family in catalogue.families)
                          _ShelfRow(
                            key: ValueKey(('fx_add_family', family.slug)),
                            name: family.name,
                            count: family.presets.length,
                            selected:
                                shelf is _Family && shelf.family == family,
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
                            ),
                        ],
                        chosen: chosen,
                        trying: trying,
                        fits: fits,
                        freeSlots: freeSlots,
                        onTap: (c) => unawaited(_choose(c)),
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
            const Divider(
              color: StagePalette.listEdge,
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
                      name: chosen == null ? null : fxChoiceName(l10n, chosen),
                      target: target,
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
    );
  }
}

/// A row of the families list: a name and how many sounds it holds; the
/// chosen one white.
class _ShelfRow extends StatelessWidget {
  const new({
    required this.name,
    required this.count,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String name;
  final int count;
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
      padding: const EdgeInsets.symmetric(horizontal: 22),
      decoration: BoxDecoration(
        color: selected ? StagePalette.ink : StagePalette.clear,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Expanded(
            child: AppText(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: selected ? StagePalette.band : StagePalette.ink,
                fontSize: 28,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          AppText(
            '$count',
            style: TextStyle(
              color: selected ? StagePalette.band : StagePalette.dim,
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
  });

  final String key;
  final FxLibraryChoice choice;
  final String name;
  final List<TrackEffect> modules;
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
  });

  final List<_Sound> sounds;
  final FxLibraryChoice? chosen;
  final FxLibraryChoice? trying;
  final Map<String, bool> fits;
  final int freeSlots;
  final ValueChanged<FxLibraryChoice> onTap;
  final String? empty;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (sounds.isEmpty && empty != null) {
      return Padding(
        padding: const EdgeInsets.only(top: 18),
        child: AppText(
          empty!,
          style: const TextStyle(color: StagePalette.muted, fontSize: 24),
        ),
      );
    }
    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisExtent: 82,
        mainAxisSpacing: 12,
        crossAxisSpacing: 18,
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
        );
      },
    );
  }
}

/// A sound: its name over its modules, sky when chosen, with bars while it
/// plays.
class _SoundRow extends StatelessWidget {
  const new({
    required this.name,
    required this.sub,
    required this.off,
    required this.chosen,
    required this.playing,
    required this.onTap,
    super.key,
  });

  final String name;
  final String sub;
  final bool off;
  final bool chosen;
  final bool playing;
  final VoidCallback onTap;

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
      padding: const EdgeInsets.symmetric(horizontal: 22),
      decoration: BoxDecoration(
        color: chosen ? StagePalette.skyGround : StagePalette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: chosen ? StagePalette.sky : StagePalette.listEdge,
          width: 2,
        ),
      ),
      child: Row(
        children: [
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
                    color: off ? StagePalette.faint : StagePalette.ink,
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                AppText(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: off ? StagePalette.faint : StagePalette.dim,
                    fontSize: 20,
                  ),
                ),
              ],
            ),
          ),
          if (playing) const _PlayingBars(),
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
            color: StagePalette.sky,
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
                        style: const TextStyle(
                          color: StagePalette.faint,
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

/// One single effect: its name, and why it cannot be added when it cannot.
class _SingleChip extends StatelessWidget {
  const new({
    required this.name,
    required this.off,
    required this.chosen,
    required this.onTap,
    super.key,
  });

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
        constraints: const BoxConstraints(minHeight: 60),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        decoration: BoxDecoration(
          color: chosen ? StagePalette.skyGround : StagePalette.clear,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: chosen ? StagePalette.sky : StagePalette.listEdge,
            width: 2,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppText(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: StagePalette.ink,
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
                style: const TextStyle(color: StagePalette.muted, fontSize: 17),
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
  const new({required this.name, required this.target, required this.playing});

  final String? name;
  final String target;
  final bool playing;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = this.name;
    final sentence = name == null
        ? l10n.fxPickASound
        : playing
        ? l10n.fxPlayingOn(name, target)
        : name;
    final at = name == null ? -1 : sentence.indexOf(name);
    return Row(
      spacing: 16,
      children: [
        AnimatedOpacity(
          duration: const Duration(milliseconds: 160),
          opacity: playing ? 1 : 0,
          child: const SizedBox.square(
            dimension: 14,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: StagePalette.sky,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
        Expanded(
          child: AppText.rich(
            key: const Key('fx_add_status'),
            TextSpan(
              style: const TextStyle(color: StagePalette.muted, fontSize: 28),
              children: at < 0
                  ? [TextSpan(text: sentence)]
                  : [
                      TextSpan(text: sentence.substring(0, at)),
                      TextSpan(
                        text: name,
                        style: const TextStyle(
                          color: StagePalette.ink,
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
          color: primary ? StagePalette.ink : StagePalette.clear,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: primary ? StagePalette.ink : StagePalette.sheetEdge,
            width: 2,
          ),
        ),
        child: AppText(
          label,
          style: TextStyle(
            color: primary ? StagePalette.band : StagePalette.ink,
            fontSize: 28,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    ),
  );
}
