import 'package:looper_repository/looper_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_editor_controls.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/view/fx/fx_art_view.dart';
import 'package:segno/looper/view/fx/fx_chain_power.dart';
import 'package:segno/looper/view/fx/fx_editor_parts.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// The pen's pedal column width, and the gap between two of them.
const double kFxPedalWidth = 286;

/// The pen's gap between two pedal columns.
const double kFxPedalGap = 26;

/// The pen's pedal strip height.
const double kFxPedalHeight = 650;

/// The left edge of the pen's Track Solo chip in the rack editor's titlebar,
/// measured back from the content box's right edge, where the row ends.
const double _kSoloFromRight = 958;

/// The left edge of the rack's own actions, from the same right edge.
const double _kActionsFromRight = 744;

/// Where the title ends: before the Effects power control (#1452), whose
/// right edge is 24 short of Track Solo and which is about 270 wide.
const double _kTitleRight = _kSoloFromRight + 24 + 300;

/// One rack, opened in place (accepted design, `01 Connected pedal editor`):
/// its pedals side by side with a plain cable between them, each pedal's own
/// controls beneath its artwork, and the rack's channel handling in the footer.
///
/// **Every pedal's controls are visible under that pedal.** The accepted design
/// removed the list-then-dialog hierarchy: there is no effect-selection step
/// inside a rack, and no More/Less. A column with more controls than fit
/// scrolls on its own, and the chain scrolls sideways when there are more
/// pedals than fit.
class FxRackEditor extends StatelessWidget {
  /// Creates an [FxRackEditor].
  const new({
    required this.group,
    required this.destination,
    required this.destinationLabel,
    required this.edits,
    required this.onStage,
    required this.onBack,
    required this.onOptions,
    required this.onSavePreset,
    required this.onAddEffect,
    super.key,
  });

  /// The rack being edited.
  final FxChainGroup group;

  /// Where it lives, which decides whether placement is the player's to
  /// choose.
  final FxDestination destination;

  /// What the breadcrumb calls that destination.
  final String destinationLabel;

  /// How this editor writes.
  final FxEdits edits;

  /// Leaves the Effects route for Stage.
  final VoidCallback onStage;

  /// Leaves the editor.
  final VoidCallback onBack;

  /// Opens rename, reorder and removal for this rack.
  final VoidCallback onOptions;

  /// Saves the rack as a reusable sound.
  final VoidCallback onSavePreset;

