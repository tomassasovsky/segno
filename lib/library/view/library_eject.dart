import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/view/library_audio_tab.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/storage/view/storage_destinations.dart';
import 'package:segno/theme/theme.dart';
import 'package:storage_repository/storage_repository.dart';

/// The line of a finished copy: [done], then in its place that the drive is
/// being ejected or safe to remove. Why an eject failed stands under it.
class LibraryEjectLine extends StatelessWidget {
  /// Creates the line for the drive [generation].
  const new({
    required this.generation,
    required this.done,
    required this.style,
    super.key,
  });

  /// The drive ([RemovableVolume.generation]).
  final int generation;

  /// What the copy says until the drive is ejected, and once it is out.
  final String done;

  /// The line's style.
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<StorageCubit>().state;
    final volume = state.volumes
        .where((v) => v.generation == generation)
        .firstOrNull;
    final text = switch (volume?.status) {
      RemovableVolumeStatus.ejecting => l10n.storageUsbEjecting,
      RemovableVolumeStatus.ejected => l10n.storageUsbSafeToRemove,
      _ => done,
    };
    final warning = volume == null ? null : ejectWarning(l10n, state, volume);
    return Semantics(
      liveRegion: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LibraryFootSwitcher(
            child: AppText(text, key: ValueKey(text), style: style),
          ),
          if (warning case (final key, final words)) ...[
            const SizedBox(height: 6),
            AppText(
              words,
              key: key,
              style: TextStyle(
                color: context.libraryPalette.failure,
                fontSize: 22,
                height: 1.3,
              ),
            ),
          ],
        ],
      ),
    );
  }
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
  void _refresh() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    final cubit = context.read<StorageCubit>()..forgetEjectFailure();
    unawaited(cubit.refresh());
  });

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
    return LibraryFootSwitcher(
      child: switch (action) {
        (final label, final onTap) => SetupMorphButton(
          key: const Key('library_eject'),
          label: label,
          onTap: onTap,
        ),
        null => const SizedBox.shrink(),
      },
    );
  }
}
