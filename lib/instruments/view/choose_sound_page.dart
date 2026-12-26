import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_page_route.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/board_keys.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// Opens Choose a sound over the Instruments page for the choice the cubit
/// has open (boards `InstrChooseSound`, `InstrChooseImported`). Leaving it
/// any way but its confirm is Cancel.
Future<void> showChooseSound(BuildContext context) async {
  final cubit = context.read<InstrumentsCubit>();
  if (cubit.state.dialog == null) return;
  await Navigator.of(context).push(
    BoardPageRoute<void>(
      builder: (_) =>
          BlocProvider.value(value: cubit, child: const ChooseSoundPage()),
    ),
  );
  if (!cubit.isClosed && cubit.state.dialog != null) cubit.cancelDialog();
}

/// Choose a sound: the families (and Imported, the presets found on the
/// console and its drives) on the left, the family's sounds or the
/// imported devices and folders in the middle, then the picked sound, or
/// the folder's presets, at the right; the keys under them play what is
/// picked. Cancel and Use (or Add) sit in the header.
class ChooseSoundPage extends StatelessWidget {
  /// Creates a [ChooseSoundPage].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<InstrumentsCubit>().state;
    final dialog = state.dialog;
    final cubit = context.read<InstrumentsCubit>();
    final target = dialog?.targetId == null
        ? null
        : state.instruments.where((i) => i.id == dialog!.targetId).firstOrNull;
    final picked = dialog == null
        ? null
        : dialog.ableton != null
        ? state.pickedPreset?.name
        : dialog.choice == null
        ? null
        : soundName(l10n, dialog.choice!);
    void confirm() {
      unawaited(cubit.confirmDialog(name: picked ?? ''));
      Navigator.of(context).pop();
    }

    final held = context
        .select<InstrumentsCubit, Map<int, int>>((cubit) => cubit.state.held)
        .values
        .toSet();
    final drums = switch (state.dialogSound) {
      PatchSound(:final id) => state.sound(id)?.isDrums ?? false,
      _ => false,
    };
    return Material(
      key: const Key('instruments_sound_dialog'),
      color: context.stagePalette.band,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BoardHeader(
            title: l10n.instrumentsChooseASound,
            subtitle: target == null
                ? l10n.instrumentsForNewInstrument
                : l10n.instrumentsForInstrument(target.name),
            leadingLabel: l10n.instrumentsBack,
            onLeading: () => Navigator.of(context).maybePop(),
            trailing: [
              BoardButton(
                key: const Key('instruments_dialog_cancel'),
                label: l10n.cancel,
                onTap: () => Navigator.of(context).maybePop(),
              ),
              BoardButton(
                key: const Key('instruments_dialog_confirm'),
                primary: true,
                // At the header's right edge: a new name grows it leftward.
                anchor: AlignmentDirectional.centerEnd,
                label: picked == null
                    ? (target == null
                          ? l10n.instrumentsAdd
                          : l10n.instrumentsUseSound)
                    : target == null
                    ? l10n.instrumentsAddNamed(picked)
                    : l10n.instrumentsUseNamed(picked),
                onTap: state.dialogConfirms ? confirm : null,
              ),
            ],
          ),
          if (dialog != null)
            const Expanded(
              child: Padding(
                padding: EdgeInsets.fromLTRB(24, 20, 24, 0),
                child: _Columns(),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
            child: SizedBox(
              height: 244,
              child: drums
                  ? BoardPads(
                      base: 36,
                      held: held,
                      onDown: cubit.press,
                      onUp: cubit.release,
                    )
                  : BoardKeys(
                      base: 60,
                      look: BoardKeysLook.page,
                      held: held,
                      onDown: cubit.press,
                      onUp: cubit.release,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The three columns: Family, then the family's sounds and the picked
/// sound, or the imported devices or folders and the presets.
class _Columns extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<InstrumentsCubit>().state;
    final dialog = state.dialog!;
    final at = dialog.ableton;
    final library = state.ableton;
    if (at != null && library != null) {
      final device = at.device;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          const SizedBox(width: 360, child: _Families()),
          SizedBox(
            width: 380,
            child: _Column(
              title: device == null
                  ? l10n.instrumentsImported
                  : l10n.instrumentsImportedIn(abletonDeviceName(device)),
              child: _ImportedLevel(library: library, at: at),
            ),
          ),
          Expanded(
            child: _Column(
              title: l10n.instrumentsPresets,
              child: _Presets(library: library, at: at),
            ),
          ),
        ],
      );
    }
    final group = state.library
        .where((g) => g.family == dialog.family)
        .firstOrNull;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        const SizedBox(width: 360, child: _Families()),
        Expanded(
          flex: 12,
          child: _Column(
            title: familyName(l10n, dialog.family),
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                for (final sound in group?.sounds ?? const <InstrumentSound>[])
                  _Spaced(
                    child: _SoundRow(
                      key: Key('instruments_sound_${sound.id}'),
                      sound: sound,
                    ),
                  ),
              ],
            ),
          ),
        ),
        SizedBox(
          width: 520,
          child: _Column(
            title: l10n.instrumentsSoundBlock,
            child: const _SoundDetail(),
          ),
        ),
      ],
    );
  }
}

