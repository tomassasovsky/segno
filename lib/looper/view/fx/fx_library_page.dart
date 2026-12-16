import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/model/fx_labels.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/view/fx/fx_library_additions.dart';
import 'package:segno/looper/view/fx/fx_library_trial.dart';
import 'package:segno/looper/view/fx/fx_saved_list.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// The effect library (accepted design, `03 Sound library & presets`): the
/// rack families and Single FX in one artwork grid, then the chosen family's
/// presets.
///
/// A route that RESOLVES to a choice rather than one that edits: what the
/// choice does to a chain belongs to the destination that opened this, so
/// Back here changes nothing and choosing returns.
class FxLibraryPage extends StatefulWidget {
  /// Creates an [FxLibraryPage] adding to [destinationLabel].
  const new({
    required this.catalogue,
    required this.destinationLabel,
    required this.onStage,
    required this.address,
    required this.chain,
    this.freeSlots = kTrackEffectMax,
    this.onTest,
    super.key,
  });

  /// The catalogue to offer.
  final FxCatalogue catalogue;

  /// What the header says this is being added to — stated once, which is the
  /// accepted design's rule: no repeated source subtitle below it.
  final String destinationLabel;

  /// Leaves the Effects route for Stage.
  final VoidCallback onStage;

  /// How many chain entries the destination can still take. A rack needing
  /// more than this is offered but explains itself rather than half-landing.
  final int freeSlots;

  /// The chain a choice is added to, and its entries now: what `FxCubit`
  /// weighs each addition against ([FxState.fitsRoom]). A choice that would
  /// need more processing than is left is offered but explains itself, as
  /// one that needs more slots does. The opener weighs them before it opens
  /// the library; a saved sound that arrives later is weighed here.
  final FxAddress address;

  /// See [address].
  final List<TrackEffect> chain;

  /// Plays a choice at [address] without adding it, or stops what plays when
  /// given null. Null where nothing can be tested ([fxCanTest]): the library
  /// then shows no Test buttons.
  final ValueChanged<FxLibraryChoice?>? onTest;

  @override
  State<FxLibraryPage> createState() => _FxLibraryPageState();
}

class _FxLibraryPageState extends State<FxLibraryPage> {
  void _weigh(List<FxUserPreset> saved) =>
      context.read<FxCubit>().weighAdditions(
        widget.address,
        widget.chain,
        fxLibraryAdditions(widget.catalogue, saved),
      );

  /// The family being browsed, or null for the grid.
  ///
  /// Page state rather than a route, so Back from a family lands on the grid
  /// and Back from the grid leaves the library — which is what makes the
  /// accepted "one Back returns to the destination" possible once a choice is
  /// made.
  FxFamily? _family;

  /// Whether the standalone-effect list is showing.
  bool _single = false;

  /// Whether the player's saved sounds are showing.
  bool _saved = false;

  void _back() {
    if (_family != null || _single || _saved) {
      // What is being tested is named in the list this leaves.
      widget.onTest?.call(null);
      setState(() {
        _family = null;
        _single = false;
        _saved = false;
      });
      return;
    }
    Navigator.maybePop(context);
  }

