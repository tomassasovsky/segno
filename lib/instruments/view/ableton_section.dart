import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// The sound dialog's Ableton section (SEG-109 P6, pen 54 `Ableton
/// devices`, `Ableton presets`, `No presets`): a breadcrumb over one level
/// of the Live presets found, device, then folder, then preset. Unsupported
/// devices and unplayable presets are dimmed but still open, so the status
/// line can say why they do not play.
class AbletonSection extends StatelessWidget {
  /// Creates an [AbletonSection].
  const new({required this.library, required this.at, super.key});

  /// What was found.
  final AbletonLibrary library;

  /// The level shown.
  final AbletonBrowse at;

  /// The section's width.
  static const double width = 854;

  /// The list's top under the breadcrumb.
  static const double listTop = 80;

  /// The list's height.
  static const double listHeight = 516;

  @override
  Widget build(BuildContext context) {
    final device = at.device == null ? null : library.byDevice(at.device!);
    final folder = device == null || at.folder == null
        ? null
        : device.folders.where((f) => f.name == at.folder).firstOrNull;
    final empty = library.devices.isEmpty && !library.scanning;
    return SizedBox(
      width: width,
      height: listTop + listHeight,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: 64,
            child: _Breadcrumb(at: at, scanning: library.scanning),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: listTop,
            height: listHeight,
            child: empty
                ? const Align(alignment: Alignment.topLeft, child: _NoPresets())
                : _Level(
                    key: ValueKey((at.device, at.folder)),
                    library: library,
                    at: at,
                    device: device,
                    folder: folder,
                  ),
          ),
        ],
      ),
    );
  }
}

/// One level's rows. Entering it moves focus to its first row, or to the
/// picked preset, as the pen draws it.
class _Level extends StatefulWidget {
  const new({
    required this.library,
    required this.at,
    required this.device,
    required this.folder,
    super.key,
  });

  final AbletonLibrary library;
  final AbletonBrowse at;
  final AbletonDeviceGroup? device;
  final AbletonFolder? folder;

  @override
  State<_Level> createState() => _LevelState();
}

class _LevelState extends State<_Level> {
  final _focus = FocusNode(debugLabel: 'ableton_level');

  @override
  void initState() {
    super.initState();
    _focusSoon();
  }

  @override
  void didUpdateWidget(_Level oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.at.pick != widget.at.pick) _focusSoon();
  }

  void _focusSoon() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _focus.requestFocus();
  });

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final library = widget.library;
    final at = widget.at;
    final device = widget.device;
    final folder = widget.folder;
    return ListView(
      padding: EdgeInsets.zero,
      children: [
        if (folder != null)
          for (final (i, entry) in folder.presets.indexed)
            _PresetRow(
              entry: entry,
              selected: entry.path == at.pick,
              focusNode: (at.pick == null ? i == 0 : entry.path == at.pick)
                  ? _focus
                  : null,
            )
        else if (device != null)
          for (final (i, f) in device.folders.indexed)
            _BrowseRow(
              key: Key('ableton_folder_${f.name}'),
              name: f.name.isEmpty
                  ? context.l10n.instrumentsAbletonOtherPresets
                  : f.name,
              playable: true,
              detail: context.l10n.instrumentsAbletonPresetCount(
                f.presets.length,
              ),
              focusNode: i == 0 ? _focus : null,
              onTap: () => context.read<InstrumentsCubit>().browseAbleton(
                device: device.device,
                folder: f.name,
              ),
            )
        else
          for (final (i, d) in library.devices.indexed)
            _BrowseRow(
              key: Key('ableton_device_${d.device}'),
              name: abletonDeviceName(d.device),
              playable: d.playable,
              detail: d.playable
                  ? context.l10n.instrumentsAbletonPresetCount(
                      d.folders.fold(0, (n, f) => n + f.presets.length),
                    )
                  : context.l10n.instrumentsAbletonDeviceNotSupported,
              focusNode: i == 0 ? _focus : null,
              onTap: () => context.read<InstrumentsCubit>().browseAbleton(
                device: d.device,
              ),
            ),
      ],
    );
  }
}

/// Ableton > device > folder: each level above the shown one goes back to
/// it; the shown one is plain text. Looking for presets shows at the right
/// while Internal or a drive is read.
class _Breadcrumb extends StatelessWidget {
  const new({required this.at, required this.scanning});

  final AbletonBrowse at;
  final bool scanning;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final cubit = context.read<InstrumentsCubit>();
    final device = at.device;
    final folder = at.folder;
    final levels = <(String, VoidCallback?)>[
      (
        l10n.instrumentsAbletonFamily,
        device == null ? null : cubit.browseAbleton,
      ),
      if (device != null)
        (
          abletonDeviceName(device),
          folder == null ? null : () => cubit.browseAbleton(device: device),
        ),
      if (folder != null)
        (folder.isEmpty ? l10n.instrumentsAbletonOtherPresets : folder, null),
    ];
    return Row(
      children: [
        for (final (i, (name, onTap)) in levels.indexed) ...[
          if (i > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Icon(
                LucideIcons.chevronRight,
                size: 22,
                color: surface.frameText,
              ),
            ),
          if (onTap == null)
            PanelText(name, key: Key('ableton_crumb_$i'), size: 24)
          else
            PanelButton(
              key: Key('ableton_crumb_$i'),
              padding: 24,
              label: name,
              onTap: onTap,
            ),
        ],
        const Spacer(),
        if (scanning) ...[
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: surface.frameCrumb,
            ),
          ),
          const SizedBox(width: 12),
          PanelText(
            l10n.instrumentsAbletonScanning,
            key: const Key('ableton_scanning'),
            size: 21,
          ),
        ],
      ],
    );
  }
}

