import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/performance/cubit/recording_destination_cubit.dart';
import 'package:segno/performance/view/connect_usb_sheet.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/storage/view/storage_destinations.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/theme/setup_palette.dart';
import 'package:storage_repository/storage_repository.dart';

/// Setup > Storage, the SetupStorage board: Internal storage across the top
/// (what is free, how long a recording still fits, and what the disk holds),
/// then the USB drive with where performance recordings go, and Free up
/// space.
///
/// Capacity and the drives are read while the page is open
/// ([StorageCubit.startWatching]); the breakdown is read once on open
/// ([ConsoleFactsCubit.load]), as captures may have been written since the
/// app started. The free figure is the capacity read's alone, so the page
/// never shows two free figures from two reads.
///
/// **Deleting captures asks first**, and the figures afterwards come from a
/// re-read. A build that cannot read the disk says so instead of drawing
/// zeroes as facts.
class StorageSettingsPage extends StatefulWidget {
  /// Creates a [StorageSettingsPage].
  const new({super.key});

  /// How old a capture has to be for Free up space to delete it.
  static const int retentionDays = 30;

  @override
  State<StorageSettingsPage> createState() => _StorageSettingsPageState();
}

class _StorageSettingsPageState extends State<StorageSettingsPage> {
  late final StorageCubit _storage;

  @override
  void initState() {
    super.initState();
    _storage = context.read<StorageCubit>()..startWatching();
    unawaited(context.read<ConsoleFactsCubit>().load());
  }

  @override
  void dispose() {
    _storage.stopWatching();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SetupFrame(
    title: context.l10n.settingsStorageTitle,
    // Scrolls only on a screen shorter than the console's.
    body: LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: const IntrinsicHeight(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _InternalBlock(),
                SizedBox(height: 12),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: _UsbBlock()),
                      SizedBox(width: 12),
                      Expanded(child: _FreeUpBlock()),
                    ],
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

/// Bytes as decimal gigabytes, the figure printed on a drive's own label.
double _gigabytes(int bytes) => bytes / 1000000000;

/// A free or total figure: whole gigabytes from 10 up, as the board prints
/// `36 GB`, and one decimal below, so a nearly full disk does not read `0`.
String _roundGigabytes(AppLocalizations l10n, int bytes) {
  final gb = _gigabytes(bytes);
  return gb >= 10 ? l10n.setupStorageGb(gb.round()) : l10n.storageGigabytes(gb);
}

/// A muted 20 px line: a block's sentence.
TextStyle _sentence(BuildContext context) =>
    TextStyle(fontSize: 20, color: context.setupPalette.muted, height: 1.2);

/// An amber 20 px line: a warning under what it is about.
TextStyle _warning(BuildContext context) =>
    TextStyle(fontSize: 20, color: context.setupPalette.amber, height: 1.2);

/// Internal storage: the free figure, the recording estimate, the bar of
/// what is on the disk and its legend.
class _InternalBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final storage = context.watch<StorageCubit>().state;
    final facts = context.watch<ConsoleFactsCubit>().state;
    final usage = facts.hasStorage ? facts.storage : null;
    final space = switch (storage.internalSpace) {
      final space? when space.totalBytes > 0 => space,
      _ => null,
    };
    // The capacity read when there is one; the breakdown's own otherwise.
    final total =
        space?.totalBytes ??
        switch (usage) {
          final u? =>
            u.sessionBytes +
                u.captureBytes +
                u.pluginBytes +
                u.systemBytes +
                u.freeBytes,
          null => null,
        };
    final free = space?.freeBytes ?? usage?.freeBytes;
    final time = storage.recordingTime;
    final segments = [
      if (usage != null) ...[
        (
          l10n.storageSessionsTitle,
          usage.sessionBytes,
          context.setupPalette.storageSessions,
        ),
        (
          l10n.storageCapturesTitle,
          usage.captureBytes,
          context.setupPalette.storageCaptures,
        ),
        (
          l10n.setupStoragePlugins,
          usage.pluginBytes,
          context.setupPalette.storagePlugins,
        ),
        (
          l10n.storageSystemTitle,
          usage.systemBytes,
          context.setupPalette.storageSystem,
        ),
      ] else if (total != null && free != null)
        // No breakdown: what is used, in one unnamed part.
        ('', total - free, context.setupPalette.trackFill),
    ];

    return SetupBlock(
      key: const Key('storage_internal'),
      title: l10n.setupStorageInternal,
      gap: 18,
      children: [
        if (total != null && free != null)
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                _roundGigabytes(l10n, free),
                key: const Key('storage_internal_free'),
                style: TextStyle(
                  fontSize: 64,
                  fontWeight: FontWeight.w700,
                  color: context.setupPalette.ink,
                  height: 1,
                ),
              ),
              const SizedBox(width: 14),
              Flexible(
                child: Text(
                  [
                    l10n.setupStorageFreeOfTotal(_roundGigabytes(l10n, total)),
                    if (time != null)
                      if (time.inMinutes == 0)
                        l10n.setupStorageNoRecording
                      else if (time.inHours == 0)
                        l10n.setupStorageMinutes(time.inMinutes)
                      else
                        l10n.setupStorageHours(time.inHours),
                  ].join(' '),
                  key: const Key('storage_recording_time'),
                  style: TextStyle(
                    fontSize: 24,
                    color: context.setupPalette.muted,
                    height: 1.2,
                  ),
                ),
              ),
            ],
          )
        else
          Text(
            // Nothing while the read is in flight.
            facts.settled ? l10n.storageCapacityUnavailable : '',
            key: const Key('storage_internal_unavailable'),
            style: TextStyle(
              fontSize: 24,
              color: context.setupPalette.muted,
              height: 1.2,
            ),
          ),
        _StorageBar(
          parts: [
            for (final (_, bytes, colour) in segments)
              (fraction: total == null ? 0 : bytes / total, colour: colour),
          ],
        ),
        Wrap(
          spacing: 36,
          runSpacing: 10,
          children: [
            for (final (name, bytes, colour) in segments)
              if (name.isNotEmpty)
                _LegendItem(
                  name: name,
                  value: l10n.storageGigabytes(_gigabytes(bytes)),
                  colour: colour,
                ),
            if (free != null)
              _LegendItem(
                key: const Key('storage_legend_free'),
                name: l10n.setupStorageFreeLegend,
                value: _roundGigabytes(l10n, free),
              ),
          ],
        ),
        if (storage.lowInternalSpace)
          Text(
            l10n.storageLowInternal,
            key: const Key('storage_low_space_banner'),
            style: _warning(context),
          ),
      ],
    );
  }
}

