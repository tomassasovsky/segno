import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_audio_cubit.dart';
import 'package:segno/library/view/library_glyphs.dart';
import 'package:segno/library/view/library_sheet_route.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:storage_repository/storage_repository.dart';

/// Opens [sheet] over the Library as `LibAudioCopy` draws it: the page under
/// the header dimmed, the sheet centred in it.
Future<T?> _show<T>(BuildContext context, Widget sheet) =>
    Navigator.of(context).push(
      LibrarySheetRoute<T>(
        barrierLabel: context.l10n.cancel,
        scrim: LibraryPalette.audioScrim,
        centre: (112 + 1080) / 2,
        builder: (_) => sheet,
      ),
    );

/// Asks the question [export] is, and hands the answer to the Audio cubit:
/// what to copy, a name that is taken, or a drive to connect. Dismissing it
/// is `Cancel`.
Future<void> askLibraryExport(
  BuildContext context,
  LibraryAudioExport export,
) async {
  final cubit = context.read<LibraryAudioCubit>();
  final l10n = context.l10n;
  switch (export) {
    case LibraryExportChoosing(:final drive):
      final item = cubit.state.selected;
      if (item is! LibraryRecording) return cubit.cancelExport();
      final kind = await _show<LibraryAudioExportKind>(
        context,
        LibraryCopySheet(
          drive: libraryDriveName(l10n, drive),
          parts: item.capture.masterParts.length,
        ),
      );
      if (cubit.isClosed) return;
      if (kind == null) return cubit.cancelExport();
      await cubit.export(kind, purpose: l10n.libraryAudioPurpose(item.name));
    case LibraryExportConflict(:final name):
      final policy = await _show<ConflictPolicy>(
        context,
        LibraryConflictSheet(name: name),
      );
      if (cubit.isClosed) return;
      if (policy == null) return cubit.cancelExport();
      await cubit.resolveConflict(policy);
    case LibraryExportNeedsDrive():
      final again = await _show<bool>(context, const LibraryConnectSheet());
      if (cubit.isClosed) return;
      if (again != true) return cubit.cancelExport();
      await cubit.retryExport();
    case LibraryExportRunning():
    case LibraryExportDone():
    case LibraryExportFailed():
      break;
  }
}

/// Asks before the recording [name] is deleted; whether to delete it.
Future<bool> askLibraryAudioDelete(
  BuildContext context, {
  required String name,
}) async =>
    await _show<bool>(context, LibraryAudioDeleteSheet(name: name)) ?? false;

/// The drive's [label], or `USB drive` when it has none.
String libraryDriveName(AppLocalizations l10n, String label) =>
    label.isEmpty ? l10n.libraryUsbDrive : label;

/// The Audio section's sheet (`LibAudioCopy`): 1100 wide, its [title] in 44,
/// what it asks, then its [foot], 28 apart.
class LibraryAudioSheet extends StatelessWidget {
  /// Creates the sheet.
  const new({
    required this.title,
    required this.foot,
    required this.child,
    super.key,
  });

  /// The question.
  final String title;

  /// What stands between the title and the foot.
  final Widget child;

  /// The answers.
  final List<Widget> foot;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: Container(
      width: 1100,
      padding: const EdgeInsets.symmetric(horizontal: 52, vertical: 44),
      decoration: BoxDecoration(
        color: LibraryPalette.sheet,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: StagePalette.edge, width: 2),
        boxShadow: const [
          BoxShadow(
            color: LibraryPalette.audioShadow,
            offset: Offset(0, 30),
            blurRadius: 80,
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 28,
        children: [
          AppText(
            title,
            style: const TextStyle(
              color: StagePalette.ink,
              fontSize: 44,
              fontWeight: FontWeight.w700,
              height: 1.1,
              leadingDistribution: TextLeadingDistribution.even,
            ),
            // The board's line box, its leading over the first line too.
            textHeightBehavior: const TextHeightBehavior(),
          ),
          child,
          Row(children: foot),
        ],
      ),
    ),
  );
}