/// A device or a folder: its name (dimmed when its presets cannot play),
/// how many presets it holds or why not, and the chevron into it.
class _BrowseRow extends StatelessWidget {
  const new({
    required this.name,
    required this.playable,
    required this.detail,
    required this.focusNode,
    required this.onTap,
    super.key,
  });

  final String name;
  final bool playable;
  final String detail;
  final FocusNode? focusNode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: PanelButton(
        padding: 24,
        alignStart: true,
        focusNode: focusNode,
        semanticLabel: '$name, $detail',
        onTap: onTap,
        child: Row(
          children: [
            Expanded(
              child: PanelText(
                name,
                size: 24,
                color: playable ? null : surface.panelQuiet,
              ),
            ),
            const SizedBox(width: 16),
            PanelText(detail, size: playable ? 20 : 19, mono: playable),
            const SizedBox(width: 20),
            Icon(LucideIcons.chevronRight, size: 22, color: surface.frameText),
          ],
        ),
      ),
    );
  }
}

/// A preset: its name (dimmed, with why, when it cannot play) and where it
/// was found. Picking it only picks it.
class _PresetRow extends StatelessWidget {
  const new({
    required this.entry,
    required this.selected,
    required this.focusNode,
  });

  final AbletonPresetEntry entry;
  final bool selected;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final reason = abletonUnplayableText(l10n, entry.unplayable);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: PanelButton(
        key: Key('ableton_preset_${entry.path}'),
        height: 76,
        padding: 24,
        alignStart: true,
        focusNode: focusNode,
        selected: selected,
        tone: selected ? PanelButtonTone.selected : PanelButtonTone.plain,
        semanticLabel: [entry.name, ?reason].join(', '),
        onTap: () => context.read<InstrumentsCubit>().pickPreset(entry.path),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  PanelText(
                    entry.name,
                    size: reason == null ? 24 : 21,
                    color: reason == null ? null : surface.panelQuiet,
                  ),
                  if (reason != null) ...[
                    const SizedBox(height: 4),
                    PanelText(reason, size: 18),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 16),
            _PlaceChip(place: entry.place),
          ],
        ),
      ),
    );
  }
}

/// Where a preset was found: Internal, or the drive's name.
class _PlaceChip extends StatelessWidget {
  const new({required this.place});

  final PresetPlace place;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 15),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: surface.panelChipFill,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: surface.panelChipLine),
      ),
      child: PanelText(abletonPlaceText(context.l10n, place), size: 18),
    );
  }
}

/// No preset anywhere: where to put them, which ones play, and Look
/// again, which takes focus.
class _NoPresets extends StatefulWidget {
  const new();

  @override
  State<_NoPresets> createState() => _NoPresetsState();
}

class _NoPresetsState extends State<_NoPresets> {
  final _focus = FocusNode(debugLabel: 'ableton_look_again');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PanelBox(
      key: const Key('ableton_no_presets'),
      width: AbletonSection.width,
      height: 400,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(40, 48, 64, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PanelText(l10n.instrumentsAbletonEmptyTitle, size: 30),
            const SizedBox(height: 34),
            PanelText(l10n.instrumentsAbletonEmptyWhere, size: 21, maxLines: 3),
            const SizedBox(height: 20),
            PanelText(
              l10n.instrumentsAbletonEmptyDevices,
              size: 21,
              maxLines: 3,
            ),
            const SizedBox(height: 40),
            // A row lets the button take its label's width, as in the pen.
            Row(
              children: [
                PanelButton(
                  key: const Key('ableton_look_again'),
                  padding: 24,
                  focusNode: _focus,
                  tone: PanelButtonTone.quiet,
                  label: l10n.instrumentsAbletonLookAgain,
                  onTap: context.read<InstrumentsCubit>().lookAgain,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Why a preset cannot play, or null when it plays.
String? abletonUnplayableText(
  AppLocalizations l10n,
  PresetUnplayable? reason,
) => switch (reason) {
  null => null,
  PresetUnplayable.deviceNotSupported =>
    l10n.instrumentsAbletonDeviceNotSupported,
  PresetUnplayable.partNotSupported => l10n.instrumentsAbletonPartNotSupported,
  PresetUnplayable.valuesUnreadable => l10n.instrumentsAbletonPresetUnreadable,
};

/// Where a preset was found, in words.
String abletonPlaceText(AppLocalizations l10n, PresetPlace place) =>
    switch (place) {
      InternalPresets() => l10n.instrumentsAbletonPlaceInternal,
      DrivePresets(:final label) => l10n.instrumentsAbletonPlaceUsb(label),
    };

/// The Ableton section's status: what to choose next, or the picked
/// preset with where it is or why it cannot play.
String abletonStatus(
  AppLocalizations l10n,
  AbletonLibrary library,
  AbletonBrowse at,
  AbletonPresetEntry? picked, {
  required bool listening,
}) {
  if (picked != null) {
    if (listening) return l10n.instrumentsLibraryAuditioning(picked.name);
    return l10n.instrumentsAbletonPicked(
      picked.name,
      abletonUnplayableText(l10n, picked.unplayable) ??
          abletonPlaceText(l10n, picked.place),
    );
  }
  if (library.devices.isEmpty && !library.scanning) {
    return l10n.instrumentsAbletonNoPresetsStatus;
  }
  if (at.device == null) return l10n.instrumentsAbletonChooseDevice;
  if (at.folder == null) return l10n.instrumentsAbletonChooseFolder;
  return l10n.instrumentsAbletonChoosePreset;
}