/// One part of the storage bar: its share of the disk and its colour.
typedef _BarPart = ({double fraction, Color colour});

/// The storage bar: 48 high, radius 12 on the track ground, each part its
/// share of the width with 3 px between parts; the rest is free.
class _StorageBar extends StatelessWidget {
  const new({required this.parts});

  final List<_BarPart> parts;

  @override
  Widget build(BuildContext context) => ClipRRect(
    key: const Key('storage_internal_bar'),
    borderRadius: BorderRadius.circular(12),
    child: SizedBox(
      height: 48,
      child: CustomPaint(
        painter: _StorageBarPainter(parts, setupPalette: context.setupPalette),
      ),
    ),
  );
}

class _StorageBarPainter extends CustomPainter {
  new(this.parts, {required this.setupPalette});

  final SetupPalette setupPalette;

  final List<_BarPart> parts;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = setupPalette.track);
    var x = 0.0;
    for (final (i, part) in parts.indexed) {
      if (i > 0) x += 3;
      final width = (part.fraction.clamp(0.0, 1.0) * size.width).clamp(
        0.0,
        size.width - x,
      );
      canvas.drawRect(
        Rect.fromLTWH(x, 0, width, size.height),
        Paint()..color = part.colour,
      );
      x += width;
    }
  }

  @override
  bool shouldRepaint(_StorageBarPainter oldDelegate) =>
      oldDelegate.parts.length != parts.length ||
      [for (final (i, part) in parts.indexed) part != oldDelegate.parts[i]]
          .any((changed) => changed) ||
      oldDelegate.setupPalette != setupPalette;
}

/// One legend entry: a 16 px swatch (an outline for free), the name, and the
/// figure in bold muted.
class _LegendItem extends StatelessWidget {
  const new({required this.name, required this.value, this.colour, super.key});

  final String name;
  final String value;

