import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/storage/view/storage_destinations.dart';
import 'package:storage_repository/storage_repository.dart';

/// What to say about the drive [generation] in place of a finished copy's
/// line: that it is being ejected, why it was not, or that it is safe to
/// remove. Null while nothing has been asked of it, and once it is gone.
({String text, bool failed})? libraryEjectLine(
  AppLocalizations l10n,
  StorageState state,
  int generation,
) {
  final volume = state.volumes
      .where((v) => v.generation == generation)
      .firstOrNull;
  if (volume == null) return null;
  if (volume.status == RemovableVolumeStatus.ejected) {
    return (text: l10n.storageUsbSafeToRemove, failed: false);
  }
  if (ejectWarning(l10n, state, volume) case (_, final words)) {
    return (text: words, failed: true);
  }
  return volume.status == RemovableVolumeStatus.ejecting
      ? (text: l10n.storageUsbEjecting, failed: false)
      : null;
}

/// `Eject` for the drive a copy or a backup just went to, as the Storage page
/// has it: dimmed while something else is written to the drive, `Cancel`
/// while it ejects, and gone once it is out or safe to remove.
class LibraryEjectButton extends StatefulWidget {
  /// Creates the button for the drive [generation].
  const new({required this.generation, super.key});

  /// The drive ([RemovableVolume.generation]).
  final int generation;

  @override
  State<LibraryEjectButton> createState() => _LibraryEjectButtonState();
}

class _LibraryEjectButtonState extends State<LibraryEjectButton> {
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void didUpdateWidget(LibraryEjectButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.generation != widget.generation) _refresh();
  }

  // What holds the drive is read on occasions only, and the last one may have
  // been during the copy that just ended.
  void _refresh() => unawaited(context.read<StorageCubit>().refresh());

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<StorageCubit>();
    final state = context.watch<StorageCubit>().state;
    final volume = state.volumes
        .where((v) => v.generation == widget.generation)
        .firstOrNull;
    final held = (state.holders[widget.generation] ?? const {}).isNotEmpty;
    final action = switch (volume?.status) {
      RemovableVolumeStatus.mounted || RemovableVolumeStatus.readOnly => (
        l10n.storageEject,
        held ? null : () => unawaited(cubit.eject(widget.generation)),
      ),
      RemovableVolumeStatus.ejecting when !state.ejectTaken => (
        l10n.cancel,
        () => unawaited(cubit.cancelEject()),
      ),
      _ => null,
    };
    if (action case (final label, final onTap)) {
      return SetupMorphButton(
        key: const Key('library_eject'),
        label: label,
        onTap: onTap,
      );
    }
    return const SizedBox.shrink();
  }
}