/// A sheet's one line of explanation, in 24.
class LibraryAudioSheetLine extends StatelessWidget {
  /// Creates the line [text].
  const new(this.text, {super.key});

  /// What it says.
  final String text;

  @override
  Widget build(BuildContext context) => AppText(
    text,
    style: const TextStyle(
      color: StagePalette.muted,
      fontSize: 24,
      height: 1.4,
    ),
  );
}

/// What a recording's `Copy to USB` copies (`LibAudioCopy`): the recording
/// alone, or with its tracks and DAW project. Pops the kind on `Copy` and
/// null on `Cancel`.
class LibraryCopySheet extends StatefulWidget {
  /// Creates the sheet for a recording of [parts] files going to [drive].
  const new({required this.drive, required this.parts, super.key});

  /// The drive's name.
  final String drive;

  /// How many files the recording is.
  final int parts;

  @override
  State<LibraryCopySheet> createState() => _LibraryCopySheetState();
}

class _LibraryCopySheetState extends State<LibraryCopySheet> {
  LibraryAudioExportKind _kind = LibraryAudioExportKind.recording;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LibraryAudioSheet(
      key: const Key('library_copy_sheet'),
      title: l10n.libraryAudioCopyTitle(widget.drive),
      foot: [
        SetupButton(
          key: const Key('library_copy_cancel'),
          label: l10n.cancel,
          onTap: () => Navigator.of(context).pop(),
        ),
        const Spacer(),
        SetupButton(
          key: const Key('library_copy_start'),
          primary: true,
          label: l10n.libraryAudioCopy,
          onTap: () => Navigator.of(context).pop(_kind),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          for (final (kind, title, body) in [
            (
              LibraryAudioExportKind.recording,
              l10n.libraryAudioChooseRecording,
              l10n.libraryAudioChooseRecordingBody(widget.parts),
            ),
            (
              LibraryAudioExportKind.dawPackage,
              l10n.libraryAudioChooseDaw,
              l10n.libraryAudioChooseDawBody,
            ),
          ])
            LibraryCopyOption(
              key: Key('library_copy_${kind.name}'),
              title: title,
              body: body,
              selected: kind == _kind,
              onTap: () => setState(() => _kind = kind),
            ),
        ],
      ),
    );
  }
}