  void _choose(FxLibraryChoice choice) => Navigator.maybePop(context, choice);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final family = _family;
    final fits = context.select<FxCubit, Map<String, bool>>(
      (cubit) => cubit.state.fitsRoom,
    );
    return BlocListener<FxPresetsCubit, List<FxUserPreset>>(
      listener: (_, saved) => _weigh(saved),
      child: Material(
        type: MaterialType.transparency,
        child: LoopSettingsFrame(
          crumb: l10n.fxAddCrumb(widget.destinationLabel),
          title: switch ((family, _single, _saved)) {
            (final FxFamily f, _, _) => f.name,
            (_, true, _) => l10n.fxLibrarySingle,
            (_, _, true) => l10n.fxMyPresetsTitle,
            _ => l10n.fxAddTitle,
          },
          onBack: _back,
          onStage: widget.onStage,
          children: [
            if (family != null || _single || _saved)
              Positioned(
                left: 0,
                top: 86,
                // My presets' Import and Export all are at the right.
                right: _saved ? 400 : 0,
                child: FxTestStatus(
                  address: widget.address,
                  idle: family == null
                      ? null
                      : l10n.fxPresetCount(family.presets.length),
                ),
              ),
            // Import and Export all are drawn where the pen draws them and do
            // nothing: moving presets on or off this console is the USB export
            // domain's job, and that domain is not built.
            if (_saved)
              Positioned(
                left: 0,
                top: 32,
                right: 0,
                height: 64,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    LoopOutlinedButton(
                      key: const Key('fx_presets_import'),
                      width: 204,
                      label: l10n.fxImportPresets,
                      onTap: null,
                    ),
                    const SizedBox(width: 14),
                    LoopOutlinedButton(
                      key: const Key('fx_presets_export_all'),
                      width: 151,
                      label: l10n.fxExportAllPresets,
                      onTap: null,
                    ),
                  ],
                ),
              ),
            Positioned(
              left: 0,
              top: family != null || _single || _saved ? 138 : 124,
              right: 0,
              bottom: 24,
              child: switch ((family, _single, _saved)) {
                (final FxFamily f, _, _) => _PresetList(
                  family: f,
                  freeSlots: widget.freeSlots,
                  fits: fits,
                  onChoose: _choose,
                  onTest: widget.onTest,
                ),
                (_, true, _) => _SingleList(
                  fits: fits,
                  onChoose: _choose,
                  onTest: widget.onTest,
                ),
                (_, _, true) => FxSavedList(
                  freeSlots: widget.freeSlots,
                  fits: fits,
                  onChoose: _choose,
                  onTest: widget.onTest,
                ),
                _ => _LibraryGrid(
                  catalogue: widget.catalogue,
                  onFamily: (f) => setState(() => _family = f),
                  onSingle: () => setState(() => _single = true),
                  onSaved: () => setState(() => _saved = true),
                ),
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// The artwork grid: My presets, the rack families and Single FX.
class _LibraryGrid extends StatelessWidget {
  const new({
    required this.catalogue,
    required this.onFamily,
    required this.onSingle,
    required this.onSaved,
  });

  final FxCatalogue catalogue;
  final void Function(FxFamily) onFamily;
  final VoidCallback onSingle;
  final VoidCallback onSaved;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (catalogue.isEmpty) {
      return Align(
        alignment: Alignment.topLeft,
        child: AppText(
          l10n.fxLibraryEmpty,
          key: const Key('fx_library_empty'),
          style: TextStyle(color: context.surface.textTertiary, fontSize: 24),
        ),
      );
    }
    // Ed's Rack takes the wide banner the accepted design gives it; every
    // other family takes the square card.
    final wide = catalogue.family("Ed's Rack");
    final rest = [
      for (final family in catalogue.families)
        if (family != wide) family,
    ];
    // Four square cards share each row of the content width, under the
    // title (#1590); the wide banner takes two of them and the gap between.
    const gap = 40.0;
    final cell = (LoopSettingsFrame.contentWidthOf(context) - 3 * gap) / 4;
    return SingleChildScrollView(
      child: Wrap(
        spacing: gap,
        runSpacing: 20,
        children: [
          _LibraryCard(
            key: const Key('fx_library_saved'),
            label: l10n.fxLibraryMyPresets,
            asset: 'assets/images/selector/my-presets.png',
            width: cell,
            onTap: onSaved,
          ),
          if (wide != null)
            _LibraryCard(
              key: Key('fx_library_family_${wide.slug}'),
              label: wide.name,
              asset: wide.selectorAsset,
              width: 2 * cell + gap,
              onTap: () => onFamily(wide),
            ),
          _LibraryCard(
            key: const Key('fx_library_single'),
            label: l10n.fxLibrarySingle,
            asset: kFxSingleSelectorAsset,
            width: cell,
            onTap: onSingle,
          ),
          for (final family in rest)
            _LibraryCard(
              key: Key('fx_library_family_${family.slug}'),
              label: family.name,
              asset: family.selectorAsset,
              width: cell,
              onTap: () => onFamily(family),
            ),
        ],
      ),
    );
  }
}

/// One catalogue entry: its artwork over its name.
class _LibraryCard extends StatelessWidget {
  const new({
    required this.label,
    required this.onTap,
    required this.width,
    this.asset,
    super.key,
  });

  final String label;
  final String? asset;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: surface.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: surface.borderSubtle),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: width,
            height: 260,
            child: Padding(
              padding: const EdgeInsets.all(9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: asset == null
                        ? const SizedBox.shrink()
                        // Scaled to fit the slot either way, and rounded at
                        // the size it is drawn.
                        : FittedBox(
                            child: ClipRRect(
                              clipper: const _ArtCorners(),
                              child: Image.asset(
                                asset!,
                                package: FxCatalogueLoader.package,
                                errorBuilder: (_, _, _) =>
                                    const SizedBox.shrink(),
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 36,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: AppText(
                        label,
                        style: TextStyle(
                          color: surface.textPrimary,
                          fontSize: 26,
                          height: 1,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One family's presets, as the pen's plain rows.
class _PresetList extends StatelessWidget {
  const new({
    required this.family,
    required this.freeSlots,
    required this.fits,
    required this.onChoose,
    required this.onTest,
  });

  final FxFamily family;
  final int freeSlots;

  /// [FxState.fitsRoom].
  final Map<String, bool> fits;
  final void Function(FxLibraryChoice) onChoose;

  /// [FxLibraryPage.onTest].
  final ValueChanged<FxLibraryChoice?>? onTest;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ListView.separated(
      itemCount: family.presets.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, i) {
        final preset = family.presets[i];
        final entries = fxRackEntries(preset);
        final needed = entries.length;
        // Offered whatever the room, and explained when there is not enough:
        // a rack that half-landed would be a sound nobody chose.
        final slots = needed <= freeSlots;
        final fits =
            slots && (this.fits[fxRackPresetKey(family, preset)] ?? false);
        return _PresetRow(
          key: Key('fx_preset_${preset.id}'),
          testKey: Key('fx_test_${preset.id}'),
          choice: FxRackChoice(preset),
          name: preset.name,
          note: !slots
              ? l10n.fxRackTooLong(preset.name, needed, freeSlots)
              : fits
              ? null
              : l10n.fxNoRoom(preset.name),
          fits: fits,
          onChoose: onChoose,
          onTest: onTest,
        );
      },
    );
  }
}

/// The standalone effects this engine can build.
class _SingleList extends StatelessWidget {
  const new({required this.fits, required this.onChoose, required this.onTest});

  /// [FxState.fitsRoom].
  final Map<String, bool> fits;
  final void Function(FxLibraryChoice) onChoose;

  /// [FxLibraryPage.onTest].
  final ValueChanged<FxLibraryChoice?>? onTest;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final types = fxSingleTypes;
    return ListView.separated(
      itemCount: types.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, i) {
        final fits = this.fits[fxSingleKey(types[i])] ?? false;
        final name = l10n.effectTypeLabel(types[i]);
        return _PresetRow(
          key: Key('fx_single_${types[i].name}'),
          testKey: Key('fx_test_${types[i].name}'),
          choice: FxSingleChoice(types[i]),
          name: name,
          note: fits ? null : l10n.fxNoRoom(name),
          fits: fits,
          onChoose: onChoose,
          onTest: onTest,
        );
      },
    );
  }
}

/// One row of the pen's preset list: a name, an optional note, a chevron,
/// and the button that tests it beside the card where it can be tested.
class _PresetRow extends StatelessWidget {
  const new({
    required this.choice,
    required this.name,
    required this.fits,
    required this.onChoose,
    required this.onTest,
    required this.testKey,
    this.note,
    super.key,
  });

  final FxLibraryChoice choice;
  final String name;
  final String? note;
  final bool fits;
  final void Function(FxLibraryChoice) onChoose;

  /// [FxLibraryPage.onTest].
  final ValueChanged<FxLibraryChoice?>? onTest;
  final Key testKey;

  @override
  Widget build(BuildContext context) {
    final card = _PresetCard(
      name: name,
      note: note,
      onTap: fits ? () => onChoose(choice) : null,
    );
    final onTest = this.onTest;
    if (onTest == null) return card;
    return Row(
      children: [
        Expanded(child: card),
        const SizedBox(width: 12),
        FxTestButton(
          key: testKey,
          choice: choice,
          enabled: fits,
          onTest: onTest,
        ),
      ],
    );
  }
}

/// The card that adds one preset or effect.
class _PresetCard extends StatelessWidget {
  const new({required this.name, required this.onTap, this.note});

  final String name;
  final String? note;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: note == null ? name : '$name, $note',
      child: Opacity(
        opacity: onTap == null ? surface.disabledOpacity : 1,
        child: Material(
          color: surface.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(color: surface.borderSubtle),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              height: 96,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 25),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AppText(
                            name,
                            style: TextStyle(
                              color: surface.textPrimary,
                              fontSize: 26,
                              height: 1,
                            ),
                          ),
                          if (note case final note?) ...[
                            const SizedBox(height: 6),
                            AppText(
                              note,
                              style: TextStyle(
                                color: surface.textTertiary,
                                fontSize: 18,
                                height: 1,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right,
                      size: 28,
                      color: surface.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The rounded corners of a library card's picture, in proportion to the
/// height it is drawn at.
///
/// The images are square-cornered. The Looper X art they replaced had its
/// corners baked in, 13 of every 125 px of height, and this keeps that
/// proportion at whatever size the card draws the picture.
/// My presets' picture is rounded too: its own corners are black, which
/// read as rounded on the old cards.
class _ArtCorners extends CustomClipper<RRect> {
  const new();

  @override
  RRect getClip(Size size) => RRect.fromRectAndRadius(
    Offset.zero & size,
    Radius.circular(size.height * 13 / 125),
  );

  @override
  bool shouldReclip(_ArtCorners oldClipper) => false;
}