  /// Adds one more pedal to this rack.
  final VoidCallback onAddEffect;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final entries = group.entries;
    final address = destination.address;
    final chainOn = address == null || watchFxChainEnabled(context, address);
    // While the chain is off its band takes the strip's top, and the pedals,
    // dimmed, keep the rest: their own switches still work, so a sound can be
    // prepared before the chain goes back on.
    final band = chainOn ? 0.0 : FxChainOffNotice.height + 12;
    // A rack switched off as a whole (#1711) dims its pedals the same way:
    // each keeps its own switch, and the rack's brings them back as they are.
    final heard = chainOn && !(group.rack?.bypassed ?? false);
    final pedalHeight = kFxPedalHeight - band;
    return Material(
      type: MaterialType.transparency,
      child: LoopSettingsFrame(
        crumb: l10n.fxAddCrumb(destinationLabel),
        title: group.rack?.name ?? '',
        titleRight: _kTitleRight,
        onBack: onBack,
        onStage: onStage,
        children: [
          // The chain's own power, ahead of Track Solo and the rack's own
          // switch (#1452).
          if (address != null)
            Positioned(
              right: _kSoloFromRight + 24,
              top: 32,
              child: FxChainPower(
                address: address,
                onChanged: (enabled) => edits.setChainEnabled(enabled: enabled),
              ),
            ),
          // The pen's Track Solo chip, at the left end of the titlebar's row
          // and centred on its 64-high buttons.
          Positioned(
            left: LoopSettingsFrame.contentWidthOf(context) - _kSoloFromRight,
            top: 52,
            child: FxTrackSolo(destination: destination),
          ),
          Positioned(
            // The pen's row is right-aligned inside the titlebar, with the
            // rack's pedal assignment ahead of these four. That chip belongs
            // to the pedal-binding surface, which is not built; the four that
            // are keep the pen's own right edge rather than sliding left into
            // the gap it would have left.
            left:
                LoopSettingsFrame.contentWidthOf(context) - _kActionsFromRight,
            top: 32,
            child: _RackActions(
              enabled: group.isOn,
              onToggle: () =>
                  edits.setGroupEnabled(fxGroupId(group), enabled: !group.isOn),
              onOptions: onOptions,
              onSavePreset: onSavePreset,
              onAddEffect: onAddEffect,
            ),
          ),
          if (!chainOn)
            Positioned(
              left: 0,
              top: 124,
              right: 0,
              child: FxChainOffNotice(
                message: l10n.fxChainOffHere,
                onTurnOn: () => edits.setChainEnabled(enabled: true),
              ),
            ),
          Positioned(
            left: 0,
            top: 124 + band,
            right: 0,
            height: pedalHeight,
            child: Opacity(
              key: const Key('fx_pedal_strip'),
              opacity: heard ? 1 : context.surface.disabledOpacity,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < entries.length; i++) ...[
                      if (i > 0)
                        _Cable(
                          key: Key('fx_pedal_cable_$i'),
                          height: pedalHeight,
                        ),
                      FxPedalColumn(
                        key: Key('fx_pedal_${entries[i].slotId ?? i}'),
                        height: pedalHeight,
                        effect: entries[i],
                        chainOn: heard,
                        onTogglePower: () {
                          final id = entries[i].slotId;
                          if (id != null) {
                            edits.setEnabled(id, enabled: !entries[i].enabled);
                          }
                        },
                        onParam: (param, value) {
                          final id = entries[i].slotId;
                          if (id != null) edits.setParam(id, param, value);
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            top: 798,
            right: 0,
            height: 162,
            child: FxChannelFooter(
              group: group,
              destination: destination,
              onPlacement: (placement) =>
                  edits.setPlacement(fxGroupId(group), placement),
              onChannels: (channels) =>
                  edits.setChannels(fxGroupId(group), channels),
            ),
          ),
        ],
      ),
    );
  }
}

/// The plain line between two pedals. No arrowhead: the order of the columns
/// is what says which way the signal goes.
class _Cable extends StatelessWidget {
  const new({required this.height, super.key});

  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: kFxPedalGap,
    height: height,
    child: Align(
      alignment: const Alignment(0, -0.45),
      child: Container(height: 3, color: context.surface.borderStrong),
    ),
  );
}

/// The titlebar's own row: the rack's bypass, its options, Save preset and
/// Add effect.
class _RackActions extends StatelessWidget {
  const new({
    required this.enabled,
    required this.onToggle,
    required this.onOptions,
    required this.onSavePreset,
    required this.onAddEffect,
  });

  final bool enabled;
  final VoidCallback onToggle;
  final VoidCallback onOptions;
  final VoidCallback onSavePreset;
  final VoidCallback onAddEffect;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      children: [
        LoopOutlinedButton(
          key: const Key('fx_rack_bypass'),
          width: 133,
          radius: 8,
          tone: enabled ? LoopButtonTone.accent : LoopButtonTone.raised,
          leadingIcon: LucideIcons.power,
          label: l10n.fxBypassRack,
          onTap: onToggle,
        ),
        const SizedBox(width: 12),
        LoopOutlinedButton(
          key: const Key('fx_rack_options'),
          width: 189,
          radius: 8,
          label: l10n.fxRackOptions,
          onTap: onOptions,
        ),
        const SizedBox(width: 14),
        LoopOutlinedButton(
          key: const Key('fx_rack_save'),
          width: 179,
          radius: 8,
          label: l10n.fxSavePreset,
          onTap: onSavePreset,
        ),
        const SizedBox(width: 13),
        LoopOutlinedButton(
          key: const Key('fx_rack_add'),
          width: 204,
          radius: 8,
          tone: LoopButtonTone.accent,
          leadingIcon: LucideIcons.plus,
          label: l10n.fxAddEffect,
          onTap: onAddEffect,
        ),
      ],
    );
  }
}

/// One pedal in the rack: its power and name, its artwork, and its own
/// controls beneath.
class FxPedalColumn extends StatefulWidget {
  /// Creates an [FxPedalColumn].
  const new({
    required this.effect,
    required this.onTogglePower,
    required this.onParam,
    this.height = kFxPedalHeight,
    this.chainOn = true,
    super.key,
  });

  /// Whether the pedal's chain and its rack are switched on: the pedal's LED
  /// is dark while either is off, as nothing passes through it.
  final bool chainOn;

  /// How tall the column is: the pen's strip, less the chain-off band when
  /// it shows.
  final double height;

  /// The module.
  final TrackEffect effect;

  /// Flips this pedal's own enabled bit.
  final VoidCallback onTogglePower;

  /// Reports a new value for one of its parameters.
  final void Function(int param, double value) onParam;

  @override
  State<FxPedalColumn> createState() => _FxPedalColumnState();
}

