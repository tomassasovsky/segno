import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/keyboard_instrument_cubit.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/theme/theme.dart';

/// The panel that chooses the instrument the keyboard plays (SEG-308),
/// opened from the band's button and centred under it.
class StageKeyboardPanelLayer extends StatelessWidget {
  /// Creates a [StageKeyboardPanelLayer].
  const new({required this.onClose, required this.onAllInstruments, super.key});

  /// Hides the panel, after its closing motion.
  final VoidCallback onClose;

  /// Hides the panel and opens Instruments.
  final VoidCallback onAllInstruments;

  @override
  Widget build(BuildContext context) => StagePanelLayer(
    onClose: onClose,
    width: StageKeyboardPanel.width,
    corner: Alignment.topCenter,
    semanticLabel: context.l10n.stageKeyboardPlays,
    panelKey: const Key('stage_keyboard_panel'),
    scrimKey: const Key('stage_keyboard_panel_scrim'),
    builder: (context, close) =>
        StageKeyboardPanel(onDone: close, onAllInstruments: onAllInstruments),
  );
}

/// The panel's contents: the instruments to choose from, those always on, All
/// instruments and Done. One size whatever is listed; a long list scrolls.
class StageKeyboardPanel extends StatelessWidget {
  /// Creates a [StageKeyboardPanel].
  const new({required this.onDone, required this.onAllInstruments, super.key});

  /// Closes the panel.
  final VoidCallback onDone;

  /// Closes the panel and opens Instruments.
  final VoidCallback onAllInstruments;

  /// The board's width.
  static const double width = 700;

  /// The board's 640 less the sheet's padding and edge.
  static const double contentHeight = 580;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final keyboard = context.watch<KeyboardInstrumentCubit>().state;
    return SizedBox(
      height: contentHeight,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          AppText(
            l10n.stageKeyboardPlays,
            maxLines: 1,
            style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800),
          ),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 10,
                children: [
                  for (final choice in keyboard.choices)
                    _ChoiceRow(
                      key: Key('stage_keyboard_choice_${choice.id}'),
                      name: choice.name,
                      chosen: choice.id == keyboard.chosenId,
                      onTap: () => context
                          .read<KeyboardInstrumentCubit>()
                          .choose(choice.id),
                    ),
                  if (keyboard.layers.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: AppText(
                        l10n.stageKeyboardAlwaysOn,
                        maxLines: 1,
                        style: TextStyle(
                          color: context.stagePalette.dim,
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    for (final name in keyboard.layers) _LayerRow(name: name),
                  ],
                ],
              ),
            ),
          ),
          Row(
            children: [
              StagePanelTap(
                key: const Key('stage_keyboard_all'),
                radius: 8,
                onTap: onAllInstruments,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    AppText(
                      l10n.stageKeyboardAllInstruments,
                      maxLines: 1,
                      style: TextStyle(
                        color: context.stagePalette.soft,
                        fontSize: 22,
                      ),
                    ),
                    StageGlyphView(
                      glyph: StageGlyph.chevron,
                      color: context.stagePalette.soft,
                      size: 22,
                    ),
                  ],
                ),
              ),
              const Spacer(),
              StagePanelButton(
                key: const Key('stage_keyboard_done'),
                label: l10n.done,
                onTap: onDone,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One instrument to choose; the one the keyboard plays has the white edge
/// and the tick.
class _ChoiceRow extends StatelessWidget {
  const new({
    required this.name,
    required this.chosen,
    required this.onTap,
    super.key,
  });

  final String name;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => StagePanelTap(
    radius: 12,
    semanticLabel: name,
    selected: chosen,
    onTap: onTap,
    child: Container(
      height: 84,
      // The chosen edge is 1 px wider, so the name keeps its place.
      padding: EdgeInsets.symmetric(horizontal: chosen ? 21 : 22),
      decoration: BoxDecoration(
        color: chosen
            ? context.stagePalette.holdRow
            : context.stagePalette.sheet,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: chosen
              ? context.stagePalette.ink
              : context.stagePalette.tileEdge,
          width: chosen ? 3 : 2,
        ),
      ),
      child: Row(
        spacing: 16,
        children: [
          Expanded(
            child: AppText(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 27, fontWeight: FontWeight.w700),
            ),
          ),
          if (chosen)
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: context.stagePalette.ink,
                shape: BoxShape.circle,
              ),
              child: StageGlyphView(
                glyph: StageGlyph.tick,
                color: context.stagePalette.band,
                size: 20,
                stroke: 3,
              ),
            ),
        ],
      ),
    ),
  );
}

/// An instrument the keyboard always plays.
class _LayerRow extends StatelessWidget {
  const new({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) => Container(
    height: 72,
    padding: const EdgeInsets.symmetric(horizontal: 22),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: context.stagePalette.tileEdge, width: 2),
    ),
    child: Row(
      spacing: 16,
      children: [
        Expanded(
          child: AppText(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.stagePalette.soft,
              fontSize: 25,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        AppText(
          context.l10n.instrumentsLayer,
          maxLines: 1,
          style: TextStyle(color: context.stagePalette.muted, fontSize: 20),
        ),
      ],
    ),
  );
}
