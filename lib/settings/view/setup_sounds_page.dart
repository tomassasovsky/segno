import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/settings/view/sound_line.dart';
import 'package:segno/settings/view/sound_place_sheets.dart';
import 'package:segno/theme/theme.dart';

/// Setup › My sounds (`MySoundsPage`): every saved sound as a card, four to
/// a row and three rows to a screen.
///
/// A tap on a card opens its sheet, where a tap on a place plays the sound
/// there ([showSoundPlaceSheet]). Save a new sound opens the sheet that
/// saves a place's effects ([showSaveSoundSheet]); the card it makes comes
/// into view.
class SetupSoundsPage extends StatefulWidget {
  /// Creates a [SetupSoundsPage].
  const new({super.key});

  @override
  State<SetupSoundsPage> createState() => _SetupSoundsPageState();
}

class _SetupSoundsPageState extends State<SetupSoundsPage> {
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    unawaited(context.read<FxPresetsCubit>().load());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _saveNew() async {
    final presets = context.read<FxPresetsCubit>();
    final before = {for (final preset in presets.state) preset.id};
    await showSaveSoundSheet(context);
    if (!mounted) return;
    final added = presets.state.indexWhere(
      (preset) => !before.contains(preset.id),
    );
    if (added < 0) return;
    // The grid has the new card once it has been laid out.
    WidgetsBinding.instance.addPostFrameCallback((_) => _show(added));
  }

  /// Scrolls the card [index] into view.
  void _show(int index) {
    if (!mounted || !_scroll.hasClients) return;
    final position = _scroll.position;
    final row = _SoundGrid.rowHeight(position.viewportDimension);
    final to = (index ~/ _SoundGrid.columns * (row + _SoundGrid.gap)).clamp(
      0.0,
      position.maxScrollExtent,
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(to);
    } else {
      _scroll.animateTo(
        to,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final presets = context.watch<FxPresetsCubit>().state;
    void back() => Navigator.maybePop(context);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): back},
      child: Scaffold(
        backgroundColor: context.stagePalette.ground,
        body: DefaultTextStyle.merge(
          style: TextStyle(
            fontFamily: SurfaceTheme.displayFont,
            color: context.stagePalette.ink,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SoundsHeader(
                onBack: back,
                // With nothing saved the page's own button is the one.
                onSave: presets.isEmpty ? null : _saveNew,
              ),
              Expanded(
                child: SetupBodyFloor(
                  child: presets.isEmpty
                      ? _NoSounds(onSave: _saveNew)
                      : _SoundGrid(presets: presets, controller: _scroll),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The cards, four to a row, three rows to a screen; more scroll under a
/// soft fade.
class _SoundGrid extends StatelessWidget {
  const new({required this.presets, required this.controller});

  final List<FxUserPreset> presets;
  final ScrollController controller;

  /// Between two cards.
  static const double gap = 16;

  /// Cards in a row, and rows on a screen.
  static const int columns = 4;
  static const int _rows = 3;

  /// Room around the cards for the encoder's ring, taken from the page's
  /// inset.
  static const double _ring = 4;

  /// A card's height in a grid [viewport] high.
  static double rowHeight(double viewport) =>
      (viewport - 2 * _ring - (_rows - 1) * gap) / _rows;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      24 - _ring,
      16 - _ring,
      24 - _ring,
      24 - _ring,
    ),
    child: ScrollEdgeFade(
      axis: Axis.vertical,
      child: LayoutBuilder(
        builder: (context, constraints) => GridView.builder(
          key: const Key('sounds_grid'),
          controller: controller,
          padding: const EdgeInsets.all(_ring),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: gap,
            mainAxisSpacing: gap,
            mainAxisExtent: rowHeight(constraints.maxHeight),
          ),
          itemCount: presets.length,
          itemBuilder: (context, i) => _SoundCard(
            key: Key('sounds_card_${presets[i].id}'),
            preset: presets[i],
            onTap: () =>
                unawaited(showSoundPlaceSheet(context, preset: presets[i])),
          ),
        ),
      ),
    ),
  );
}

/// The 112-high band: back, the title, what a tap does, and Save a new
/// sound at the end.
class _SoundsHeader extends StatelessWidget {
  const new({required this.onBack, required this.onSave});

  final VoidCallback onBack;

  /// Null leaves the button out.
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      height: SetupFrame.bandHeight,
      // The back button's 64 square is centred on the board's 32 arrow.
      padding: const EdgeInsets.only(left: 28 - 16, right: 24),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: context.stagePalette.bandRule, width: 2),
        ),
      ),
      child: Row(
        children: [
          StageTap(
            key: const Key('setup_leading'),
            semanticLabel: MaterialLocalizations.of(context).backButtonTooltip,
            borderRadius: 14,
            onTap: onBack,
            child: const SizedBox.square(
              dimension: 64,
              child: Center(
                child: SetupGlyphIcon(SetupGlyph.back, size: 32, stroke: 2.4),
              ),
            ),
          ),
          const SizedBox(width: 28 - 16),
          AppText(
            l10n.setupSoundsTitle,
            style: TextStyle(
              color: context.stagePalette.ink,
              fontSize: 38,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 28),
          Expanded(
            child: onSave == null
                ? const SizedBox.shrink()
                : SoundLine(
                    [l10n.setupSoundsHint],
                    style: TextStyle(
                      color: context.stagePalette.muted,
                      fontSize: 22,
                    ),
                  ),
          ),
          if (onSave case final onSave?)
            SoundButton(
              key: const Key('sounds_save_new'),
              label: l10n.setupSoundsSaveNew,
              primary: true,
              onTap: onSave,
            ),
        ],
      ),
    );
  }
}

/// My sounds with nothing saved: what appears here, and the way to it.
class _NoSounds extends StatelessWidget {
  const new({required this.onSave});

  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 32,
        children: [
          SizedBox(
            width: 860,
            child: AppText(
              l10n.setupSoundsEmpty,
              key: const Key('sounds_empty'),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: context.stagePalette.muted,
                fontSize: 28,
                height: 1.4,
              ),
            ),
          ),
          SoundButton(
            key: const Key('sounds_save_new'),
            label: l10n.setupSoundsSaveNew,
            primary: true,
            onTap: onSave,
          ),
        ],
      ),
    );
  }
}

/// One saved sound: its pedals, its name and its effects.
class _SoundCard extends StatelessWidget {
  const new({required this.preset, required this.onTap, super.key});

  final FxUserPreset preset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final names = [for (final fx in preset.entries) fxBlockName(l10n, fx)];
    return StageTap(
      semanticLabel: '${preset.name}, ${names.join(', ')}',
      borderRadius: 16,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
        decoration: BoxDecoration(
          color: context.stagePalette.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: context.stagePalette.tileEdge, width: 2),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              // Four fill the card's width.
              child: SoundPedals(
                entries: preset.entries,
                size: const Size(88, 136),
                gap: 14,
                max: 4,
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              // The board's 8, less what the forced strut adds.
              spacing: 6,
              children: [
                SoundLine(
                  [preset.name],
                  minSize: 24,
                  maxLines: 2,
                  style: TextStyle(
                    color: context.stagePalette.ink,
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    height: 1.1,
                  ),
                ),
                SoundLine(
                  soundNameOptions(l10n, names),
                  style: TextStyle(
                    color: context.stagePalette.muted,
                    fontSize: 22,
                    height: 1.1,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
