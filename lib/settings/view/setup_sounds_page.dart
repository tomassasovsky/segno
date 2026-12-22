import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/view/fx/fx_art_view.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Setup › My sounds, the SetupPresets board: every saved effect chain as a
/// card, four to a row, the chosen one edged in sky, and under them the
/// status line and what can be done with the chosen one.
///
/// Choosing is focusing, as the board draws it: the encoder or a tap lands
/// on a card and the actions act on it. Add to a chain opens the effects
/// page, where the player picks the chain it goes in. USB import and export
/// are drawn where the board draws them and do nothing until saved sounds
/// can move on a drive.
class SetupSoundsPage extends StatefulWidget {
  /// Creates a [SetupSoundsPage].
  const new({super.key});

  @override
  State<SetupSoundsPage> createState() => _SetupSoundsPageState();
}

class _SetupSoundsPageState extends State<SetupSoundsPage> {
  /// The chosen sound's id.
  String? _chosen;

  @override
  void initState() {
    super.initState();
    unawaited(context.read<FxPresetsCubit>().load());
  }

  Future<void> _rename(FxUserPreset preset) async {
    final l10n = context.l10n;
    final presets = context.read<FxPresetsCubit>();
    final name = await showConsoleRenameSheet(
      context,
      title: l10n.fxPresetRename,
      subtitle: preset.name,
      current: preset.name,
      fieldLabel: l10n.fxPresetNameField,
    );
    if (name == null || !mounted) return;
    try {
      await presets.rename(preset.id, name);
    } on Object {
      if (mounted) showStorageFailed(context, AppNoticeId.fxPreset);
    }
  }