/// One choice of the copy sheet, 112 high: its [title] in 28 bold over its
/// [body]. The chosen one has a 3 px ink edge, a lighter fill and a tick in
/// a disc at its end, and eases into that in 160 ms.
class LibraryCopyOption extends StatelessWidget {
  /// Creates the choice.
  const new({
    required this.title,
    required this.body,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// What is copied.
  final String title;

  /// Which files that is.
  final String body;

  /// Whether it is chosen.
  final bool selected;

  /// Chooses it.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 160);
    return Semantics(
      button: true,
      selected: selected,
      label: '$title. $body',
      excludeSemantics: true,
      child: LoopFocusable(
        radius: 14,
        onActivate: onTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: duration,
            curve: Curves.easeOut,
            height: 112,
            // The chosen edge takes its extra pixel from the padding, so the
            // words stay where they are.
            padding: EdgeInsets.symmetric(horizontal: selected ? 28 : 29),
            decoration: BoxDecoration(
              color: selected ? StagePalette.toast : StagePalette.sheet,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected ? StagePalette.ink : StagePalette.edge,
                width: selected ? 3 : 2,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 6,
                    children: [
                      AppText(
                        title,
                        style: const TextStyle(
                          color: StagePalette.ink,
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                      AppText(
                        body,
                        style: const TextStyle(
                          color: StagePalette.muted,
                          fontSize: 22,
                          height: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                AnimatedOpacity(
                  duration: duration,
                  opacity: selected ? 1 : 0,
                  child: const LibraryTickDisc(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The boards' 36 px tick disc: a chosen option, a finished copy.
class LibraryTickDisc extends StatelessWidget {
  /// Creates the disc.
  const new({super.key});

  @override
  Widget build(BuildContext context) => Container(
    width: 36,
    height: 36,
    alignment: Alignment.center,
    decoration: const BoxDecoration(
      color: StagePalette.ink,
      shape: BoxShape.circle,
    ),
    child: const LibraryGlyphView(
      glyph: LibraryGlyph.tick,
      color: StagePalette.band,
      size: 20,
      stroke: 3,
    ),
  );
}

/// The name is taken on the drive: pops the policy of `Replace` or `Keep
/// both`, and null on `Cancel`.
class LibraryConflictSheet extends StatelessWidget {
  /// Creates the sheet for the copy named [name].
  const new({required this.name, super.key});

  /// The name that is taken.
  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LibraryAudioSheet(
      key: const Key('library_export_conflict'),
      title: l10n.libraryAudioConflictTitle,
      foot: [
        SetupButton(
          key: const Key('library_export_dialog_cancel'),
          label: l10n.cancel,
          onTap: () => Navigator.of(context).pop(),
        ),
        const Spacer(),
        SetupButton(
          key: const Key('library_export_replace'),
          label: l10n.librarySoundsReplace,
          onTap: () => Navigator.of(context).pop(ConflictPolicy.replace),
        ),
        const SizedBox(width: 12),
        SetupButton(
          key: const Key('library_export_keep_both'),
          primary: true,
          label: l10n.libraryAudioKeepBoth,
          onTap: () => Navigator.of(context).pop(ConflictPolicy.keepBoth),
        ),
      ],
      child: LibraryAudioSheetLine(name),
    );
  }
}

/// No drive to copy to: pops true on `Try again`, null on `Cancel`.
class LibraryConnectSheet extends StatelessWidget {
  /// Creates the sheet.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LibraryAudioSheet(
      key: const Key('library_export_connect'),
      title: l10n.libraryConnectUsb,
      foot: [
        SetupButton(
          key: const Key('library_export_dialog_cancel'),
          label: l10n.cancel,
          onTap: () => Navigator.of(context).pop(),
        ),
        const Spacer(),
        SetupButton(
          key: const Key('library_export_try_again'),
          primary: true,
          label: l10n.libraryAudioTryAgain,
          onTap: () => Navigator.of(context).pop(true),
        ),
      ],
      child: LibraryAudioSheetLine(l10n.libraryAudioConnectBody),
    );
  }
}

/// Asks before a recording is deleted: pops true on `Delete`.
class LibraryAudioDeleteSheet extends StatelessWidget {
  /// Creates the sheet for the recording [name].
  const new({required this.name, super.key});

  /// The recording.
  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LibraryAudioSheet(
      key: const Key('library_audio_delete_sheet'),
      title: l10n.libraryAudioDeleteTitle(name),
      foot: [
        SetupButton(
          key: const Key('library_audio_delete_cancel'),
          autofocus: true,
          label: l10n.cancel,
          onTap: () => Navigator.of(context).pop(),
        ),
        const Spacer(),
        LibraryDeleteButton(
          key: const Key('library_audio_delete_confirm'),
          label: l10n.libraryAudioDelete,
          onTap: () => Navigator.of(context).pop(true),
        ),
      ],
      child: LibraryAudioSheetLine(l10n.libraryAudioDeleteBody),
    );
  }
}

/// The red button that deletes, the size of the sheet's other buttons.
class LibraryDeleteButton extends StatelessWidget {
  /// Creates the button.
  const new({required this.label, required this.onTap, super.key});

  /// Its word.
  final String label;

  /// Deletes.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    excludeSemantics: true,
    child: SetupFocusable(
      onActivate: onTap,
      child: Container(
        height: 64,
        padding: const EdgeInsets.symmetric(horizontal: 26),
        decoration: BoxDecoration(
          color: context.surface.rec,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Center(
          widthFactor: 1,
          child: AppText(
            label,
            maxLines: 1,
            style: TextStyle(
              color: context.surface.onAccent,
              fontSize: 23,
              fontWeight: FontWeight.w800,
              height: 1.2,
            ),
          ),
        ),
      ),
    ),
  );
}