/// A column: its title in small capitals over its rows.
class _Column extends StatelessWidget {
  const new({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 10,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: BoardText(
          title.toUpperCase(),
          size: 18,
          weight: FontWeight.w800,
          color: context.stagePalette.faintText,
          spacing: 1.6,
          height: 1.1,
        ),
      ),
      Expanded(child: child),
    ],
  );
}

/// The gap under each row.
class _Spaced extends StatelessWidget {
  const new({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.only(bottom: 10), child: child);
}

/// Every family with how many sounds it holds, then Imported.
class _Families extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<InstrumentsCubit>().state;
    final dialog = state.dialog!;
    final cubit = context.read<InstrumentsCubit>();
    final library = state.ableton;
    final imported =
        library?.devices.fold<int>(
          0,
          (n, d) => n + d.folders.fold(0, (m, f) => m + f.presets.length),
        ) ??
        0;
    return _Column(
      title: l10n.instrumentsFamilyColumn,
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          for (final group in state.library)
            _Spaced(
              child: BoardRow(
                key: Key('instruments_family_${group.family.name}'),
                name: familyName(l10n, group.family),
                sub: l10n.instrumentsSoundCount(group.sounds.length),
                height: 70,
                selected:
                    dialog.ableton == null && group.family == dialog.family,
                // The encoder starts on the open family.
                autofocus: group.family == dialog.family,
                onTap: () => cubit.pickFamily(group.family),
              ),
            ),
          if (library != null)
            _Spaced(
              child: BoardRow(
                key: const Key('instruments_family_ableton'),
                name: l10n.instrumentsImportedFamily,
                sub: l10n.instrumentsSoundCount(imported),
                height: 70,
                selected: dialog.ableton != null,
                onTap: cubit.openAbleton,
              ),
            ),
        ],
      ),
    );
  }
}

/// One of the family's sounds: In use on the instrument's own, Listening on
/// the one picked.
class _SoundRow extends StatelessWidget {
  const new({required this.sound, super.key});

  final InstrumentSound sound;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<InstrumentsCubit>().state;
    final dialog = state.dialog!;
    final selected = sound.id == dialog.choice;
    final target = dialog.targetId;
    final inUse =
        target != null &&
        state.instruments.any((i) => i.id == target && i.soundId == sound.id);
    return BoardRow(
      name: soundName(l10n, sound.id),
      selected: selected,
      trailing: selected && dialog.listening
          ? const _Listening()
          : inUse
          ? BoardTag(l10n.instrumentsInUse)
          : null,
      onTap: () => context.read<InstrumentsCubit>().pickSound(sound.id),
    );
  }
}

/// Listening: the speaker and the word, in sky.
class _Listening extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => Row(
    key: const Key('instruments_listening'),
    mainAxisSize: MainAxisSize.min,
    spacing: 8,
    children: [
      BoardGlyphView(
        glyph: BoardGlyph.speaker,
        color: context.stagePalette.accent,
        stroke: 2.2,
      ),
      BoardText(
        context.l10n.instrumentsListening,
        size: 20,
        weight: FontWeight.w700,
        color: context.stagePalette.accent,
      ),
    ],
  );
}

/// The picked sound: its name, its family, its three controls at their
/// starting values, and how to hear it.
class _SoundDetail extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<InstrumentsCubit>().state;
    final sound = state.sound(state.dialog!.choice);
    final parameters = sound == null
        ? const <SoundParameter>[]
        : state.parameters[sound.id] ?? const <SoundParameter>[];
    return Container(
      key: const Key('instruments_library_status'),
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: context.stagePalette.detail,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.stagePalette.detailEdge, width: 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (sound == null)
            BoardText(
              l10n.instrumentsLibraryUnavailable,
              size: 22,
              color: context.stagePalette.muted,
              maxLines: 3,
            )
          else ...[
            BoardText(
              soundName(l10n, sound.id),
              size: 32,
              weight: FontWeight.w700,
            ),
            const SizedBox(height: 14),
            BoardText(
              l10n.instrumentsFromSegno(familyName(l10n, sound.family)),
              size: 22,
              color: context.stagePalette.muted,
            ),
            const SizedBox(height: 22),
            for (final (i, parameter) in parameters.indexed)
              if (i < sound.defaults.length)
                Container(
                  height: 56,
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: context.stagePalette.bandRule,
                        width: 2,
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: BoardText(
                          parameterName(l10n, sound.family, parameter.key),
                          size: 22,
                          color: context.stagePalette.muted,
                        ),
                      ),
                      BoardText(
                        parameterValue(parameter, sound.defaults[i]),
                        size: 22,
                        weight: FontWeight.w700,
                      ),
                    ],
                  ),
                ),
          ],
          const Spacer(),
          BoardText(
            l10n.instrumentsPlayToHear,
            size: 20,
            color: context.stagePalette.faintText,
            maxLines: 2,
          ),
        ],
      ),
    );
  }
}