class _FxPedalColumnState extends State<FxPedalColumn> {
  /// Its own controller, so each column's parameter list keeps its place: the
  /// accepted design says a power change or an encoder edit preserves the
  /// chain's position, and scrolling is local to the pedal.
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final effect = widget.effect;
    final built = effect is BuiltInEffect ? effect : null;
    final name = fxBlockName(l10n, effect);
    final art = fxEntryArt(effect, live: true, chainOn: widget.chainOn);
    final params = built?.type.params ?? const <FxParamInfo>[];
    // A rack variant shows the controls its rack shows, under its names; any
    // other entry shows every parameter of its type.
    // The pedal's controls, worked out once with its picture.
    final controls = built == null
        ? null
        : fxEditorControls(built, art?.controls ?? fxEntryControls(built));
    final shown = controls?.params ?? const <int>[];
    return SizedBox(
      width: kFxPedalWidth,
      height: widget.height,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 10),
          _PedalTitle(
            // Keyed by identity, never by the localized name.
            key: Key(
              'fx_pedal_power_${effect.slotId ?? effect.module ?? name}',
            ),
            name: name,
            enabled: effect.enabled,
            onTap: widget.onTogglePower,
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 180,
            child: Opacity(
              opacity: effect.enabled ? 1 : surface.disabledOpacity,
              child: art == null
                  ? _PedalMark(lit: effect.enabled)
                  : FxArtView(
                      art: art,
                      fallback: _PedalMark(lit: effect.enabled),
                    ),
            ),
          ),
          const SizedBox(height: 18),
          Expanded(
            child: params.isEmpty
                // A pedal this build cannot process keeps its name and its
                // picture and says so, rather than offering controls that
                // would reach nothing.
                ? Align(
                    alignment: Alignment.topLeft,
                    child: AppText(
                      l10n.fxModuleUnavailable,
                      key: const Key('fx_pedal_unavailable'),
                      style: TextStyle(
                        color: surface.textTertiary,
                        fontSize: 18,
                        height: 1.2,
                      ),
                    ),
                  )
                // A persistent scrollbar, not one that fades: the accepted
                // design keeps per-pedal parameter scrolling AND a separated
                // scrollbar, so a column with more controls than fit says so
                // while standing still.
                : Scrollbar(
                    controller: _scroll,
                    thumbVisibility: true,
                    child: SingleChildScrollView(
                      controller: _scroll,
                      child: Column(
                        // Start, not stretch: the pen gives the controls
                        // 250 of the column's 274 and the scrollbar its own
                        // lane beside them, so a thumb never sits over a
                        // value.
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (var j = 0; j < shown.length; j++) ...[
                            if (j > 0) const SizedBox(height: 14),
                            FxBuiltInParamControl(
                              key: Key('fx_pedal_param_${shown[j]}'),
                              effect: built!,
                              index: shown[j],
                              labelKey: controls!.keys[j],
                              width: 250,
                              onChanged: (value) =>
                                  widget.onParam(shown[j], value),
                            ),
                            if (controls.keys[j] == 'harm_mode' &&
                                fxHarmonizerInAuto(built))
                              const _HarmonizerAutoNote(),
                          ],
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Says under the Harmonizer's Mode that Auto does not follow chords yet.
class _HarmonizerAutoNote extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: SizedBox(
      width: 250,
      child: AppText(
        context.l10n.fxHarmonizerAutoChord,
        key: const Key('fx_harmonizer_auto_note'),
        style: TextStyle(
          color: context.surface.textTertiary,
          fontSize: 18,
          height: 1.2,
        ),
      ),
    ),
  );
}

/// The app's own mark, drawn where a pedal has no artwork.
class _PedalMark extends StatelessWidget {
  const new({required this.lit});

  /// Whether the pedal is on.
  final bool lit;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Center(
      child: Icon(
        LucideIcons.audioWaveform,
        size: 48,
        color: lit ? surface.accent : surface.textTertiary,
      ),
    );
  }
}

/// The pedal's title and power in one control, as the accepted design puts it:
/// power belongs to the title button and nowhere else.
class _PedalTitle extends StatelessWidget {
  const new({
    required this.name,
    required this.enabled,
    required this.onTap,
    super.key,
  });

  final String name;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Semantics(
      button: true,
      toggled: enabled,
      label: context.l10n.fxEffectPower(name),
      child: Material(
        color: enabled ? surface.accentSurface : surface.card,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            height: 64,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  LucideIcons.power,
                  size: 28,
                  color: enabled ? surface.accent : surface.textTertiary,
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: AppText(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: enabled
                          ? surface.textPrimary
                          : surface.textTertiary,
                      fontSize: 24,
                      height: 1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