  /// Null: the outlined free swatch.
  final Color? colour;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 16,
        height: 16,
        decoration: BoxDecoration(
          color: colour,
          borderRadius: BorderRadius.circular(4),
          border: colour == null
              ? Border.all(color: context.setupPalette.line, width: 2)
              : null,
        ),
      ),
      const SizedBox(width: 10),
      Text(
        name,
        style: TextStyle(
          fontSize: 21,
          color: context.setupPalette.ink,
          height: 1.2,
        ),
      ),
      const SizedBox(width: 10),
      Text(
        value,
        style: TextStyle(
          fontSize: 21,
          fontWeight: FontWeight.w700,
          color: context.setupPalette.muted,
          height: 1.2,
        ),
      ),
    ],
  );
}

/// The USB drive block: each drive (or the empty stick), then where
/// performance recordings save to.
class _UsbBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<StorageCubit>().state;
    return SetupBlock(
      key: const Key('storage_usb'),
      title: l10n.storageUsbTitle,
      help: l10n.setupStorageUsbHelp,
      gap: 16,
      children: [
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 160),
            reverseDuration: const Duration(milliseconds: 120),
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeOut,
            child: state.volumes.isEmpty
                ? const _NoDrive(key: Key('storage_drive_none'))
                : SingleChildScrollView(
                    key: const Key('storage_usb_drives'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (i, volume) in state.volumes.indexed) ...[
                          if (i > 0) const SizedBox(height: 24),
                          _Drive(
                            key: Key('storage_drive_${volume.generation}'),
                            volume: volume,
                            state: state,
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
        ),
        const _SaveTo(),
      ],
    );
  }
}

/// No drive: the dashed stick and what a drive is for.
class _NoDrive extends StatelessWidget {
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      children: [
        const _Stick(dashed: true),
        const SizedBox(width: 28),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.setupStorageNoDrive,
                style: SetupText.blockTitle(context),
              ),
              const SizedBox(height: 6),
              Text(l10n.setupStorageNoDriveBody, style: _sentence(context)),
            ],
          ),
        ),
      ],
    );
  }
}

/// The board's USB stick, 90 by 150: dashed in the line colour with no
/// drive, solid in the dim colour for a drive that is there.
class _Stick extends StatelessWidget {
  const new({required this.dashed});

  final bool dashed;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 90,
    height: 150,
    child: CustomPaint(
      painter: _StickPainter(
        dashed: dashed,
        setupPalette: context.setupPalette,
      ),
    ),
  );
}

class _StickPainter extends CustomPainter {
  const new({required this.dashed, required this.setupPalette});

  final SetupPalette setupPalette;