  Future<void> _delete(FxUserPreset preset) async {
    final presets = context.read<FxPresetsCubit>();
    final confirmed = await showSetupSheet<bool>(
      context,
      builder: (_) => _DeleteSheet(name: preset.name),
    );
    if (!(confirmed ?? false) || !mounted) return;
    try {
      await presets.remove(preset.id);
    } on Object {
      if (mounted) showStorageFailed(context, AppNoticeId.fxPreset);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final presets = context.watch<FxPresetsCubit>().state;
    final chosen = presets.where((preset) => preset.id == _chosen).firstOrNull;
    final saved = l10n.setupSoundsSaved(presets.length);
    return SetupFrame(
      title: l10n.setupSoundsTitle,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: LayoutBuilder(
              // Two rows fill the page, as the board draws eight cards; more
              // sounds scroll in rows of the same height.
              builder: (context, constraints) => GridView.builder(
                key: const Key('sounds_grid'),
                padding: EdgeInsets.zero,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 4,
                  crossAxisSpacing: _gap,
                  mainAxisSpacing: _gap,
                  mainAxisExtent: (constraints.maxHeight - _gap) / 2,
                ),
                itemCount: presets.length + 1,
                itemBuilder: (context, i) => i == presets.length
                    ? const _SaveChainTile()
                    : _SoundCard(
                        key: Key('sounds_card_${presets[i].id}'),
                        preset: presets[i],
                        chosen: presets[i].id == _chosen,
                        autofocus: i == 0,
                        onChoose: () => setState(() => _chosen = presets[i].id),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  chosen == null
                      ? '$saved.'
                      : l10n.setupSoundsSelected(saved, chosen.name),
                  key: const Key('sounds_status'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 21,
                    color: SetupPalette.muted,
                  ),
                ),
              ),
              SetupButton(
                key: const Key('sounds_add'),
                label: l10n.setupSoundsAddToChain,
                primary: true,
                onTap: chosen == null ? null : () => unawaited(openSound()),
              ),
              const SizedBox(width: 12),
              SetupButton(
                key: const Key('sounds_rename'),
                label: l10n.fxPresetRename,
                onTap: chosen == null ? null : () => unawaited(_rename(chosen)),
              ),
              const SizedBox(width: 12),
              SetupButton(
                key: const Key('sounds_delete'),
                label: l10n.fxPresetDelete,
                onTap: chosen == null ? null : () => unawaited(_delete(chosen)),
              ),
              const SizedBox(width: 20),
              Container(width: 2, height: 40, color: SetupPalette.rule),
              const SizedBox(width: 20),
              SetupButton(
                key: const Key('sounds_import'),
                label: l10n.setupSoundsImport,
                onTap: null,
              ),
              const SizedBox(width: 12),
              SetupButton(
                key: const Key('sounds_export'),
                label: l10n.setupSoundsExport,
                onTap: null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  static const double _gap = 14;
}

/// One saved sound: its effects' pedals in a row, its name, and how many
/// effects it holds. Focus or a tap chooses it.
class _SoundCard extends StatefulWidget {
  const new({
    required this.preset,
    required this.chosen,
    required this.autofocus,
    required this.onChoose,
    super.key,
  });

  final FxUserPreset preset;
  final bool chosen;
  final bool autofocus;
  final VoidCallback onChoose;

  @override
  State<_SoundCard> createState() => _SoundCardState();
}

class _SoundCardState extends State<_SoundCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final preset = widget.preset;
    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: widget.chosen,
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (focused) {
            setState(() => _focused = focused);
            if (focused) widget.onChoose();
          },
          child: SetupFocusable(
            autofocus: widget.autofocus,
            onActivate: widget.onChoose,
            child: SetupCard(
              focused: widget.chosen || _focused,
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: 108,
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      clipBehavior: Clip.hardEdge,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final (i, entry) in preset.entries.indexed)
                          _PedalThumb(key: ValueKey(i), entry: entry),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    preset.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w700,
                      color: SetupPalette.ink,
                      height: 1.2,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    context.l10n.fxModuleCount(preset.entries.length),
                    style: SetupText.rowSub,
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

/// One effect of a saved sound, drawn as its pedal in a 72 by 100 frame,
/// or an empty well where it has no pedal.
class _PedalThumb extends StatelessWidget {
  const new({required this.entry, super.key});

  final TrackEffect entry;

  @override
  Widget build(BuildContext context) {
    final art = fxEntryArt(entry, live: false);
    const well = DecoratedBox(
      decoration: BoxDecoration(
        color: SetupPalette.artWell,
        borderRadius: BorderRadius.all(Radius.circular(6)),
      ),
    );
    return SizedBox(
      width: 72,
      height: 100,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: art == null ? well : FxArtView(art: art, fallback: well),
      ),
    );
  }
}

/// The last tile: how a sound gets saved. Saving happens from an
/// effect chain, so the tile opens Sound, where the chains are.
class _SaveChainTile extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupFocusable(
      key: const Key('sounds_save_chain'),
      onActivate: () => unawaited(openSound()),
      child: CustomPaint(
        painter: const _DashedEdge(),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SetupGlyphIcon(
                SetupGlyph.plus,
                size: 40,
                stroke: 2.4,
                color: SetupPalette.muted,
              ),
              const SizedBox(height: 10),
              Text(
                l10n.setupSoundsSaveChain,
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: SetupPalette.muted,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                l10n.setupSoundsSaveChainSub,
                style: const TextStyle(fontSize: 19, color: SetupPalette.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The Save a chain tile's 2 px dashed edge, radius 18, in the line colour.
class _DashedEdge extends CustomPainter {
  const new();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = SetupPalette.line;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(1),
          const Radius.circular(18),
        ),
      );
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 10) {
        canvas.drawPath(metric.extractPath(d, d + 6), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedEdge oldDelegate) => false;
}

/// Asks before a saved sound is deleted, and says what stays.
class _DeleteSheet extends StatelessWidget {
  const new({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupSheet(
      key: const Key('sounds_delete_sheet'),
      title: l10n.fxPresetDeleteTitle(name),
      actions: [
        SetupButton(
          key: const Key('sounds_delete_cancel'),
          label: l10n.cancel,
          autofocus: true,
          onTap: () => Navigator.of(context).pop(false),
        ),
        SetupButton(
          key: const Key('sounds_delete_confirm'),
          label: l10n.fxPresetDelete,
          primary: true,
          onTap: () => Navigator.of(context).pop(true),
        ),
      ],
      children: [
        Text(
          l10n.fxPresetDeleteBody,
          style: const TextStyle(
            fontSize: 28,
            color: SetupPalette.ink,
            height: 1.4,
          ),
        ),
      ],
    );
  }
}
