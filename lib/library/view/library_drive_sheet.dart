import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/view/library_audio_sheets.dart';
import 'package:segno/library/view/library_sheet_route.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:storage_repository/storage_repository.dart';

/// Asks `Which drive?` before a copy or a backup when two or more drives can
/// take it. Returns the chosen drive's generation, or null for `Cancel`.
Future<int?> askLibraryDrive(BuildContext context) {
  final storage = context.read<StorageCubit>();
  return Navigator.of(context).push(
    LibrarySheetRoute<int>(
      barrierLabel: context.l10n.cancel,
      scrim: context.libraryPalette.audioScrim,
      centre: (112 + 1080) / 2,
      builder: (_) =>
          BlocProvider.value(value: storage, child: const LibraryDriveSheet()),
    ),
  );
}

/// `Which drive?`: every drive that takes files, by name with its free space.
///
/// The list follows the drives while the sheet is open and keeps the height
/// it opened with. When the chosen drive is pulled nothing is chosen, so the
/// files never go to another drive on their own.
class LibraryDriveSheet extends StatefulWidget {
  /// Creates the sheet.
  const new({super.key});

  @override
  State<LibraryDriveSheet> createState() => _LibraryDriveSheetState();
}

class _LibraryDriveSheetState extends State<LibraryDriveSheet> {
  static const double _row = 112;
  static const double _gap = 12;

  static List<RemovableVolume> _drives(StorageState state) => [
    for (final volume in state.volumes)
      if (volume.writable) volume,
  ];

  late final StorageCubit _storage = context.read<StorageCubit>();
  late int? _chosen = _drives(_storage.state).firstOrNull?.generation;
  late final int _rows = _drives(_storage.state).length.clamp(2, 4);

  @override
  void initState() {
    super.initState();
    // The free space beside each name is as of now.
    unawaited(_storage.refresh());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<StorageCubit>().state;
    final drives = _drives(state);
    final chosen = drives.any((d) => d.generation == _chosen) ? _chosen : null;
    return LibraryAudioSheet(
      key: const Key('library_drive_sheet'),
      title: l10n.libraryDriveTitle,
      foot: [
        SetupButton(
          key: const Key('library_drive_cancel'),
          label: l10n.cancel,
          onTap: () => Navigator.of(context).pop(),
        ),
        const Spacer(),
        SetupButton(
          key: const Key('library_drive_continue'),
          primary: true,
          label: l10n.libraryDriveContinue,
          onTap: chosen == null
              ? null
              : () => Navigator.of(context).pop(chosen),
        ),
      ],
      child: SizedBox(
        height: _rows * _row + (_rows - 1) * _gap,
        child: drives.isEmpty
            ? Align(
                alignment: Alignment.topLeft,
                child: AppText(
                  l10n.libraryConnectUsb,
                  key: const Key('library_drive_none'),
                  style: TextStyle(
                    color: context.stagePalette.muted,
                    fontSize: 28,
                    height: 1.4,
                  ),
                ),
              )
            : ListView.separated(
                padding: EdgeInsets.zero,
                itemCount: drives.length,
                separatorBuilder: (_, _) => const SizedBox(height: _gap),
                itemBuilder: (context, i) {
                  final drive = drives[i];
                  return LibraryCopyOption(
                    key: Key('library_drive_${drive.generation}'),
                    title: libraryDriveName(l10n, drive.label),
                    body: switch (state.volumeSpace[drive.generation]) {
                      final space? when space.totalBytes > 0 =>
                        l10n.setupStorageDriveSpace(
                          l10n.storageGigabytes(space.freeBytes / 1e9),
                          l10n.setupStorageGb((space.totalBytes / 1e9).round()),
                        ),
                      _ => l10n.storageCapacityUnavailable,
                    },
                    selected: drive.generation == chosen,
                    onTap: () => setState(() => _chosen = drive.generation),
                  );
                },
              ),
      ),
    );
  }
}
