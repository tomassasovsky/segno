import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/cubit/library_sounds_cubit.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/theme/theme.dart';

/// The Backups page's My sounds card (`LibBackups`), under the backups:
/// `My sounds · 12 saved, 3 on SEGNO USB`, its note, the line, and
/// `Add N from USB` beside `Copy N to USB`. Shown while a drive can be read.
class LibrarySoundsCard extends StatefulWidget {
  /// Creates the card.
  const new({super.key});

  @override
  State<LibrarySoundsCard> createState() => _LibrarySoundsCardState();
}

class _LibrarySoundsCardState extends State<LibrarySoundsCard> {
  /// What the last `Add N from USB` did, shown in the line until a copy
  /// starts: how many it added and replaced, or null when saving failed.
  ({int added, int replaced})? _result;

  /// Whether the last add failed to save.
  bool _addFailed = false;

  /// Whether an add is asking or saving: Add waits for it.
  bool _adding = false;

  /// The drive [_result] is about; another drive shows its own line.
  int? _addedOn;

  Future<void> _add(List<FxUserPreset> drive) async {
    setState(() => _adding = true);
    try {
      await _addFrom(drive);
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _addFrom(List<FxUserPreset> drive) async {
    final presets = context.read<FxPresetsCubit>();
    // One sound per name, as My sounds keeps them.
    final seen = <String>{};
    final onDrive = [
      for (final sound in drive)
        if (sound.name.trim().isNotEmpty &&
            seen.add(sound.name.trim().toLowerCase()))
          sound,
    ];
    final clashes = [
      for (final sound in onDrive)
        if (fxPresetNamed(presets.state, sound.name) != null) sound.name,
    ];
    var replace = false;
    if (clashes.isNotEmpty) {
      final answer = await showSystemSheet<bool>(
        context,
        builder: (_) => LibrarySoundsClashSheet(
          names: clashes,
          others: onDrive.length - clashes.length,
        ),
      );
      if (answer == null || !mounted) return;
      replace = answer;
    }
    try {
      await presets.addFromDrive(onDrive, replaceSameNames: replace);
    } on Object {
      if (mounted) _show(null);
      return;
    }
    if (!mounted) return;
    _show((
      added: onDrive.length - clashes.length,
      replaced: replace ? clashes.length : 0,
    ));
  }

  void _show(({int added, int replaced})? result) => setState(() {
    _result = result;
    _addFailed = result == null;
    _addedOn = context.read<LibrarySoundsCubit>().state.drive;
  });

  void _copy(List<FxUserPreset> saved) {
    setState(() {
      _result = null;
      _addFailed = false;
    });
    unawaited(context.read<LibrarySoundsCubit>().copyToDrive(saved));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final sounds = context.watch<LibrarySoundsCubit>().state;
    if (sounds.drive == null) return const SizedBox.shrink();
    final here = sounds.drive == _addedOn;
    final added = here ? _result : null;
    final addFailed = here && _addFailed;
    final saved = context.watch<FxPresetsCubit>().state;
    final drive = context.select<LibraryCubit, String>(
      (c) =>
          switch (c.state.volumes.where((v) => v.readable).firstOrNull?.label) {
            final label? when label.isNotEmpty => label,
            _ => l10n.libraryUsbDrive,
          },
    );
    final copying = sounds.copy == LibrarySoundsCopy.copying;
    final failed =
        addFailed ||
        added == null &&
            (sounds.copy == LibrarySoundsCopy.failed ||
                sounds.copy == LibrarySoundsCopy.busy);
    final line = switch ((added, sounds.copy)) {
      _ when addFailed => l10n.libraryAddFromUsbFailed,
      ((added: final n, replaced: 0), _) => l10n.libraryAddedFromUsb(n),
      ((added: 0, replaced: final r), _) => l10n.libraryReplacedFromUsb(r),
      ((added: final n, replaced: final r), _) =>
        l10n.libraryAddedReplacedFromUsb(n, r),
      (null, LibrarySoundsCopy.copied) => l10n.libraryCopiedToUsb(
        sounds.copied,
      ),
      (null, LibrarySoundsCopy.failed) => l10n.libraryCopyToUsbFailed,
      (null, LibrarySoundsCopy.busy) => l10n.libraryCopyToUsbBusy,
      _ => l10n.libraryMySoundsLine,
    };
    return Container(
      key: const Key('library_sounds'),
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
      decoration: BoxDecoration(
        color: LibraryPalette.well,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: StagePalette.bandRule, width: 2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: AppText(
                  l10n.libraryMySounds(
                    saved.length,
                    sounds.onDrive.length,
                    drive,
                  ),
                  key: const Key('library_sounds_heading'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: StagePalette.ink,
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                    height: 1.2,
                  ),
                ),
              ),
              AppText(
                l10n.libraryMySoundsNote,
                style: const TextStyle(
                  color: StagePalette.muted,
                  fontSize: 20,
                  height: 1.2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: AppText(
                  line,
                  key: const Key('library_sounds_line'),
                  style: TextStyle(
                    color: failed ? LibraryPalette.failure : StagePalette.muted,
                    fontSize: 22,
                    height: 1.3,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              LibraryButton(
                key: const Key('library_sounds_add'),
                label: l10n.libraryAddFromUsb(sounds.onDrive.length),
                fontSize: 23,
                padding: 26,
                onTap: sounds.onDrive.isEmpty || _adding
                    ? null
                    : () => unawaited(_add(sounds.onDrive)),
              ),
              const SizedBox(width: 16),
              LibraryButton(
                key: const Key('library_sounds_copy'),
                look: LibraryButtonLook.primary,
                label: l10n.libraryCopyToUsb(saved.length),
                fontSize: 23,
                padding: 26,
                onTap: saved.isEmpty || !sounds.writable || copying
                    ? null
                    : () => _copy(saved),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The question before `Add N from USB` when names are already saved
/// (`LibSoundsClash`): the clashing [names], up to three, and what Replace
/// and Keep mine do; Keep mine also adds the drive's [others]. Pops true
/// for Replace, false for Keep mine, null for Cancel.
///
/// The list keeps the height of three names, so the sheet is one size
/// whatever the drive holds: past three it lists two and `and N more`.
class LibrarySoundsClashSheet extends StatelessWidget {
  /// Creates the sheet.
  const new({required this.names, required this.others, super.key});

  /// The drive's sounds whose names are already saved.
  final List<String> names;

  /// How many of the drive's sounds are new.
  final int others;

  /// The names the list holds at most.
  static const int shown = 3;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final listed = names.length > shown ? names.take(shown - 1) : names;
    final line = others > 0
        ? '${l10n.librarySoundsClashReplaceLine} '
              '${l10n.librarySoundsClashKeepLine(others)}'
        : l10n.librarySoundsClashReplaceLine;
    const rowStyle = TextStyle(
      color: StagePalette.ink,
      fontSize: 26,
      fontWeight: FontWeight.w700,
      height: 1.2,
    );
    return SystemSheet(
      key: const Key('library_sounds_clash'),
      width: 1100,
      title: l10n.librarySoundsClashTitle(names.length),
      actions: [
        SystemButton(
          key: const Key('library_sounds_clash_cancel'),
          label: l10n.cancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
        const Spacer(),
        SystemButton(
          key: const Key('library_sounds_clash_replace'),
          label: l10n.librarySoundsReplace,
          onPressed: () => Navigator.of(context).pop(true),
        ),
        SystemButton(
          key: const Key('library_sounds_clash_keep'),
          label: l10n.librarySoundsKeepMine,
          primary: true,
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(false),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Three rows of 31 px, 10 apart.
          SizedBox(
            height: shown * 31 + (shown - 1) * 10,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [
                for (final name in listed)
                  Row(
                    spacing: 14,
                    children: [
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          color: StagePalette.muted,
                          shape: BoxShape.circle,
                        ),
                        child: SizedBox.square(dimension: 10),
                      ),
                      Expanded(
                        child: AppText(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: rowStyle,
                        ),
                      ),
                    ],
                  ),
                if (names.length > shown)
                  Padding(
                    padding: const EdgeInsets.only(left: 24),
                    child: AppText(
                      l10n.librarySoundsClashMore(names.length - listed.length),
                      key: const Key('library_sounds_clash_more'),
                      style: rowStyle.copyWith(color: StagePalette.muted),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          // Two lines of 24 px at 1.4, the board's, held when Keep mine's
          // sentence is not there.
          SizedBox(
            height: 2 * 24 * 1.4,
            child: AppText(
              line,
              key: const Key('library_sounds_clash_line'),
              style: const TextStyle(
                color: StagePalette.muted,
                fontSize: 24,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