  final bool dashed;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = dashed ? setupPalette.line : setupPalette.dim;
    for (final rect in [
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(26, 4, 38, 36),
        const Radius.circular(4),
      ),
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(10, 40, 70, 106),
        const Radius.circular(14),
      ),
    ]) {
      final path = Path()..addRRect(rect);
      if (!dashed) {
        canvas.drawPath(path, paint);
        continue;
      }
      // The board's 7 on, 6 off.
      for (final metric in path.computeMetrics()) {
        for (var d = 0.0; d < metric.length; d += 13) {
          canvas.drawPath(metric.extractPath(d, d + 7), paint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_StickPainter oldDelegate) =>
      oldDelegate.dashed != dashed || oldDelegate.setupPalette != setupPalette;
}

/// One drive: the stick, what it is or what is happening to it, its space
/// or why there is none, a warning when an eject went wrong, and Eject or
/// Cancel.
class _Drive extends StatelessWidget {
  const new({required this.volume, required this.state, super.key});

  final RemovableVolume volume;
  final StorageState state;

  /// The names the image's unsupported filesystems are shown by; anything
  /// else is shown as udev names it, upper-cased.
  static const _fsNames = {
    'hfsplus': 'HFS+',
    'apfs': 'APFS',
    'btrfs': 'Btrfs',
    'crypto_LUKS': 'LUKS',
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<StorageCubit>();
    final generation = volume.generation;
    final label = volumeLabel(l10n, volume);
    final holders = state.holders[generation] ?? const {};
    final readers = state.readers[generation] ?? const {};
    final space = switch (state.volumeSpace[generation]) {
      final space? when space.totalBytes > 0 => l10n.setupStorageDriveSpace(
        l10n.storageGigabytes(_gigabytes(space.freeBytes)),
        l10n.setupStorageGb(_gigabytes(space.totalBytes).round()),
      ),
      _ => l10n.storageCapacityUnavailable,
    };
    final inUse = holders.isEmpty
        ? label
        : l10n.storageUsbInUse(
            label,
            [for (final p in holders) _purposeWords(l10n, p)].join(', '),
          );
    final (title, line) = switch (volume.status) {
      RemovableVolumeStatus.mounted => (
        readers.isEmpty
            ? inUse
            : l10n.storageUsbReading(
                inUse,
                [for (final p in readers) _readWords(l10n, p)].join(', '),
              ),
        space,
      ),
      RemovableVolumeStatus.readOnly => (l10n.storageUsbReadOnly(label), space),
      RemovableVolumeStatus.ejecting => (l10n.storageUsbEjecting, space),
      RemovableVolumeStatus.ejected => (
        l10n.storageUsbSafeToRemove,
        l10n.storageUsbSafeToRemoveBody,
      ),
      RemovableVolumeStatus.unsupported => (
        label,
        volume.fsType == 'none'
            ? l10n.storageUsbUnformatted
            : l10n.storageUsbUnsupported(
                _fsNames[volume.fsType] ?? volume.fsType.toUpperCase(),
              ),
      ),
      RemovableVolumeStatus.mountFailed => (label, l10n.storageUsbMountFailed),
    };
    final warning = switch (generation) {
      _ when state.ejectFailed == generation => (
        const Key('storage_eject_failed'),
        switch (state.ejectBlockedBy) {
          final kind? => l10n.operationBusy(kind.name),
          null => l10n.storageEjectFailed,
        },
      ),
      _ when state.ejectStuck == generation => (
        const Key('storage_eject_stuck'),
        l10n.storageEjectStuck,
      ),
      _
          when state.ejectTaken &&
              volume.status == RemovableVolumeStatus.ejecting =>
        (const Key('storage_eject_underway'), l10n.storageEjectUnderway),
      _ => null,
    };
    // Eject is unavailable while something writes to the drive; the title
    // names the work.
    final action = switch (volume.status) {
      RemovableVolumeStatus.mounted || RemovableVolumeStatus.readOnly => (
        l10n.storageEject,
        holders.isEmpty ? () => unawaited(cubit.eject(generation)) : null,
      ),
      RemovableVolumeStatus.ejecting when !state.ejectTaken => (
        l10n.cancel,
        () => unawaited(cubit.cancelEject()),
      ),
      _ => null,
    };
    return Row(
      children: [
        const _Stick(dashed: false),
        const SizedBox(width: 28),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: SetupText.blockTitle(context)),
              const SizedBox(height: 6),
              Text(line, style: _sentence(context)),
              if (warning case (final key, final words)) ...[
                const SizedBox(height: 6),
                Text(words, key: key, style: _warning(context)),
              ],
              // Eject turns into Cancel and back as one button.
              if (action case (final label, final onTap)) ...[
                const SizedBox(height: 14),
                SetupMorphButton(
                  key: const Key('storage_drive_action'),
                  label: label,
                  onTap: onTap,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  static String _readWords(AppLocalizations l10n, ReadPurpose purpose) =>
      switch (purpose) {
        ReadPurpose.presetScan => l10n.storagePurposePresetScan,
      };

  static String _purposeWords(AppLocalizations l10n, WritePurpose purpose) =>
      switch (purpose) {
        WritePurpose.recording => l10n.storagePurposeRecording,
        WritePurpose.copy => l10n.storagePurposeCopy,
        WritePurpose.export => l10n.storagePurposeExport,
        WritePurpose.backup => l10n.storagePurposeBackup,
        WritePurpose.update => l10n.storagePurposeUpdate,
      };
}

/// Performance recordings save to: Internal, then each drive by name (or
/// `USB drive`, which opens the Connect USB sheet, when none is plugged in).
/// The same choice and rules as the recorder's Save to, locked while a take
/// records.
class _SaveTo extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final destination = context.watch<RecordingDestinationCubit>();
    final recorder = context.watch<PerformanceRecorderCubit>().state;
    final state = destination.state;
    final rate = state.bytesPerSecond * RecordingDestinationCubit.headroom;
    final required = rate > 0 ? rate : null;
    final offered = offeredDestinations(state.volumes);
    final unlocked = switch (recorder) {
      PerformanceRecorderIdle() || PerformanceRecorderCompleted() => true,
      PerformanceRecorderArmed() ||
      PerformanceRecorderFinalizing() ||
      PerformanceRecorderRendering() => false,
    };
    // Null stands for `USB drive` with no drive to choose.
    final values = <StorageDestination?>[
      const StorageDestination.internal(),
      if (offered.isEmpty)
        null
      else
        for (final volume in offered)
          StorageDestination.removable(volume.generation),
    ];
    RemovableVolume? volumeOf(StorageDestination? value) => switch (value) {
      RemovableDestination(:final generation) =>
        offered.where((v) => v.generation == generation).firstOrNull,
      _ => null,
    };
    final refusals = [
      for (final volume in offered) ?destinationRefusal(l10n, volume, required),
    ];
    return Column(
      key: const Key('storage_save_to'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.setupStorageSaveTo,
          style: TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.w700,
            color: context.setupPalette.ink,
            height: 1.2,
          ),
        ),
        const SizedBox(height: 10),
        SetupChoice<StorageDestination?>(
          values: values,
          selected: state.destination,
          label: (value) => switch (value) {
            InternalDestination() => l10n.storageInternalTitle,
            RemovableDestination() => volumeLabel(l10n, volumeOf(value)!),
            null => l10n.storageUsbTitle,
          },
          keyOf: (value) => Key(switch (value) {
            InternalDestination() => 'storage_save_to_internal',
            RemovableDestination(:final generation) =>
              'storage_save_to_usb_$generation',
            null => 'storage_save_to_connect_usb',
          }),
          enabled: (value) => switch (value) {
            RemovableDestination() =>
              destinationRefusal(l10n, volumeOf(value)!, required) == null,
            _ => true,
          },
          onChanged: unlocked
              ? (value) => value == null
                    ? unawaited(showConnectUsbSheet(context))
                    : unawaited(destination.choose(value))
              : null,
        ),
        for (final refusal in refusals) ...[
          const SizedBox(height: 8),
          Text(refusal, style: SetupText.help(context)),
        ],
      ],
    );
  }
}

/// Free up space: what captures take, the button that deletes the old ones
/// where the build can, and the way to the Library for sessions.
class _FreeUpBlock extends StatelessWidget {
  const new();

  Future<void> _deleteCaptures(BuildContext context) async {
    final l10n = context.l10n;
    final cubit = context.read<ConsoleFactsCubit>();
    final confirmed = await showConfirmSheet(
      context,
      title: l10n.storageDeleteCapturesTitle,
      body: l10n.storageDeleteCapturesConfirmBody(
        StorageSettingsPage.retentionDays,
      ),
      confirmLabel: l10n.storageDeleteCapturesConfirm,
      destructive: true,
    );
    if (!confirmed) return;
    await cubit.deleteCapturesOlderThan(StorageSettingsPage.retentionDays);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<ConsoleFactsCubit>().state;
    final usage = state.storage;
    return SetupBlock(
      key: const Key('storage_free_up'),
      title: l10n.setupStorageFreeUp,
      children: [
        Text(
          // Nothing claimed while the read is in flight: an answer that has
          // not arrived is not an answer of no.
          state.hasStorage
              ? l10n.setupStorageCaptures(
                  l10n.storageGigabytes(_gigabytes(usage.captureBytes)),
                )
              : state.settled
              ? l10n.storageUnknown
              : l10n.setupStorageCapturesPlain,
          key: const Key('storage_captures_sentence'),
          style: _sentence(context),
        ),
        // Only where there is a delete: a console cannot remove captures.
        if (state.canDeleteCaptures)
          Row(
            children: [
              SetupButton(
                key: const Key('storage_delete_captures'),
                label: l10n.setupStorageDeleteCaptures(
                  StorageSettingsPage.retentionDays,
                ),
                onTap: state.hasStorage && !state.busy
                    ? () => unawaited(_deleteCaptures(context))
                    : null,
              ),
            ],
          ),
        // What the delete did says so under its button: a refused write, how
        // many went, or that none was old enough. The figures stay.
        if (state.actionFailed)
          Text(
            l10n.storageActionFailed,
            key: const Key('storage_action_failed'),
            style: _warning(context),
          )
        else if (state.deletedCaptures case final deleted?)
          Text(
            deleted == 0
                ? l10n.setupStorageNoOldCaptures(
                    StorageSettingsPage.retentionDays,
                  )
                : l10n.setupStorageDeletedCaptures(deleted),
            key: const Key('storage_deleted_captures'),
            style: _sentence(context),
          ),
        SetupLinkRow(
          key: const Key('storage_open_library'),
          label: l10n.storageSessionsTitle,
          sub: l10n.setupStorageSessionsSub,
          last: true,
          onTap: () => unawaited(openLibrary()),
        ),
      ],
    );
  }
}