/// The imported devices, or one device's folders (with a row back to the
/// devices); a device with no playable presets is dimmed and says why.
class _ImportedLevel extends StatelessWidget {
  const new({required this.library, required this.at});

  final AbletonLibrary library;
  final AbletonBrowse at;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<InstrumentsCubit>();
    final device = at.device == null ? null : library.byDevice(at.device!);
    if (library.devices.isEmpty) {
      return library.scanning
          ? BoardText(
              l10n.instrumentsAbletonScanning,
              key: const Key('ableton_scanning'),
              size: 20,
              color: context.stagePalette.muted,
            )
          : const _NoPresets();
    }
    return ListView(
      padding: EdgeInsets.zero,
      children: [
        // Each level's first row takes the focus when the level replaces
        // the one the encoder was on.
        if (device == null)
          for (final (i, d) in library.devices.indexed)
            _Spaced(
              child: BoardRow(
                key: Key('ableton_device_${d.device}'),
                autofocus: i == 0,
                name: abletonDeviceName(d.device),
                sub: d.playable
                    ? l10n.instrumentsAbletonPresetCount(
                        d.folders.fold(0, (n, f) => n + f.presets.length),
                      )
                    : l10n.instrumentsAbletonDeviceNotSupported,
                off: !d.playable,
                height: 70,
                onTap: () => cubit.browseAbleton(device: d.device),
              ),
            )
        else ...[
          _Spaced(
            child: BoardLinkRow(
              key: const Key('ableton_crumb_0'),
              autofocus: true,
              label: l10n.instrumentsAllDevices,
              onTap: cubit.browseAbleton,
            ),
          ),
          for (final f in device.folders)
            _Spaced(
              child: BoardRow(
                key: Key('ableton_folder_${f.name}'),
                name: f.saved
                    ? l10n.instrumentsSavedSounds
                    : f.name.isEmpty
                    ? l10n.instrumentsAbletonOtherPresets
                    : f.name,
                sub: l10n.instrumentsAbletonPresetCount(f.presets.length),
                selected: f.name == at.folder,
                height: 70,
                onTap: () =>
                    cubit.browseAbleton(device: device.device, folder: f.name),
              ),
            ),
        ],
      ],
    );
  }
}

/// The open folder's presets; one that cannot play is dimmed and says why.
class _Presets extends StatelessWidget {
  const new({required this.library, required this.at});

  final AbletonLibrary library;
  final AbletonBrowse at;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<InstrumentsCubit>().state;
    final cubit = context.read<InstrumentsCubit>();
    final device = at.device == null ? null : library.byDevice(at.device!);
    final folder = device == null || at.folder == null
        ? null
        : device.folders.where((f) => f.name == at.folder).firstOrNull;
    if (folder == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: BoardText(
          device == null
              ? l10n.instrumentsAbletonChooseDevice
              : l10n.instrumentsAbletonChooseFolder,
          size: 22,
          color: context.stagePalette.muted,
        ),
      );
    }
    return ListView(
      padding: EdgeInsets.zero,
      children: [
        for (final entry in folder.presets)
          _Spaced(
            child: BoardRow(
              key: Key('ableton_preset_${entry.path}'),
              name: entry.name,
              sub: abletonUnplayableText(l10n, entry.unplayable),
              off: entry.unplayable != null,
              selected: entry.path == at.pick,
              trailing: entry.path == at.pick && state.dialog!.listening
                  ? const _Listening()
                  : null,
              onTap: () => cubit.pickPreset(entry.path),
            ),
          ),
      ],
    );
  }
}

/// No imported preset anywhere: where to put them, which ones play, and
/// Look again.
class _NoPresets extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      key: const Key('ableton_no_presets'),
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 14,
      children: [
        BoardText(
          l10n.instrumentsAbletonEmptyTitle,
          size: 26,
          weight: FontWeight.w700,
          maxLines: 2,
        ),
        BoardText(
          l10n.instrumentsAbletonEmptyWhere,
          size: 19,
          color: context.stagePalette.muted,
          height: 1.3,
          maxLines: 6,
        ),
        BoardText(
          l10n.instrumentsAbletonEmptyDevices,
          size: 19,
          color: context.stagePalette.muted,
          height: 1.3,
          maxLines: 6,
        ),
        BoardButton(
          key: const Key('ableton_look_again'),
          label: l10n.instrumentsAbletonLookAgain,
          onTap: context.read<InstrumentsCubit>().lookAgain,
        ),
      ],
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
  PresetUnplayable.rackNotSupported => l10n.instrumentsAbletonRackNotSupported,
  PresetUnplayable.partNotSupported => l10n.instrumentsAbletonPartNotSupported,
  PresetUnplayable.valuesUnreadable => l10n.instrumentsAbletonPresetUnreadable,
};
